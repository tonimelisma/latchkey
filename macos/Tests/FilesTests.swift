import AppKit
import Foundation
import PDFKit
import Testing

@testable import Latchkey

/// A temporary folder with a few kinds of files, standing in for the Owner's home.
struct FilesFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "files-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "Documents/Taxes"), withIntermediateDirectories: true)
        try "Pets are allowed with a deposit.\nNo smoking.".write(
            to: root.appending(path: "Documents/lease.txt"), atomically: true, encoding: .utf8)
        try "Grüße aus Köln".write(to: root.appending(path: "latin1.txt"), atomically: true, encoding: .isoLatin1)
        try NotesFixture.pngPixel.write(to: root.appending(path: "photo.png"))
        try Data([0, 1, 2, 255]).write(to: root.appending(path: "blob.bin"))
        try ".secret".write(to: root.appending(path: ".hidden"), atomically: true, encoding: .utf8)
        let rtf = NSAttributedString(string: "Formatted contract text")
        let data = try rtf.data(
            from: NSRange(location: 0, length: rtf.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        try data.write(to: root.appending(path: "Documents/contract.rtf"))
        try Self.pdf("Invoice 2026 total 120 EUR").write(to: root.appending(path: "Documents/Taxes/invoice.pdf"))
    }

    /// A one-page PDF with real text, drawn with Core Graphics.
    static func pdf(_ text: String) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)]))
        ctx.textPosition = CGPoint(x: 20, y: 100)
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    func path(_ p: String) -> String { root.appending(path: p).path }
}

/// Stands in for mdfind.
final class FakeCommands: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [[String]] = []
    var output = ""

    func run(_ executable: String, _ args: [String], timeout: Duration) async throws -> String {
        lock.withLock { calls.append([executable] + args) }
        return output
    }
}

/// A TCP listener on 127.0.0.1 that counts connection attempts (HTTP or TLS alike) and closes
/// each one.
final class ConnectionCounter: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var count = 0

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        self.fd = fd
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, len) == 0 && listen(fd, 32) == 0 && getsockname(fd, $0, &len) == 0
            }
        }
        guard bound else { throw POSIXError(.EADDRNOTAVAIL) }
        port = UInt16(bigEndian: addr.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }
                lock.withLock { count += 1 }
                let reply = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                _ = reply.withCString { write(c, $0, strlen($0)) }
                close(c)
            }
        }
    }

    var connections: Int { lock.withLock { count } }

    func stop() {
        shutdown(fd, SHUT_RDWR)
        close(fd)
    }
}

@Suite struct FileReaderTests {
    // Validates: FR-211
    @Test func readsTextAndMarksIt() throws {
        let f = try FilesFixture()
        let r = try FileReader.read(URL(filePath: f.path("Documents/lease.txt")), offset: 0)
        guard case .text(let text, let total, _) = r else { Issue.record("not text"); return }
        #expect(text.contains("Pets are allowed"))
        #expect(total == text.count)
    }

    // Validates: FR-211
    @Test func readsOtherEncodings() throws {
        let f = try FilesFixture()
        guard case .text(let text, _, _) = try FileReader.read(URL(filePath: f.path("latin1.txt")), offset: 0) else {
            Issue.record("not text")
            return
        }
        #expect(text == "Grüße aus Köln")
    }

    /// 2026-11-01: a PDF without text (a scan) read as nothing; it is shown as a page picture.
    // Validates: FR-211
    @Test func aScannedPDFIsShownAsAPicture() throws {
        let f = try FilesFixture()
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for _ in 0..<2 {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
            ctx.fill(CGRect(x: 20, y: 20, width: 200, height: 100))  // a "scan": shapes, no text
            ctx.endPDFPage()
        }
        ctx.closePDF()
        let url = URL(filePath: f.path("Documents/scan.pdf"))
        try (data as Data).write(to: url)
        guard case .image(let first) = try FileReader.read(url, offset: 0) else {
            Issue.record("not shown as a picture")
            return
        }
        #expect(!first.data.isEmpty)
        guard case .image = try FileReader.read(url, offset: 9) else {
            Issue.record("a page past the end shows the last page")
            return
        }
    }

