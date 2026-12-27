import Foundation
import Testing

@testable import Latchkey

@Suite struct MessagesSendTests {
    struct Setup {
        var db: URL
        var fake: FakeScripts
        var staging: URL
        var send: ToolEntry
    }

    /// `chat`: the fixture conversation Messages records the sent message in (nil: nothing recorded).
    func setup(recordIn chat: Int? = 1, error: Int = 0) throws -> Setup {
        let db = try MessagesFixture.make()
        let store = try MessagesStore(url: db, contacts: MessagesFixture.FakeContacts())
        let fake = FakeScripts()
        fake.answer = { _, _ in
            if let chat { MessagesFixture.recordOutgoing(in: db, chat: chat, text: "sent", error: error) }
            return ""
        }
        let staging = FileManager.default.temporaryDirectory.appending(path: "staging-\(UUID().uuidString)")
        let tools = MessagesCapability.writeOperations(
            store: { store }, contacts: MessagesFixture.FakeContacts(), scripts: fake, staging: staging,
            confirmWait: .milliseconds(600))
        return Setup(db: db, fake: fake, staging: staging, send: try #require(tools.first))
    }

    func send(_ s: Setup, _ args: [String: JSONValue]) async -> ToolResult { await s.send.handler(.object(args)) }

    @Test func declaresItsHints() throws {
        let tool = try setup().send.tool
        #expect(tool.name == "messages_send")
        #expect(tool.annotations?.readOnlyHint == false)
        #expect(tool.annotations?.destructiveHint == false)
        #expect(tool.annotations?.openWorldHint == true, "it reaches other people")
    }

    // Validates: FR-112, FR-130
    @Test func sendsToAContactsExistingConversation() async throws {
        let s = try setup()
        let result = await send(s, ["to": .string("sarah"), "text": .string("Ten minutes late")])
        #expect(!result.isError, "\(result.content.jsonText)")
        #expect(s.fake.lastArgs == ["chat", "iMessage;-;+15551234567", "Ten minutes late"])
        #expect(result.content.jsonText.contains("Sent to Sarah Lee"))
        #expect(result.activity == "Your AI sent a message to Sarah Lee")
    }

    /// A path given as one text was dropped, and the message went out without its file, answered
    /// "Sent" (a problem report of 2026-12-26). A sent message can't be taken back.
    // Validates: FR-112
    @Test func neverSendsWithoutAFileItWasGiven() async throws {
        let s = try setup()
        let file = s.db.deletingLastPathComponent().appending(path: "note-\(UUID().uuidString).txt")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for bad: JSONValue in [
            .string(""), .array([.string("")]), .array([.string(file.path), .number(3)]), .number(3),
            .object(["path": .string(file.path)]),
        ] {
            let r = await send(s, ["to": .string("sarah"), "text": .string("Here"), "attachments": bad])
            #expect(r.isError && r.plainText.contains("Nothing was sent"), "\(r.plainText)")
        }
        #expect(s.fake.lastArgs.isEmpty, "nothing reached Messages")
        let one = await send(s, ["to": .string("sarah"), "text": .string("Here"), "attachments": .string(file.path)])
        #expect(!one.isError && one.plainText.contains("1 file"), "\(one.plainText)")
        #expect(s.fake.lastArgs.count == 4, "the text and the file's copy: \(s.fake.lastArgs)")
    }

    // Validates: FR-112
    @Test func sendsToAGroupByName() async throws {
        let s = try setup(recordIn: 2)
        let result = await send(s, ["to": .string("Dinner club"), "text": .string("Wine is on me")])
        #expect(!result.isError, "\(result.content.jsonText)")
        #expect(s.fake.lastArgs.prefix(2) == ["chat", "iMessage;+;chat123"])
    }

    // Validates: FR-112
    @Test func sendsToANumberWrittenAnyWay() async throws {
        let s = try setup()
        _ = await send(s, ["to": .string("(555) 123-4567"), "text": .string("Hi")])
        #expect(s.fake.lastArgs.prefix(2) == ["chat", "iMessage;-;+15551234567"], "the existing conversation")
    }

    // Validates: FR-112
    @Test func startsANewConversationWithAnAddress() async throws {
        let s = try setup(recordIn: nil)
        let result = await send(s, ["to": .string("new@example.com"), "text": .string("Hello")])
        #expect(s.fake.lastArgs.prefix(2) == ["participant", "new@example.com"])
        #expect(!result.isError, "not confirmed yet is not a failure")
        #expect(result.content.jsonText.contains("hasn't confirmed"))
    }

    @Test func asksWhenTheNameIsAmbiguous() async throws {
        let s = try setup()
        let sam = await send(s, ["to": .string("Sam"), "text": .string("Hi")])
        #expect(sam.isError)
        #expect(sam.content.jsonText.contains("Sam Ito") && sam.content.jsonText.contains("Sam Ross"))
        let nobody = await send(s, ["to": .string("Zed"), "text": .string("Hi")])
        #expect(nobody.isError)
        #expect(s.fake.calls.isEmpty, "nothing was sent")
    }

    /// FR-171: one person with several numbers and no conversation: the one Messages already knows
    /// on iMessage, else a mobile number, else the first number, else an address; the answer says
    /// which was used.
    // Validates: FR-171
    @Test func choosesAmongAPersonsNumbers() async throws {
        let s = try setup(recordIn: nil)
        let ann = await send(s, ["to": .string("Ann"), "text": .string("Hi")])
        #expect(!ann.isError, "\(ann.content.jsonText)")
        #expect(s.fake.lastArgs.prefix(2) == ["participant", "+15550003333"], "known to Messages on iMessage")
        #expect(ann.content.jsonText.contains("+15550003333"))
        #expect(ann.content.jsonText.contains("ann@example.com"), "names the others")
        let kim = await send(s, ["to": .string("Kim"), "text": .string("Hi")])
        #expect(s.fake.lastArgs.prefix(2) == ["participant", "+15550005555"], "the mobile number")
        #expect(kim.content.jsonText.contains("mobile"))
    }

    // Validates: FR-112, FR-153
    @Test func sendsAttachmentsFromPictures() async throws {
        let s = try setup()
        let file = FileManager.default.temporaryDirectory.appending(path: "report-\(UUID().uuidString).pdf")
        try Data("%PDF".utf8).write(to: file)
        let copied = Copied()
        let original = s.fake.answer
        s.fake.answer = { script, args in
            copied.data = args.last.flatMap { FileManager.default.contents(atPath: $0) }
            return try original(script, args)
        }
        let result = await send(s, ["to": .string("Sarah"), "attachments": .array([.string(file.path)])])
        #expect(!result.isError, "\(result.content.jsonText)")
        let sent = try #require(s.fake.lastArgs.last)
        #expect(sent.hasPrefix(s.staging.path), "copied to the Pictures folder first")
        #expect(copied.data == Data("%PDF".utf8), "the copy Messages was given held the file")
        #expect(s.fake.lastArgs[2] == "", "no text")
        // Spec 002 FR-153: once Messages has sent it, the copy and its folder are gone.
        #expect(!FileManager.default.fileExists(atPath: URL(filePath: sent).deletingLastPathComponent().path))
    }

    final class Copied: @unchecked Sendable { var data: Data? }

    @Test func missingFilesAreRefusedBeforeSending() async throws {
        let s = try setup()
        let result = await send(s, ["to": .string("Sarah"), "attachments": .array([.string("/nope/missing.jpg")])])
        #expect(result.isError)
        #expect(result.content.jsonText.contains("/nope/missing.jpg"))
        #expect(s.fake.calls.isEmpty)
    }

    /// One call sends: Latchkey asks for no confirmation of its own and adds no limit on sending;
    /// approving is Claude's app's job.
    // Validates: FR-115
    @Test func oneCallSendsWithoutAConfirmationOfItsOwn() async throws {
        let s = try setup()
        guard case .object(let schema) = s.send.tool.inputSchema, case .object(let props)? = schema["properties"] else {
            Issue.record("no schema")
            return
        }
        #expect(!props.keys.contains { $0.contains("confirm") || $0.contains("approve") }, "\(props.keys)")
        for n in 1...5 {
            let r = await send(s, ["to": .string("sarah"), "text": .string("Message \(n)")])
            #expect(!r.isError && !r.content.jsonText.lowercased().contains("confirm"), "\(r.content.jsonText)")
        }
        #expect(s.fake.calls.count == 5)
    }

    @Test func reportsAFailedSend() async throws {
        let s = try setup(error: 22)
        let result = await send(s, ["to": .string("Sarah"), "text": .string("Hi")])
        #expect(result.isError)
        #expect(result.content.jsonText.contains("couldn't send"))
    }

    @Test func needsSomethingToSend() async throws {
        let s = try setup()
        #expect(await send(s, ["to": .string("Sarah")]).isError)
        #expect(s.fake.calls.isEmpty)
    }

    // Validates: FR-153
    @Test func removesOldCopies() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "staging-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let old = dir.appending(path: "old.jpg")
        let fresh = dir.appending(path: "fresh.jpg")
        try Data([1]).write(to: old)
        try Data([1]).write(to: fresh)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -90_000)], ofItemAtPath: old.path)
        MessagesCapability.removeOldCopies(in: dir)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
    }

    /// Copies were only cleared when the next attachment was sent, so old ones could
    /// stay for days: the sweep also runs at start and then on a timer.
    // Validates: FR-153
    @Test func sweepsCopiesWithoutWaitingForTheNextSend() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "staging-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = dir.appending(path: "7D0CB0A7")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -5 * 86_400)], ofItemAtPath: old.path)
        let sweeper = MessagesCapability.sweepCopies(in: dir, every: .milliseconds(50))
        defer { sweeper.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: old.path), "removed at start, no send needed")
    }
}
