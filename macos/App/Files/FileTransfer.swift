import CryptoKit
import Foundation

/// The relay's request for a file's bytes (docs/design/contracts/agent-protocol.md, "File
/// transfers"): a call of a tool the Mac never lists. The bytes go through an HTTPS request this
/// Mac makes to its relay, so a big file never delays another call.
struct FileTransfer: Sendable {
    static let tool = "latchkey_transfer"
    static let path = "/agent/v1/transfers/"
    static let idle: TimeInterval = 30
    static let longest: TimeInterval = 30 * 60

    var id: String
    var token: String
    var sends: Bool
    // Sending: `length` bytes from `offset` of the file at `path`, if it still is `version`.
    var path = ""
    var version = ""
    var offset: Int64 = 0
    var length: Int64 = 0
    // Receiving: a file of `size` bytes with this checksum, kept as `upload`.
    var upload = ""
    var size: Int64 = 0
    var sha256 = ""

    init?(_ args: JSONValue) {
        func text(_ key: String) -> String { args[key]?.stringValue ?? "" }
        func number(_ key: String) -> Int64? {
            guard let v = args[key] else { return 0 }
            guard case .number(let n) = v, n >= 0, n <= Double(FilesCapability.maxWhole), n == n.rounded() else {
                return nil
            }
            return Int64(n)
        }
        id = text("transfer")
        token = text("token")
        guard Self.isName(id), !token.isEmpty, let offset = number("offset"), let length = number("length"),
            let size = number("size")
        else { return nil }
        (self.offset, self.length, self.size) = (offset, length, size)
        switch text("direction") {
        case "send":
            sends = true
            path = text("path")
            version = text("version")
            guard !path.isEmpty else { return nil }
        case "receive":
            sends = false
            upload = text("upload")
            sha256 = text("sha256")
            guard Self.isName(upload), size > 0 else { return nil }
        default: return nil
        }
    }

    /// The relay's ids go into an address and a dictionary: letters, digits, "_" and "-" only.
    private static func isName(_ s: String) -> Bool {
        (16...64).contains(s.count)
            && s.utf8.allSatisfy { c in
                (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || c == 95 || c == 45
            }
    }

    /// The Files tool whose level a call needs: a transfer is allowed, and stopped, as the tool it is
    /// part of. Any other call is its own.
    static func governing(_ call: Call) -> String {
        guard call.tool == tool else { return call.tool }
        return call.arguments["direction"]?.stringValue == "send" ? "files_get" : "files_put"
    }

    /// For the log: the file's name and size, never where it is or what it holds.
    var described: String {
        sends
            ? "Sending \(URL(filePath: path).lastPathComponent) (\(length) bytes from byte \(offset))"
            : "Taking a file of \(size) bytes"
    }

    /// What a failed transfer's answer says, for the log: with the file's name in place of its path.
    func withoutFolder(_ text: String) -> String {
        path.isEmpty ? text : text.replacingOccurrences(of: path, with: URL(filePath: path).lastPathComponent)
    }

    func run(relay: URL, incoming: IncomingFiles = .standard, own: OwnFiles = .standard) async -> ToolResult {
        do {
            return try await sends ? send(relay, own) : receive(relay, incoming)
        } catch let f as FilesCapability.Failure {
            return .text(f.message, isError: true)
        } catch {
            return .text(
                "The transfer broke off: \((error as NSError).localizedDescription) (\(CloudFile.describe(error)))",
                isError: true)
        }
    }

    private func request(_ relay: URL, _ method: String) -> URLRequest {
        var c = URLComponents(url: relay, resolvingAgainstBaseURL: false)!
        c.path = Self.path + id
        c.query = nil
        c.fragment = nil
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return r
    }

    private func session(_ delegate: URLSessionDataDelegate) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = Self.idle
        config.timeoutIntervalForResource = Self.longest
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
    }

    private func refusal(_ code: String, _ text: String) -> ToolResult {
        var r = ToolResult.text(text, isError: true)
        r.refusal = code
        return r
    }

    // MARK: sending

    private func send(_ relay: URL, _ own: OwnFiles) async throws -> ToolResult {
        let url = URL(filePath: path)
        guard !own.secret(url) else { throw FilesCapability.Failure(message: OwnFiles.secretRefusal) }
        let changed = refusal("changed", "\(path) changed since files_get described it.")
        // One that left the disk again (a cloud file) is another state of it.
        guard let file = try? WholeFile(url), file.opened == version else { return changed }
        guard offset <= file.size - length else {
            throw FilesCapability.Failure(message: "\(path) has no such part.")
        }
        guard length > 0 else { return .text("Sent.") }
        let body = FileBody(file, offset: offset, length: length)
        let exchange = Exchange(body: body)
        var r = request(relay, "POST")
        r.setValue(String(length), forHTTPHeaderField: "Content-Length")
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        r.httpBodyStream = body.input
        let s = session(exchange)
        defer { s.finishTasksAndInvalidate() }
        do {
            let status = try await exchange.run(s.dataTask(with: r))
            guard (200..<300).contains(status) else {
                throw FilesCapability.Failure(message: "The relay answered \(status), so \(path) wasn't sent.")
            }
        } catch {
            if body.changed { return changed }
            throw error
        }
        return .text("Sent.")
    }

