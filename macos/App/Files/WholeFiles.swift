import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Whole files to and from a connected app (docs/design/files.md, "Whole files"). `files_get`
/// describes a file, `files_put` checks a place and later gives the arrived file its name there,
/// and `FileTransfer` moves the bytes when the relay asks, over an HTTPS request of this Mac's own.
extension FilesCapability {
    /// The most that is moved, as the relay's limit (`agentproto.MaxTransferBytes`).
    static let maxWhole: Int64 = 2 << 30

    static func getTool(home: URL, hashTime: Duration = .seconds(24)) -> ToolEntry {
        ToolEntry(
            tool: .make(
                "files_get", title: "Get a File",
                description:
                    "Gives this app a file from the Mac as it is, whatever its type, up to 2 GB: the app gets the bytes, not you. To read what a file says, use files_read.",
                input: ["path": .stringParam("The file")], required: ["path"], readOnly: true, deadlineMS: 30_000),
            handler: { args in
                await run {
                    // The download of a cloud file and the checksum share the call's 30 seconds.
                    let until = ContinuousClock.now + hashTime
                    let url = try existing(args["path"]?.stringValue, home: home)
                    if let notHere = await CloudFile.download(url.resolvingSymlinksInPath()) {
                        EventLog.shared.record(.app, "Files: a cloud file didn't download: \(notHere)", error: true)
                        throw Failure(message: cloudFailure(url, notHere, nil))
                    }
                    let file = try WholeFile(url)
                    let sum = try file.sha256(until: until)
                    guard try file.version() == file.opened else {
                        throw Failure(
                            message:
                                "\(url.path) changed while it was being read: something is writing to it now. Try again once that is done."
                        )
                    }
                    let modified = file.modified.formatted(.iso8601)
                    var r = ToolResult.text(
                        "\(url.path) (\(size(Int(file.size))), modified \(modified)) is ready for this app to fetch.")
                    r.file = OfferedFile(
                        path: url.path, name: url.lastPathComponent,
                        mimeType: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                            ?? "application/octet-stream",
                        size: file.size, modifiedAt: file.modified, version: file.opened, sha256: sum)
                    return r
                }
            })
    }