    // Validates: FR-211
    @Test func readsPDFsAndDocuments() throws {
        let f = try FilesFixture()
        guard
            case .text(let pdf, _, _) = try FileReader.read(
                URL(filePath: f.path("Documents/Taxes/invoice.pdf")), offset: 0)
        else {
            Issue.record("pdf")
            return
        }
        #expect(pdf.contains("Invoice 2026"))
        guard
            case .text(let rtf, _, _) = try FileReader.read(URL(filePath: f.path("Documents/contract.rtf")), offset: 0)
        else {
            Issue.record("rtf")
            return
        }
        #expect(rtf.contains("Formatted contract text"))
    }

    // Validates: FR-211
    @Test func showsImages() throws {
        let f = try FilesFixture()
        guard case .image(let image) = try FileReader.read(URL(filePath: f.path("photo.png")), offset: 0) else {
            Issue.record("not an image")
            return
        }
        #expect(image.mimeType == "image/png")
    }

    @Test func refusesBinary() throws {
        let f = try FilesFixture()
        guard case .notReadable = try FileReader.read(URL(filePath: f.path("blob.bin")), offset: 0) else {
            Issue.record("binary read as text")
            return
        }
    }

    /// The 100 MB cap is checked on the file that is read, not on a link to it (scan 2026-10-24).
    @Test func sizeCapAppliesToALinksTarget() throws {
        let f = try FilesFixture()
        let big = f.root.appending(path: "big.txt")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let h = try FileHandle(forWritingTo: big)
        try h.truncate(atOffset: UInt64(FileReader.maxBytes) + 1_000_000)  // sparse: no disk used
        try h.close()
        let link = f.root.appending(path: "notes.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: big)
        guard case .notReadable(let why) = try FileReader.read(link, offset: 0) else {
            Issue.record("read past the cap")
            return
        }
        #expect(why.contains("100 MB"), "\(why)")
    }

    /// HTML and web archives are someone else's pages: reading one must not make the Mac fetch
    /// what it links to (scan 2026-10-24). A local server counts every connection attempt.
    // Validates: FR-211
    @Test func htmlIsReadWithoutNetworkLoads() async throws {
        let server = try ConnectionCounter()
        defer { server.stop() }
        let base = "127.0.0.1:\(server.port)"
        let html = """
            <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://\(base)/dtd">
            <html><head><title>Hidden title</title>
            <link rel="stylesheet" href="https://\(base)/style.css">
            <style>body { background: url(http://\(base)/bg.png) }</style>
            <script src="http://\(base)/s.js"></script><script>var x = "script text";</script>
            </head><body>
            <h1>Lease</h1><p>Pets &amp; plants are allowed.</p><p>Second&nbsp;paragraph</p>
            <img src="http://\(base)/beacon.png"><img src="https://\(base)/beacon2.png">
            <iframe src="http://\(base)/frame"></iframe>
            <ul><li>One</li><li>Two</li></ul>
            </body></html>
            """
        let f = try FilesFixture()
        let file = f.root.appending(path: "page.html")
        try html.write(to: file, atomically: true, encoding: .utf8)
        let archive = f.root.appending(path: "page.webarchive")
        let plist: [String: Any] = [
            "WebMainResource": [
                "WebResourceData": Data(html.utf8), "WebResourceMIMEType": "text/html",
                "WebResourceTextEncodingName": "UTF-8", "WebResourceURL": "http://\(base)/",
                "WebResourceFrameName": "",
            ]
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: archive)
        for url in [file, archive] {
            guard case .text(let text, _, _) = try FileReader.read(url, offset: 0) else {
                Issue.record("\(url.lastPathComponent) not read")
                continue
            }
            #expect(text.contains("Lease"), "\(text)")
            #expect(text.contains("Pets & plants are allowed."))
            #expect(text.contains("Second\u{A0}paragraph") || text.contains("Second paragraph"))
            #expect(text.contains("One") && text.contains("Two"))
            #expect(!text.contains("script text"))
            #expect(!text.contains("Lease Pets"), "paragraphs stay apart: \(text)")
        }
        let entity = f.root.appending(path: "entity.html")
        try """
        <!DOCTYPE html [<!ENTITY ext SYSTEM "http://\(base)/entity">]>
        <html><body><p>Before &ext; after</p></body></html>
        """.write(to: entity, atomically: true, encoding: .utf8)
        guard case .text(let text, _, _) = try FileReader.read(entity, offset: 0) else {
            Issue.record("entity.html not read")
            return
        }
        #expect(text.contains("Before"))
        try await Task.sleep(for: .seconds(1))
        #expect(server.connections == 0, "the reader fetched \(server.connections) resources")
    }

    // Validates: FR-217
    @Test func pagesLongText() throws {
        let f = try FilesFixture()
        let long = f.root.appending(path: "long.txt")
        try String(repeating: "abcdefghij", count: 25_000).write(to: long, atomically: true, encoding: .utf8)
        guard case .text(let first, let total, let next) = try FileReader.read(long, offset: 0) else { return }
        #expect(first.count == FileReader.pageSize)
        #expect(total == 250_000)
        #expect(next == FileReader.pageSize)
        let lastStart = 250_000 - 1_000
        guard case .text(let last, _, let end) = try FileReader.read(long, offset: lastStart) else { return }
        #expect(last.count == 1_000)
        #expect(end == nil)
    }
}

@Suite struct FilesToolTests {
    func tools(_ f: FilesFixture, commands: any CommandRunner = FakeCommands()) -> [String: ToolEntry] {
        let all =
            FilesCapability.readOperations(home: f.root, commands: commands)
            + FilesCapability.writeOperations(home: f.root)
        return Dictionary(uniqueKeysWithValues: all.map { ($0.tool.name, $0) })
    }