    // MARK: receiving

    private func receive(_ relay: URL, _ incoming: IncomingFiles) async throws -> ToolResult {
        let part = try incoming.empty()
        var whole = false
        defer { if !whole { try? FileManager.default.removeItem(at: part) } }
        let sink = try FileSink(part, size: size)
        let exchange = Exchange(sink: sink)
        let s = session(exchange)
        defer { s.finishTasksAndInvalidate() }
        let status = try await exchange.run(s.dataTask(with: request(relay, "GET")))
        guard status == 200 else {
            throw FilesCapability.Failure(message: "The file didn't arrive: the relay answered \(status).")
        }
        guard try sink.finish() == IncomingFiles.Wanted(size: size, sha256: sha256) else {
            return refusal(
                "mismatch", "The bytes that arrived aren't the file the app described, and were deleted.")
        }
        whole = true
        incoming.keep(upload, .init(wanted: .init(size: size, sha256: sha256), url: part))
        return .text("Received.")
    }
}

/// One HTTPS request. It follows no redirect: the token is for the relay alone.
private final class Exchange: NSObject, URLSessionDataDelegate, @unchecked Sendable {  // state behind the lock
    private let body: FileBody?
    private let sink: FileSink?
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Int, Error>?
    /// How it ended, when that was before anybody waited (it was cancelled at once).
    private var ended: Result<Int, Error>?
    private var failed: Error?

    init(body: FileBody? = nil, sink: FileSink? = nil) {
        self.body = body
        self.sink = sink
    }

    /// The answer's status, once all of it is here.
    func run(_ task: URLSessionTask) async throws -> Int {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                let over = lock.withLock {
                    waiting = ended == nil ? c : nil
                    return ended
                }
                if let over { return c.resume(with: over) }
                body?.start(giveUp: { task.cancel() })
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }

    /// Asked when the request has to be sent again: a part is sent once.
    func urlSession(
        _: URLSession, task _: URLSessionTask, needNewBodyStream completionHandler: @escaping (InputStream?) -> Void
    ) { completionHandler(nil) }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let sink, (dataTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
        do { try sink.write(data) } catch {
            lock.withLock { failed = error }
            dataTask.cancel()
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        body?.stop()
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let (c, result) = lock.withLock {
            let result = (failed ?? error).map { Result<Int, Error>.failure($0) } ?? .success(status)
            defer { waiting = nil }
            ended = result
            return (waiting, result)
        }
        c?.resume(with: result)
    }
}

/// Part of a file as a request's body. It gives the last bytes only if the file is still the one
/// that was described: what the app has fetched is then all of one state, or visibly cut short.
private final class FileBody: @unchecked Sendable {  // `_changed` is behind the lock; the rest is the thread's
    let input: InputStream
    private let output: OutputStream
    private let file: WholeFile
    private let offset: Int64
    private let length: Int64
    private let lock = NSLock()
    private var _changed = false
    var changed: Bool { lock.withLock { _changed } }

    init(_ file: WholeFile, offset: Int64, length: Int64) {
        (self.file, self.offset, self.length) = (file, offset, length)
        var i: InputStream?
        var o: OutputStream?
        Stream.getBoundStreams(withBufferSize: 1 << 18, inputStream: &i, outputStream: &o)
        (input, output) = (i!, o!)
    }

    /// Writing blocks until the network takes the bytes, so it has a thread of its own.
    func start(giveUp: @escaping @Sendable () -> Void) {
        Thread.detachNewThread { [self] in
            output.open()
            defer { output.close() }
            var at = offset
            var left = length
            while left > 0 {
                guard let part = try? file.read(Int(min(left, 1 << 18)), at: at), !part.isEmpty else {
                    lock.withLock { _changed = true }  // shorter than it was
                    return giveUp()
                }
                if Int64(part.count) == left, (try? file.version()) != file.opened {
                    lock.withLock { _changed = true }
                    return giveUp()
                }
                guard write(part) else { return }  // the request is over
                at += Int64(part.count)
                left -= Int64(part.count)
            }
        }
    }

    private func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var p = raw.bindMemory(to: UInt8.self).baseAddress!
            var left = data.count
            while left > 0 {
                let n = output.write(p, maxLength: left)
                guard n > 0 else { return false }
                p += n
                left -= n
            }
            return true
        }
    }

    /// The request is over: a write that waits for it ends.
    func stop() { input.close() }
}

/// Where a file that arrives is written, and counted and hashed as it is.
private final class FileSink: @unchecked Sendable {  // used by the session's one queue, then by its caller
    private let handle: FileHandle
    private let size: Int64
    private var got: Int64 = 0
    private var hash = SHA256()

    init(_ url: URL, size: Int64) throws {
        handle = try FileHandle(forWritingTo: url)
        self.size = size
    }

    func write(_ data: Data) throws {
        got += Int64(data.count)
        guard got <= size else {
            throw FilesCapability.Failure(message: "The relay sent more than the file's \(size) bytes.")
        }
        try handle.write(contentsOf: data)
        hash.update(data: data)
    }

    func finish() throws -> IncomingFiles.Wanted {
        try handle.synchronize()
        try handle.close()
        return .init(size: got, sha256: hash.finalize().base64URL)
    }
}