    static func putTool(home: URL, own: OwnFiles = .standard, incoming: IncomingFiles = .standard) -> ToolEntry {
        let most = JSONValue.number(Double(maxWhole))
        let text = JSONValue.object(["type": .string("string")])
        let file: JSONValue = .object([
            "type": .string("object"),
            "description": .string(
                "The file to put on the Mac, up to 2 GB. The app fills this in and sends the bytes itself."),
            "x-mcp-file": .object(["maxSize": most]),
            "properties": .object([
                "id": .object(["type": .string("string"), "minLength": .number(1), "maxLength": .number(128)]),
                "name": text, "mimeType": text,
                "size": .object(["type": .string("integer"), "minimum": .number(0), "maximum": most]),
                "digest": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "algorithm": .object(["type": .string("string"), "const": .string("sha-256")]), "value": text,
                    ]),
                    "required": .array([.string("algorithm"), .string("value")]),
                ]),
            ]),
            "required": .array([.string("id"), .string("mimeType"), .string("size"), .string("digest")]),
        ])
        return ToolEntry(
            tool: .make(
                "files_put", title: "Put a File",
                description:
                    "Puts a file from this app on the Mac as it is, whatever its type. An existing file is replaced only with overwrite. To write text of your own, use files_change.",
                input: [
                    "file": file, "path": .stringParam("Where it goes, with the file's name"),
                    "overwrite": .boolParam("Replace an existing file"),
                ], required: ["file", "path"], readOnly: false, destructive: true, deadlineMS: 30_000),
            handler: { args in await run { try put(args, home: home, own: own, incoming: incoming) } })
    }

    /// The two halves of a `files_put`; the relay says which.
    private static func put(_ args: JSONValue, home: URL, own: OwnFiles, incoming: IncomingFiles) throws -> ToolResult {
        guard let stage = CallTools.put else {
            throw Failure(
                message:
                    "The relay didn't say how to take the file: it needs an update (its operator does that). Nothing was written."
            )
        }
        guard case .number(let n)? = args["file"]?["size"], n >= 0, n <= Double(maxWhole), n == n.rounded(),
            let sum = args["file"]?["digest"]?["value"]?.stringValue, !sum.isEmpty
        else {
            throw Failure(
                message:
                    "file must describe the file: its size, up to 2 GB, and its SHA-256. Nothing was written.")
        }
        let wanted = IncomingFiles.Wanted(size: Int64(n), sha256: sum)
        let raw = (args["path"]?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty, !raw.hasSuffix("/") else {
            throw Failure(message: "Give the path the file gets, its name included.")
        }
        let overwrite = args["overwrite"] == .bool(true)
        let named = resolve(raw, home: home)
        let url = OwnFiles.real(named)
        var staged: URL?
        // Gone already once it has its name.
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
        if stage.stage == "finish", wanted.size > 0 {
            guard let arrived = incoming.take(stage.upload ?? "") else {
                throw Failure(
                    message:
                        "The file's bytes aren't on the Mac any more, so \(named.path) wasn't written. Send the file again."
                )
            }
            staged = arrived.url
            guard arrived.wanted == wanted else {
                throw Failure(
                    message: "The bytes that arrived aren't the file this call names, so \(named.path) wasn't written.")
            }
        }
        let replaces = try mayPut(named, at: url, size: wanted.size, overwrite: overwrite, own: own, incoming: incoming)
        switch stage.stage {
        case "check": return .text("\(named.path) can be written.")
        case "finish": break
        default:
            throw Failure(
                message:
                    "The relay asked for something this version of Latchkey doesn't know (\(stage.stage.prefix(40))). Nothing was written."
            )
        }
        let from = try staged ?? incoming.empty()
        staged = from
        try place(from, at: url, replaces: replaces)
        return changed(
            "\(replaces ? "Replaced" : "Saved") \(named.path) (\(size(Int(wanted.size)))).",
            "Your AI \(replaces ? "replaced" : "saved") \(url.lastPathComponent)",
            made: replaces ? nil : "the file \(url.path)")
    }

    /// Checks the place; whether a file there is replaced.
    private static func mayPut(
        _ named: URL, at url: URL, size n: Int64, overwrite: Bool, own: OwnFiles, incoming: IncomingFiles
    ) throws -> Bool {
        if own.holds(url) || own.isAbove(url) { throw Failure(message: OwnFiles.refusal) }
        let fm = FileManager.default
        let kind = (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        switch kind {
        case nil: break
        case .typeDirectory?:
            throw Failure(message: "\(named.path) is a folder; give the path with the file's name.")
        case .typeRegular?:
            guard overwrite else { throw exists(named) }
        default: throw Failure(message: "\(named.path) isn't a regular file.")
        }
        // The nearest folder there is: the missing ones are made in it.
        var folder = url.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        while !fm.fileExists(atPath: folder.path, isDirectory: &isFolder), folder.path != "/" {
            folder.deleteLastPathComponent()
        }
        guard isFolder.boolValue else {
            throw Failure(message: "\(folder.path) isn't a folder, so nothing can be put in it.")
        }
        guard access(folder.path, W_OK | X_OK) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        for place in [folder, incoming.folder] {
            let free = (try? fm.attributesOfFileSystem(forPath: place.path))?[.systemFreeSize] as? Int64
            if let free, free < n {
                throw Failure(
                    message:
                        "The disk with \(place.path) has \(size(Int(free))) free, too little for a file of \(size(Int(n))). Nothing was written."
                )
            }
        }
        return kind != nil
    }

    private static func exists(_ url: URL) -> Failure {
        Failure(message: "\(url.path) already exists; pass overwrite to replace it. Nothing was written.")
    }

    /// Gives a whole file its name in one step, so nobody ever sees part of it there. On another
    /// disk it is copied next to its place first, under a hidden name.
    private static func place(_ from: URL, at to: URL, replaces: Bool) throws {
        let fm = FileManager.default
        let folder = to.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let mode = replaces ? (try? fm.attributesOfItem(atPath: to.path))?[.posixPermissions] : nil
        func name(_ file: URL) -> Int32 {
            renamex_np(file.path, to.path, replaces ? 0 : UInt32(RENAME_EXCL)) == 0 ? 0 : errno
        }
        func ready(_ file: URL) throws {
            try fm.setAttributes([.posixPermissions: mode ?? 0o644], ofItemAtPath: file.path)
            // It came from outside this Mac, so macOS checks it before it is opened, as a download.
            BrowserDownloads.quarantine(file, from: "")
        }
        try ready(from)
        var failed = name(from)
        if failed == EXDEV {
            let near = folder.appending(path: ".latchkey-\(UUID().uuidString).part")
            defer { try? fm.removeItem(at: near) }  // gone already once it has its name
            try fm.copyItem(at: from, to: near)
            try ready(near)
            let handle = try FileHandle(forWritingTo: near)
            try handle.synchronize()
            try handle.close()
            failed = name(near)
        }
        if failed == EEXIST { throw exists(to) }
        if failed != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(failed)) }
    }
}

