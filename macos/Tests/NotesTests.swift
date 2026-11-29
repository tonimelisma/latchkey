import Foundation
import SQLite3
import Testing

@testable import Latchkey

@Suite struct NoteBodyTests {
    // Validates: FR-101
    @Test func decodesStylesChecklistsAndAttachments() throws {
        let data = NotesFixture.body(
            "Title\nHead\nItem\nTodo\nDone\n\u{FFFC}\nPlain",
            runs: [
                .init(length: 6, style: 0), .init(length: 5, style: 1), .init(length: 5, style: 100),
                .init(length: 5, style: 103, done: false), .init(length: 5, style: 103, done: true),
                .init(length: 1, attachment: ("A-1", "public.jpeg")), .init(length: 6),
            ])
        let body = try NoteBody.decode(data)
        #expect(
            body.markdown == """
                # Title
                ## Head
                - Item
                - [ ] Todo
                - [x] Done
                [image A-1]
                Plain
                """)
        #expect(body.attachments == [NoteBody.Attachment(id: "A-1", uti: "public.jpeg")])
        #expect(body.plainText.contains("Todo"))
    }

    @Test func indentsNestedLists() throws {
        let data = NotesFixture.body(
            "A\nB", runs: [.init(length: 2, style: 100), .init(length: 1, style: 100, indent: 1)])
        #expect(try NoteBody.decode(data).markdown == "- A\n  - B")
    }

    @Test func countsLengthsInUTF16LikeNotes() throws {
        // Notes measures runs in UTF-16 units: an emoji counts as 2.
        let data = NotesFixture.body("Hi 👋\nNext", runs: [.init(length: 6, style: 0), .init(length: 4)])
        #expect(try NoteBody.decode(data).markdown == "# Hi 👋\nNext")
    }

    @Test func rejectsGarbage() {
        #expect(throws: (any Error).self) { try NoteBody.decode(Data([1, 2, 3])) }
    }
}

@Suite struct NotesStoreTests {
    func store() throws -> NotesStore { try NotesStore(url: NotesFixture.make()) }

    // Validates: FR-101
    @Test func listsFoldersWithoutTrash() throws {
        let folders = try store().folders()
        #expect(folders.map(\.name) == ["Notes", "Trips"])
        #expect(folders.first?.noteCount == 3)
    }

    // Validates: FR-101
    @Test func searchesTitlesAndText() throws {
        let s = try store()
        let hits = try s.search("flights", folder: nil, limit: 10)
        #expect(hits.map(\.id) == ["N-LISBON"])
        #expect(hits.first?.snippet.contains("Flights booked") == true)
        #expect(
            try s.search("bread", folder: nil, limit: 10).map(\.id) == ["N-GROCERIES"], "body text, not just the title")
        #expect(try s.search("gone", folder: nil, limit: 10).isEmpty, "Recently Deleted is excluded")
        #expect(try s.search("flights", folder: "Notes", limit: 10).isEmpty, "folder filter")
    }

    /// A note whose folder was deleted under it still shows in Notes' "All" view, so it is found
    /// too, with no folder (2026-11-04: twelve such notes were invisible to Claude).
    // Validates: FR-101
    @Test func findsANoteWhoseFolderWasDeleted() throws {
        let url = try NotesFixture.make()
        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        sqlite3_exec(
            db,
            """
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK,Z_ENT,ZIDENTIFIER,ZTITLE2,ZFOLDERTYPE,ZMARKEDFORDELETION)
              VALUES (4,9,'F-GONE','Gone folder',0,1);
            INSERT INTO ZICCLOUDSYNCINGOBJECT
              (Z_PK,Z_ENT,ZIDENTIFIER,ZTITLE1,ZSNIPPET,ZFOLDER,ZNOTEDATA,ZMODIFICATIONDATE1,ZISPASSWORDPROTECTED)
              VALUES (15,12,'N-STRANDED','Stranded note','Hi',4,NULL,0,0);
            """, nil, nil, nil)
        sqlite3_close(db)
        let s = try NotesStore(url: url)
        let hits = try s.search("stranded", folder: nil, limit: 10)
        #expect(hits.map(\.id) == ["N-STRANDED"])
        #expect(hits.first?.folder == "")
        #expect(try s.read(id: "N-STRANDED").title == "Stranded note")
        #expect(try s.folders().map(\.name) == ["Notes", "Trips"], "the deleted folder isn't listed")
    }

    // Validates: FR-101
    @Test func emptyQueryListsRecentNotes() throws {
        let hits = try store().search("", folder: nil, limit: 10)
        #expect(hits.map(\.id) == ["N-GROCERIES", "N-SECRET", "N-LISBON", "N-IDEAS"], "newest first")
    }

    // Validates: FR-101
    @Test func readsANote() throws {
        let note = try store().read(id: "N-GROCERIES")
        #expect(note.title == "Groceries")
        #expect(note.folder == "Notes")
        #expect(note.text == "# Groceries\n- [x] Milk\n- [ ] Bread\nShop on Saturday")
        #expect(note.modified == NotesFixture.modified)
        #expect(!note.locked)
    }

    // Validates: FR-105
    @Test func lockedNotesStayClosed() throws {
        let note = try store().read(id: "N-SECRET")
        #expect(note.locked)
        #expect(note.text.isEmpty, "FR-105")
    }

    // Validates: FR-104
    @Test func findsAnAttachedImage() throws {
        let s = try store()
        let note = try s.read(id: "N-LISBON")
        #expect(note.attachments.map(\.id) == ["A-PHOTO"], "the tag isn't an attachment to Claude")
        #expect(note.text.hasSuffix("Hotel near Alfama #travel"))
        #expect(note.hasInlineItems)
        let image = try s.image(note: "N-LISBON", attachment: "A-PHOTO")
        #expect(image.mimeType == "image/png")
        #expect(!image.data.isEmpty)
    }

    @Test func unknownNoteIsAnError() throws {
        #expect(throws: NotesStore.Failure.self) { try store().read(id: "N-NOPE") }
    }
}

