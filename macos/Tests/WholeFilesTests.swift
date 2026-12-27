import CryptoKit
import Foundation
import Network
import Testing

@testable import Latchkey

/// The relay's side of file transfers on this Mac's loopback: plain HTTP, a request per connection.
final class TransferRelay: @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "transfer-relay")
    private let lock = NSLock()
    private var got: [Request] = []
    /// What a GET is answered with: the declared length, and the bytes that really come.
    private let offers: (length: Int, bytes: Data)
    private let status: Int
    private let stalls: Bool

    /// `status` other than 200: refuses at once, without reading the body. `stalls`: never answers.
    init(offers bytes: Data = Data(), length: Int? = nil, status: Int = 200, stalls: Bool = false) throws {
        offers = (length ?? bytes.count, bytes)
        self.status = status
        self.stalls = stalls
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        listener = try NWListener(using: params, on: .any)
    }

    var requests: [Request] { lock.withLock { got } }

    func start() async throws -> URL {
        let port = Locked<UInt16?>(nil)
        listener.stateUpdateHandler = { [listener] state in
            if case .ready = state { port.mutate { $0 = listener.port?.rawValue } }
        }
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: self.queue)
            self.read(c, Data())
        }
        listener.start(queue: queue)
        for _ in 0..<500 where port.value == nil { try await Task.sleep(for: .milliseconds(10)) }
        return URL(string: "http://127.0.0.1:\(try #require(port.value))")!
    }

    func stop() { listener.cancel() }

    private func read(_ c: NWConnection, _ sofar: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
            let all = sofar + (data ?? Data())
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                if error == nil, !done { self.read(c, all) }
                return
            }
            let lines = String(decoding: all[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines[0].split(separator: " ").map(String.init)
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                headers[parts[0].lowercased()] = parts.count > 1 ? parts[1] : ""
            }
            let body = Data(all[end.upperBound...])
            let whole = body.count >= Int(headers["content-length"] ?? "0") ?? 0
            if self.status == 200, !whole, error == nil, !done { return self.read(c, all) }
            let request = Request(method: first[0], path: first[1], headers: headers, body: body)
            self.lock.withLock { self.got.append(request) }
            if self.stalls { return }
            let gives = self.status == 200 && first[0] == "GET"
            var answer = Data(
                "HTTP/1.1 \(self.status) X\r\nContent-Length: \(gives ? self.offers.length : 0)\r\nLocation: /elsewhere\r\nConnection: close\r\n\r\n"
                    .utf8)
            if gives { answer += self.offers.bytes }
            c.send(content: answer, completion: .contentProcessed { _ in c.cancel() })
        }
    }
}

/// A Mac's folders for these tests: the Owner's home, and Latchkey's own for what arrives.
struct WholeFilesFixture {
    let root: URL
    let incoming: IncomingFiles
    var own: OwnFiles
    var home: URL { root.appending(path: "home") }

    init() throws {
        root = URL(filePath: OwnFiles.real(FileManager.default.temporaryDirectory).path)
            .appending(path: "whole-\(UUID().uuidString)")
        incoming = IncomingFiles(folder: root.appending(path: "latchkey/Incoming Files"))
        own = OwnFiles(folders: [root.appending(path: "latchkey")], settingsFolders: [], settingsPrefixes: [])
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        own.secretFolders = []
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func write(_ name: String, _ data: Data) throws -> URL {
        let url = home.appending(path: name)
        try data.write(to: url)
        return url
    }

    func get(_ path: String) async -> ToolResult {
        await FilesCapability.getTool(home: home).handler(.object(["path": .string(path)]))
    }

    func put(_ path: String, _ data: Data, stage: String?, upload: String? = nil, overwrite: Bool = false) async
        -> ToolResult
    {
        let tool = FilesCapability.putTool(home: home, own: own, incoming: incoming)
        let args: JSONValue = .object([
            "path": .string(path), "overwrite": .bool(overwrite),
            "file": .object([
                "id": .string("f1"), "mimeType": .string("application/octet-stream"),
                "size": .number(Double(data.count)),
                "digest": .object(["algorithm": .string("sha-256"), "value": .string(Self.sum(data))]),
            ]),
        ])
        return await CallTools.$put.withValue(stage.map { PutStage(stage: $0, upload: upload) }) {
            await tool.handler(args)
        }
    }

    static func sum(_ data: Data) -> String { SHA256.hash(data: data).base64URL }

    static let id = "transfer_0123456789"
    static let upload = "upload_0123456789ab"

    func send(_ file: OfferedFile, offset: Int64 = 0, length: Int64? = nil) -> JSONValue {
        .object([
            "transfer": .string(Self.id), "token": .string("once"), "direction": .string("send"),
            "path": .string(file.path), "version": .string(file.version), "offset": .number(Double(offset)),
            "length": .number(Double(length ?? file.size)),
        ])
    }

    func receive(_ data: Data) -> JSONValue {
        .object([
            "transfer": .string(Self.id), "token": .string("once"), "direction": .string("receive"),
            "upload": .string(Self.upload), "size": .number(Double(data.count)), "sha256": .string(Self.sum(data)),
        ])
    }

    func run(_ args: JSONValue, _ relay: URL) async throws -> ToolResult {
        try await #require(FileTransfer(args)).run(relay: relay, incoming: incoming, own: own)
    }

    var waiting: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: incoming.folder.path)) ?? []
    }
}