/// A regular file that is open to be given away. `opened` marks its state: which file it is, its
/// size, and when it last changed. The change time is in it because a program can set the modified
/// time back, and not that one.
final class WholeFile: @unchecked Sendable {  // immutable, and read only with pread
    let url: URL
    let size: Int64
    let modified: Date
    let opened: String
    private let handle: FileHandle

    init(_ url: URL) throws {
        // Not blocking: a pipe with that name would otherwise wait for its writer for good.
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let s = try Self.look(handle)
        guard s.st_mode & S_IFMT == S_IFREG else {
            throw FilesCapability.Failure(
                message: s.st_mode & S_IFMT == S_IFDIR
                    ? "\(url.path) is a folder; get its files one by one, or pack it into one file with Shell (ditto) and get that."
                    : "\(url.path) isn't a regular file.")
        }
        guard s.st_size <= FilesCapability.maxWhole else {
            throw FilesCapability.Failure(message: "\(url.path) is over 2 GB, the most that can be given.")
        }
        self.url = url
        size = s.st_size
        modified = Date(timeIntervalSince1970: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9)
        opened = Self.mark(s)
    }

    private static func look(_ handle: FileHandle) throws -> stat {
        var s = stat()
        guard fstat(handle.fileDescriptor, &s) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return s
    }

    private static func mark(_ s: stat) -> String {
        [
            Int64(s.st_dev), Int64(bitPattern: s.st_ino), s.st_size, Int64(s.st_mtimespec.tv_sec),
            Int64(s.st_mtimespec.tv_nsec), Int64(s.st_ctimespec.tv_sec), Int64(s.st_ctimespec.tv_nsec),
        ].map { String($0, radix: 16) }.joined(separator: "-")
    }

    func version() throws -> String { Self.mark(try Self.look(handle)) }

    /// Up to `count` bytes from `offset`; fewer at the end of the file.
    func read(_ count: Int, at offset: Int64) throws -> Data {
        var data = Data(count: count)
        let n = data.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress, count, offset) }
        guard n >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return data.prefix(n)
    }

    /// The checksum as the protocol writes it; nil when it took longer than `until`.
    func sha256(until: ContinuousClock.Instant) throws -> String? {
        var hash = SHA256()
        var at: Int64 = 0
        while true {
            guard ContinuousClock.now < until, !Task.isCancelled else { return nil }
            let part = try read(1 << 20, at: at)
            if part.isEmpty { return hash.finalize().base64URL }
            hash.update(data: part)
            at += Int64(part.count)
        }
    }
}

extension SHA256Digest {
    /// base64url without padding.
    var base64URL: String {
        Data(self).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// The files that wait, whole and checked, for the `files_put` that names them.
final class IncomingFiles: @unchecked Sendable {  // `arrived` is behind the lock
    struct Wanted: Equatable, Sendable {
        var size: Int64
        var sha256: String
    }
    struct Arrived: Sendable {
        var wanted: Wanted
        var url: URL
    }

    static let standard = IncomingFiles(
        folder: AppIdentity.current.supportDirectory.appending(path: "Incoming Files", directoryHint: .isDirectory))
    /// Longer than the relay accepts the call that names the file (`agentproto.StagedFor`).
    static let keptFor: Duration = .seconds(75 * 60)

    let folder: URL
    private let lock = NSLock()
    private var arrived: [String: Arrived] = [:]

    init(folder: URL) { self.folder = folder }

    /// At the app's start: what waited when it last stopped is named by nothing any more.
    func cleanUp() { try? FileManager.default.removeItem(at: folder) }

    /// A new, empty file in the folder, which only this user can read.
    func empty() throws -> URL {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appending(path: UUID().uuidString + ".part")
        guard
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw FilesCapability.Failure(message: "Latchkey can't write in its own folder on this Mac.") }
        return url
    }

    func keep(_ upload: String, _ file: Arrived) {
        lock.withLock { arrived[upload] = file }
        Task.detached { [weak self] in
            try? await Task.sleep(for: Self.keptFor)
            if let late = self?.take(upload) { try? FileManager.default.removeItem(at: late.url) }
        }
    }

    func take(_ upload: String) -> Arrived? { lock.withLock { arrived.removeValue(forKey: upload) } }
}