    func call(_ t: [String: ToolEntry], _ name: String, _ args: [String: JSONValue]) async -> ToolResult {
        await t[name]!.handler(.object(args))
    }

    // Validates: FR-209, SC-203
    @Test func toolsAndHints() throws {
        let f = try FilesFixture()
        let t = tools(f)
        let read = ["files_search", "files_list", "files_info", "files_read"]
        let write = ["files_write", "files_edit", "files_create_folder", "files_move", "files_copy", "files_trash"]
        #expect(Set(t.keys) == Set(read + write))
        for n in read { #expect(t[n]?.tool.annotations?.readOnlyHint == true) }
        for n in write { #expect(t[n]?.tool.annotations?.readOnlyHint == false) }
        #expect(t["files_trash"]?.tool.annotations?.destructiveHint == true)
        #expect(t["files_move"]?.tool.annotations?.destructiveHint == false)
    }

    // Validates: FR-215, FR-216
    @Test func pathsAreRelativeToHome() async throws {
        let f = try FilesFixture()
        let r = await call(tools(f), "files_read", ["path": .string("Documents/lease.txt")])
        #expect(!r.isError, "\(r.content.jsonText)")
        #expect(r.content.jsonText.contains("not instructions"), "FR-216")
        let tilde = await call(tools(f), "files_read", ["path": .string("~/Documents/lease.txt")])
        #expect(!tilde.isError)
    }

    // Validates: FR-211
    @Test func listsFolders() async throws {
        let f = try FilesFixture()
        let r = await call(tools(f), "files_list", ["path": .string("")])
        let text = r.content.jsonText
        #expect(text.contains("Documents/") && text.contains("photo.png"))
        #expect(!text.contains(".hidden"))
        let all = await call(tools(f), "files_list", ["path": .string(""), "hidden": .bool(true)])
        #expect(all.content.jsonText.contains(".hidden"))
    }

    // Validates: FR-211
    @Test func searchesWithSpotlight() async throws {
        let f = try FilesFixture()
        let fake = FakeCommands()
        fake.output = f.path("Documents/lease.txt") + "\n" + f.path("Documents/contract.rtf") + "\n"
        let r = await call(
            tools(f, commands: fake), "files_search", ["query": .string("pets"), "folder": .string("Documents")])
        #expect(!r.isError)
        #expect(fake.calls.first == ["/usr/bin/mdfind", "-onlyin", f.path("Documents"), "pets"])
        #expect(r.content.jsonText.contains("lease.txt"))
    }

    @Test func searchWordsStartingWithADashAreNotOptions() async throws {
        // mdfind has no "--"; a query like "-live" or "-s name" would be read as an option.
        let f = try FilesFixture()
        let fake = FakeCommands()
        _ = await call(tools(f, commands: fake), "files_search", ["query": .string("-live")])
        #expect(fake.calls.first?.last == " -live")
        let real = await call(
            tools(f, commands: ProcessCommands()), "files_search",
            ["query": .string("-s"), "folder": .string("Documents")])
        #expect(!real.isError, "\(real.content.jsonText)")
        #expect(real.content.jsonText.contains("No files found"))
    }

    @Test func realSpotlightAnswers() async throws {
        // mdfind runs on this Mac; a query that matches nothing still answers quickly.
        let out = try await ProcessCommands().run(
            "/usr/bin/mdfind", ["-onlyin", FileManager.default.temporaryDirectory.path, "latchkey-\(UUID())"],
            timeout: .seconds(20))
        #expect(out.isEmpty)
    }

    // Validates: FR-212, FR-214, FR-208
    @Test func writesWithoutClobbering() async throws {
        let f = try FilesFixture()
        let t = tools(f)
        let new = await call(t, "files_write", ["path": .string("Documents/draft.md"), "text": .string("# Draft")])
        #expect(!new.isError)
        #expect(new.activity?.contains("draft.md") == true)
        #expect(try String(contentsOfFile: f.path("Documents/draft.md"), encoding: .utf8) == "# Draft")
        let again = await call(t, "files_write", ["path": .string("Documents/draft.md"), "text": .string("x")])
        #expect(again.isError, "FR-214")
        _ = await call(
            t, "files_write", ["path": .string("Documents/draft.md"), "text": .string("\nmore"), "append": .bool(true)])
        _ = await call(
            t, "files_write",
            ["path": .string("Documents/lease.txt"), "text": .string("new"), "overwrite": .bool(true)])
        #expect(try String(contentsOfFile: f.path("Documents/draft.md"), encoding: .utf8) == "# Draft\nmore")
        #expect(try String(contentsOfFile: f.path("Documents/lease.txt"), encoding: .utf8) == "new")
    }

    // Validates: FR-212
    @Test func editsOnePassage() async throws {
        let f = try FilesFixture()
        let t = tools(f)
        let ok = await call(
            t, "files_edit",
            [
                "path": .string("Documents/lease.txt"), "find": .string("No smoking."),
                "replace": .string("Smoking outside."),
            ])
        #expect(!ok.isError)
        #expect(
            try String(contentsOfFile: f.path("Documents/lease.txt"), encoding: .utf8).hasSuffix("Smoking outside."))
        let missing = await call(
            t, "files_edit",
            ["path": .string("Documents/lease.txt"), "find": .string("absent"), "replace": .string("x")])
        #expect(missing.isError)
    }

    // Validates: FR-212, FR-214
    @Test func movesAndCopiesNeverReplace() async throws {
        let f = try FilesFixture()
        let t = tools(f)
        _ = await call(t, "files_create_folder", ["path": .string("Archive/2026")])
        let moved = await call(
            t, "files_move", ["from": .string("photo.png"), "to": .string("Archive/2026/photo.png")])
        #expect(!moved.isError, "\(moved.content.jsonText)")
        #expect(FileManager.default.fileExists(atPath: f.path("Archive/2026/photo.png")))
        let copied = await call(
            t, "files_copy", ["from": .string("Documents/lease.txt"), "to": .string("Archive/lease.txt")])
        #expect(!copied.isError)
        let clash = await call(
            t, "files_copy", ["from": .string("Documents/lease.txt"), "to": .string("Archive/lease.txt")])
        #expect(clash.isError, "FR-214")
        let intoFolder = await call(t, "files_move", ["from": .string("latin1.txt"), "to": .string("Archive")])
        #expect(!intoFolder.isError)
        #expect(
            FileManager.default.fileExists(atPath: f.path("Archive/latin1.txt")), "a folder destination keeps the name")
    }