@Suite struct WholeFilesTests {
    let mac: WholeFilesFixture
    init() throws { mac = try WholeFilesFixture() }

    static func bytes(_ count: Int) -> Data {
        var x: UInt64 = 88_172_645_463_325_252
        var data = Data(capacity: count)
        while data.count < count {
            x ^= x << 13
            x ^= x >> 7
            x ^= x << 17
            withUnsafeBytes(of: x) { data.append(contentsOf: $0) }
        }
        return data.prefix(count)
    }

    /// Validates: FR-230
    @Test func aFileIsOfferedAsItIs() async throws {
        defer { mac.remove() }
        let data = Self.bytes(300_000)
        let url = try mac.write("trip photo.heic", data)
        let r = await mac.get("~/trip photo.heic")
        let file = try #require(r.file)
        #expect(!r.isError)
        #expect(OwnFiles.real(URL(filePath: file.path)).path == url.path)
        #expect(file.name == "trip photo.heic" && file.mimeType == "image/heic")
        #expect(file.size == 300_000 && file.sha256 == WholeFilesFixture.sum(data))
        #expect(await mac.get("nothing.txt").isError)
        #expect(await mac.get("~").plainText.contains("is a folder"))
        mkfifo(mac.home.appending(path: "pipe").path, 0o600)
        #expect(await mac.get("pipe").plainText.contains("isn't a regular file"))
        let slow = FilesCapability.getTool(home: mac.home, hashTime: .zero)
        #expect(await slow.handler(.object(["path": .string(url.path)])).file?.sha256 == nil)
    }

    /// 100 MB both ways with the same checksum, one part of it on its own, and nothing
    /// left behind.
    /// Validates: FR-230, FR-231, FR-233, FR-235
    @Test(.timeLimit(.minutes(2))) func aBigFileGoesBothWays() async throws {
        defer { mac.remove() }
        let data = Self.bytes(100 << 20)
        _ = try mac.write("big.bin", data)
        let file = try #require(await mac.get("big.bin").file)
        let relay = try TransferRelay(offers: data)
        let address = try await relay.start()
        defer { relay.stop() }
        #expect(try await mac.run(mac.send(file), address).isError == false)
        #expect(try await mac.run(mac.send(file, offset: 1_000, length: 5_000), address).isError == false)
        let sent = relay.requests
        #expect(sent.count == 2)
        #expect(sent[0].method == "POST" && sent[0].path == "/agent/v1/transfers/\(WholeFilesFixture.id)")
        #expect(sent[0].headers["authorization"] == "Bearer once")
        #expect(sent[0].headers["content-length"] == "\(data.count)" && sent[0].headers["transfer-encoding"] == nil)
        #expect(WholeFilesFixture.sum(sent[0].body) == file.sha256)
        #expect(sent[1].body == data[1_000..<6_000])

        #expect(!(await mac.put("new/copy.bin", data, stage: "check")).isError)
        #expect(!FileManager.default.fileExists(atPath: mac.home.appending(path: "new").path), "a check writes nothing")
        #expect(try await mac.run(mac.receive(data), address).isError == false)
        let done = await mac.put("new/copy.bin", data, stage: "finish", upload: WholeFilesFixture.upload)
        #expect(!done.isError, "\(done.plainText)")
        let copy = mac.home.appending(path: "new/copy.bin")
        #expect(WholeFilesFixture.sum(try Data(contentsOf: copy)) == file.sha256)
        #expect(done.made == "the file \(copy.path)")
        #expect(getxattr(copy.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
        #expect(mac.waiting.isEmpty)
    }