@Suite struct NotesToolTests {
    @Test func toolsDeclareTheirHints() {
        for tool in NotesCapability.readOperations(store: { nil }).map(\.tool) {
            #expect(tool.annotations?.readOnlyHint == true, "\(tool.name)")
            #expect(tool.annotations?.destructiveHint == false)
        }
    }

    @Test func searchToolAnswersWithStructuredResults() async throws {
        let s = try NotesStore(url: NotesFixture.make())
        let tools = NotesCapability.readOperations(store: { s })
        let search = try #require(tools.first { $0.tool.name == "notes_search" })
        let result = await search.handler(.object(["query": .string("lisbon")]))
        #expect(!result.isError)
        #expect(result.structuredContent?["notes"] != nil)
        #expect(result.content.jsonText.contains("Lisbon trip"))
    }

    /// Claude sees a note's image through the tool, not only the store.
    // Validates: FR-104
    @Test func theImageToolShowsANotesImage() async throws {
        let s = try NotesStore(url: NotesFixture.make())
        let tools = NotesCapability.readOperations(store: { s })
        let image = try #require(tools.first { $0.tool.name == "notes_image" })
        let r = await image.handler(.object(["note": .string("N-LISBON"), "attachment": .string("A-PHOTO")]))
        guard case .array(let items) = r.content, case .object(let first)? = items.first else {
            Issue.record("no content")
            return
        }
        #expect(!r.isError && first["type"] == .string("image") && first["mimeType"] == .string("image/png"))
    }

    /// A long note comes in parts that each fit in one answer, and the answer says how to read on.
    // Validates: FR-151
    @Test func aLongNoteComesInParts() async throws {
        let fake = FakeScripts()
        let long = String(repeating: "Paragraph of the long note. ", count: 2_000)  // 56,000 characters: two parts
        fake.answer = { _, _ in "Long\tNotes\t2026-10-22T09:30:00\tfalse\n" + long }
        let tools = NotesCapability.readOperations(
            store: { throw NotesStore.Failure.unknownLayout("test") }, scripts: fake)
        let read = try #require(tools.first { $0.tool.name == "notes_read" })
        let first = await read.handler(.object(["id": .string("x-coredata://S/ICNote/p1")]))
        let text = first.content.jsonText
        #expect(!first.isError && text.contains("read on with offset \(ResultLimit.characters)"), "\(text.prefix(300))")
        guard case .array(let items) = first.content, let shown = items.first?["text"]?.stringValue else {
            Issue.record("no text")
            return
        }
        #expect(shown.count <= ResultLimit.characters + 300)
        let rest = await read.handler(
            .object(["id": .string("x-coredata://S/ICNote/p1"), "offset": .number(Double(ResultLimit.characters))]))
        #expect(!rest.isError && !rest.content.jsonText.contains("read on with offset"))
    }

    // Validates: FR-140
    @Test func missingFullDiskAccessIsExplained() async {
        let tools = NotesCapability.readOperations(store: { nil })
        let result = await tools[0].handler(.object([:]))
        #expect(result.isError)
        #expect(result.content.jsonText.contains("Full Disk Access"))
    }
}