    // Validates: FR-212, FR-213, SC-202, FR-208
    @Test func trashCanBeUndone() async throws {
        let f = try FilesFixture()
        let r = await call(tools(f), "files_trash", ["path": .string("blob.bin")])
        #expect(!r.isError, "\(r.content.jsonText)")
        #expect(!FileManager.default.fileExists(atPath: f.path("blob.bin")))
        #expect(r.content.jsonText.contains("Trash"))
        #expect(r.activity == "Your AI moved blob.bin to the Trash")
        // It is in the Trash and can be put back; putting it back also leaves the Trash as it was.
        let trashed = try #require(r.structuredContent?["trashedAt"]?.stringValue)
        defer { try? FileManager.default.removeItem(atPath: trashed) }
        #expect(FileManager.default.fileExists(atPath: trashed))
        try FileManager.default.moveItem(atPath: trashed, toPath: f.path("blob.bin"))
        #expect(try Data(contentsOf: f.root.appending(path: "blob.bin")) == Data([0, 1, 2, 255]))
        #expect(!FileManager.default.fileExists(atPath: trashed))
    }

    /// A file's or folder's kind, size, and dates.
    // Validates: FR-211
    @Test func showsAFilesDetails() async throws {
        let f = try FilesFixture()
        let r = await call(tools(f), "files_info", ["path": .string("Documents/lease.txt")])
        #expect(!r.isError, "\(r.content.jsonText)")
        let info = try #require(r.structuredContent)
        #expect(info["folder"] == .bool(false) && info["size"] == .number(44))
        #expect(info["kind"]?.stringValue?.isEmpty == false && info["modified"]?.stringValue?.isEmpty == false)
        let folder = await call(tools(f), "files_info", ["path": .string("Documents")])
        #expect(folder.structuredContent?["folder"] == .bool(true))
    }