    /// Validates: FR-233
    @Test func aFileThatChangedIsNotSent() async throws {
        defer { mac.remove() }
        let url = try mac.write("a.txt", Self.bytes(5_000))
        let file = try #require(await mac.get("a.txt").file)
        let relay = try TransferRelay()
        let address = try await relay.start()
        defer { relay.stop() }
        // The same size, and its modified time put back: still another state of it.
        try Self.bytes(5_001).suffix(5_000).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: file.modifiedAt], ofItemAtPath: url.path)
        for length: Int64 in [5_000, 0] {
            let r = try await mac.run(mac.send(file, length: length), address)
            #expect(r.isError && r.refusal == "changed")
        }
        #expect(relay.requests.isEmpty)
    }

    /// A file written to while it goes out: the relay never gets all the bytes it was promised.
    /// Validates: FR-233, FR-234
    @Test func aChangeOnTheWayBreaksTheTransfer() async throws {
        defer { mac.remove() }
        let url = try mac.write("log.txt", Self.bytes(60 << 20))
        let file = try #require(await mac.get("log.txt").file)
        let relay = try TransferRelay()
        let address = try await relay.start()
        defer { relay.stop() }
        async let sending = mac.run(mac.send(file), address)
        try await Task.sleep(for: .milliseconds(5))
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("x".utf8))
        try handle.close()
        let r = try await sending
        #expect(r.isError && r.refusal == "changed", "\(r.plainText)")
        #expect(relay.requests.allSatisfy { $0.body.count < 60 << 20 })
    }

    /// Validates: FR-234
    @Test func brokenOrWrongBytesLeaveNothing() async throws {
        defer { mac.remove() }
        let data = Self.bytes(200_000)
        for (offers, length, status, code) in [
            (data.prefix(90_000), 200_000, 200, nil as String?),
            (Self.bytes(200_008).suffix(200_000), 200_000, 200, "mismatch"),
            (data + data, 400_000, 200, nil), (data, 200_000, 404, nil), (data, 200_000, 302, nil),
        ] {
            let relay = try TransferRelay(offers: Data(offers), length: length, status: status)
            let r = try await mac.run(mac.receive(data), try await relay.start())
            relay.stop()
            #expect(r.isError && r.refusal == code, "\(r.plainText)")
            #expect(relay.requests.count <= 1, "no redirect is followed")
            #expect(mac.waiting.isEmpty)
        }
        let r = await mac.put("a.bin", data, stage: "finish", upload: WholeFilesFixture.upload)
        #expect(r.isError && !FileManager.default.fileExists(atPath: mac.home.appending(path: "a.bin").path))
    }

    /// The Owner stops it, or the relay refuses: it ends at once, however much is left to send.
    /// Validates: FR-234
    @Test(.timeLimit(.minutes(1))) func aStoppedTransferEndsAtOnce() async throws {
        defer { mac.remove() }
        _ = try mac.write("big.bin", Self.bytes(30 << 20))
        let file = try #require(await mac.get("big.bin").file)
        let refusing = try TransferRelay(status: 404)
        #expect(try await mac.run(mac.send(file), try await refusing.start()).isError)
        refusing.stop()
        let silent = try TransferRelay(stalls: true)
        let address = try await silent.start()
        defer { silent.stop() }
        for (args, wait) in [
            (mac.send(file), 300), (mac.receive(Self.bytes(10)), 300), (mac.receive(Self.bytes(10)), 0),
        ] {
            let transfer = Task { try await mac.run(args, address) }
            try await Task.sleep(for: .milliseconds(wait))
            let began = ContinuousClock.now
            transfer.cancel()
            #expect(try await transfer.value.isError)
            #expect(ContinuousClock.now - began < .seconds(5))
        }
        #expect(mac.waiting.isEmpty)
    }

    /// Validates: FR-231, FR-235
    @Test func aPutKeepsToTheRules() async throws {
        defer { mac.remove() }
        let old = try mac.write("old.txt", Data("old".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: old.path)
        let new = Data("new words".utf8)
        for stage in ["check", "finish"] {
            #expect(await mac.put("old.txt", new, stage: stage, upload: "x").isError)
        }
        #expect(await mac.put("old.txt", new, stage: "check").plainText.contains("overwrite"))
        #expect(await mac.put("~", new, stage: "check", overwrite: true).isError)
        #expect(await mac.put("old.txt/in.txt", new, stage: "check").plainText.contains("isn't a folder"))
        #expect(await mac.put(mac.root.path + "/latchkey/log.db", new, stage: "check").plainText == OwnFiles.refusal)
        #expect(await mac.put("a.txt", new, stage: nil).isError, "only the relay may start one")
        #expect(try String(contentsOf: old, encoding: .utf8) == "old")

        let relay = try TransferRelay(offers: new)
        let address = try await relay.start()
        defer { relay.stop() }
        #expect(try await mac.run(mac.receive(new), address).isError == false)
        // Another file's bytes under this upload's name are never taken for the file.
        #expect(
            await mac.put("b.txt", Data("other wor".utf8), stage: "finish", upload: WholeFilesFixture.upload).isError)
        #expect(mac.waiting.isEmpty)
        #expect(try await mac.run(mac.receive(new), address).isError == false)
        let r = await mac.put("old.txt", new, stage: "finish", upload: WholeFilesFixture.upload, overwrite: true)
        #expect(!r.isError && r.made == nil, "\(r.plainText)")
        #expect(try Data(contentsOf: old) == new)
        #expect(try FileManager.default.attributesOfItem(atPath: old.path)[.posixPermissions] as? Int == 0o600)
        #expect(!(await mac.put("empty.txt", Data(), stage: "finish")).isError)
        #expect(try Data(contentsOf: mac.home.appending(path: "empty.txt")).isEmpty)
    }

    /// The relay's request is held to its form, and to the level of the tool it is part of.
    /// Validates: FR-232, FR-236
    @Test func onlyTheRelaysFormIsTaken() throws {
        defer { mac.remove() }
        let good = mac.receive(Data("x".utf8))
        #expect(FileTransfer(good) != nil)
        for (key, value) in [
            ("transfer", JSONValue.string("../../hello-there-now")), ("upload", .string("short")),
            ("size", .number(-1)),
            ("size", .number(3e9)), ("direction", .string("both")), ("token", .string("")),
        ] { #expect(FileTransfer(good.with([key: value])) == nil, "\(key)") }
        func governing(_ args: JSONValue) -> String {
            FileTransfer.governing(Call(id: "c", tool: FileTransfer.tool, arguments: args, deadlineMS: 1))
        }
        #expect(governing(good) == "files_put")
        #expect(governing(good.with(["direction": .string("send")])) == "files_get")
        let files = FilesCapability.make()
        var registry = CapabilityRegistry(capabilities: [files], levels: ["files": .readWrite])
        #expect(registry.stopReason(tool: "files_put") == nil)
        registry.setLevel("files", .readOnly)
        #expect(registry.stopReason(tool: "files_put") != nil && registry.stopReason(tool: "files_get") == nil)
        #expect(!registry.tools.contains { $0.name == FileTransfer.tool })
    }

    /// The log has the name and size, never the folder, the token or the address.
    /// Validates: FR-237
    @Test func theLogLineNamesNoFolderOrToken() async throws {
        defer { mac.remove() }
        _ = try mac.write("tax.pdf", Data("1234".utf8))
        let file = try #require(await mac.get("tax.pdf").file)
        let transfer = try #require(FileTransfer(mac.send(file)))
        #expect(transfer.described == "Sending tax.pdf (4 bytes from byte 0)")
        #expect(transfer.withoutFolder("\(file.path) changed.") == "tax.pdf changed.")
    }
}