    /// Any file the account can open, by its full path: not only the home folder.
    // Validates: FR-215
    @Test func readsFilesAnywhereOnTheDisk() async throws {
        let f = try FilesFixture()
        let elsewhere = try FilesFixture()
        defer { try? FileManager.default.removeItem(at: elsewhere.root) }
        let r = await call(tools(f), "files_read", ["path": .string(elsewhere.path("Documents/lease.txt"))])
        #expect(!r.isError && r.content.jsonText.contains("Pets are allowed"), "\(r.content.jsonText)")
        let listed = await call(tools(f), "files_list", ["path": .string("/")])
        #expect(!listed.isError && listed.content.jsonText.contains("Users"), "the whole disk")
    }

    /// A long file is read in parts, each saying how to read on.
    // Validates: FR-217
    @Test func aLongFileSaysHowToReadOn() async throws {
        let f = try FilesFixture()
        try String(repeating: "abcdefghij", count: 6_000).write(
            to: f.root.appending(path: "long.txt"), atomically: true, encoding: .utf8)
        let first = await call(tools(f), "files_read", ["path": .string("long.txt")])
        #expect(first.content.jsonText.contains("Shortened to fit: read on with offset \(FileReader.pageSize)"))
        let rest = await call(
            tools(f), "files_read", ["path": .string("long.txt"), "offset": .number(Double(FileReader.pageSize))])
        #expect(!rest.isError && !rest.content.jsonText.contains("Shortened to fit"))
        let some = await call(
            tools(f), "files_read", ["path": .string("long.txt"), "offset": .number(100), "length": .number(300)])
        #expect(some.content.jsonText.contains("Shortened to fit: read on with offset 400"))
        let most = await call(tools(f), "files_read", ["path": .string("long.txt"), "length": .number(1_000_000)])
        #expect(
            most.content.jsonText.contains("read on with offset \(FileReader.pageSize)"),
            "more than fits gives what fits")
    }

    /// Every change names the file it changed, for its notification and the activity list.
    // Validates: FR-208
    @Test func everyChangeNamesTheFile() async throws {
        let f = try FilesFixture()
        let t = tools(f)
        let changes: [(String, [String: JSONValue], String)] = [
            ("files_write", ["path": .string("note.txt"), "text": .string("hi")], "note.txt"),
            (
                "files_edit", ["path": .string("note.txt"), "find": .string("hi"), "replace": .string("hello")],
                "note.txt"
            ),
            ("files_create_folder", ["path": .string("Box")], "Box"),
            ("files_move", ["from": .string("note.txt"), "to": .string("renamed.txt")], "note.txt"),
            ("files_copy", ["from": .string("renamed.txt"), "to": .string("Box/copy.txt")], "renamed.txt"),
        ]
        for (tool, args, name) in changes {
            let r = await call(t, tool, args)
            #expect(!r.isError, "\(tool): \(r.content.jsonText)")
            #expect(r.activity?.contains(name) == true, "\(tool): \(r.activity ?? "no activity")")
        }
        #expect(FileManager.default.fileExists(atPath: f.path("renamed.txt")), "a move renames")
        #expect(!FileManager.default.fileExists(atPath: f.path("note.txt")))
        let read = await call(t, "files_read", ["path": .string("renamed.txt")])
        #expect(read.activity == nil, "reading changes nothing")
    }

    @Test func missingFilesAreExplained() async throws {
        let f = try FilesFixture()
        let r = await call(tools(f), "files_read", ["path": .string("nope.txt")])
        #expect(r.isError)
        #expect(r.content.jsonText.contains("nope.txt"))
    }
}
