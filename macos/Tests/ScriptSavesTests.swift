import Foundation
import Testing

@testable import Latchkey

/// Scripts that save what they gather to a file as they go (FR-1770, FR-1771), and ones that leave work
/// behind (FR-1772).
@MainActor @Suite(.serialized) struct ScriptSavesTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "saves-\(UUID().uuidString)")

    func script(_ code: String, as file: String, in own: OwnPages, tasks: Bool = true) async throws
        -> (ToolResult, LockedBrowser)
    {
        let name = try await own.open(html: "<title>Archive</title>", base: URL(string: "https://archive.example/")!)
        let act = try #require(OwnPagesToolTests().tools(FakeSafariTabs(), own)["browser_act"])
        let r = await BrowserDownloads.$savesFolder.withValue(folder) {
            await BrowserCapability.CallLimit.$goesOn.withValue(.seconds(3)) {
                await CallTools.$takesTasks.withValue(tasks) {
                    await act.handler(
                        .object([
                            "action": .string("script"), "page": .string(name), "code": .string(code),
                            "save_as": .string(file),
                        ]))
                }
            }
        }
        return (r, try own.page(name))
    }

    func saved(_ name: String) -> String {
        (try? String(contentsOf: folder.appending(path: name), encoding: .utf8)) ?? ""
    }

    func result(_ goes: Ongoing) async throws -> ToolResult {
        try #require(await Deadline.first(within: .seconds(20)) { await goes.result() })
    }

    /// Hours of searching were lost with a closed page, and nothing showed how far they were (chats of 2026-12).
    // Validates: FR-1770, FR-1771
    @Test func aScriptSavesWhatItGathersAsItGoes() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer {
            own.closeAll()
            try? FileManager.default.removeItem(at: folder)
        }
        let (r, _) = try await script(
            #"for (let i = 1; i <= 6; i++) { save({id: i, name: "Åsa\n" + i}); progress(i + " of 6 done"); await new Promise(r => setTimeout(r, 1000)) } return "read 6""#,
            as: "births.jsonl", in: own)
        let file = folder.appending(path: "births.jsonl").path
        #expect(!r.isError && r.plainText.contains(file), "\(r.plainText)")
        let goes = try #require(r.goes)
        #expect(goes.left.contains(file))
        #expect(saved("births.jsonl").hasPrefix(#"{"id":1,"name":"Åsa\n1"}"# + "\n"), "there while the script runs")
        // Called apart: the compiler (Xcode 27.3) crashes on a call of what `#require` gives.
        let howFar = try #require(goes.now)
        let now = howFar()
        #expect(now.contains("has saved") && now.contains(" of 6 done"), "\(now)")
        let done = try await result(goes)
        #expect(!done.isError)
        #expect(done.plainText.contains("read 6"), "\(done.plainText)")
        #expect(done.plainText.contains("saved 6 lines"), "\(done.plainText)")
        #expect(saved("births.jsonl").split(separator: "\n").count == 6)
    }

    // Validates: FR-1770
    @Test func aFileIsNeverOverAnotherAndNoneIsLeftEmpty() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer {
            own.closeAll()
            try? FileManager.default.removeItem(at: folder)
        }
        _ = try await script("save('x'); return 'done'", as: "a", in: own)
        let (second, _) = try await script("save(2); return 'done'", as: "a", in: own)
        #expect(second.goes == nil && second.plainText.contains("saved 1 line to"), "\(second.plainText)")
        #expect(saved("a.jsonl") == "\"x\"\n" && saved("a 2.jsonl") == "2\n")
        let (none, _) = try await script("return 1", as: "none", in: own)
        #expect(none.plainText.contains("saved nothing"))
        _ = try await script("save(1); return 1", as: "../../up", in: own)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)).count == 3)
    }

    // Validates: FR-1770
    @Test func whatWasSavedStaysWhenTheScriptFailsOrItsPageIsClosed() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer {
            own.closeAll()
            try? FileManager.default.removeItem(at: folder)
        }
        let (r, _) = try await script("save(1); save(2); throw new Error('no stock')", as: "a", in: own)
        #expect(r.isError && r.plainText.contains("no stock"), "\(r.plainText)")
        #expect(r.plainText.contains("saved 2 lines"), "\(r.plainText)")
        let (long, page) = try await script("save(1); await new Promise(() => {})", as: "b", in: own)
        let goes = try #require(long.goes)
        own.close(page.name)
        #expect(try await result(goes).isError)
        #expect(saved("b.jsonl") == "1\n")
    }

    /// An app without tasks has the file to read, so the script goes on for it too.
    // Validates: FR-463e
    @Test func aScriptThatSavesGoesOnForAnyApp() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer {
            own.closeAll()
            try? FileManager.default.removeItem(at: folder)
        }
        let (r, _) = try await script(
            "for (let i = 0; i < 6; i++) { save(i); await new Promise(r => setTimeout(r, 1000)) }", as: "a", in: own,
            tasks: false)
        #expect(!r.isError && r.goes == nil && r.plainText.contains("files_read"), "\(r.plainText)")
        for _ in 0..<100 where saved("a.jsonl").split(separator: "\n").count < 6 {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(saved("a.jsonl") == "0\n1\n2\n3\n4\n5\n")
    }

    // Validates: FR-1770
    @Test func whatLatchkeyTypedIsHiddenInTheFile() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let saves = try ScriptSaves(
            name: "a", from: "https://archive.example/", in: folder, limit: 40,
            blanked: { $0.replacingOccurrences(of: "sesame", with: "•••") }, used: {})
        saves.write(.init(lines: ["\"open sesame\"", "\"two\nlines\""], said: "sesame"))
        #expect(saved("a.jsonl") == "\"open •••\"\n\"two lines\"\n")
        #expect(!saves.told.contains("sesame"))
        saves.write(.init(lines: [String(repeating: "x", count: 40)]))
        #expect(saves.stopped.contains("at most") && saves.told.contains("Not all was saved"))
        #expect(saved("a.jsonl") == "\"open •••\"\n\"two lines\"\n", "nothing of what was too much")
        saves.close()
    }

    /// The page shares its world with the script, so it can change what the script uses.
    // Validates: FR-1770
    @Test func aPageCantKeepAScriptsSavingGoing() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer {
            own.closeAll()
            try? FileManager.default.removeItem(at: folder)
        }
        let (r, _) = try await script(
            #"Array.prototype.toJSON = () => "[]"; Array.prototype.splice = Array.prototype.push = () => 7; for (let i = 0; i < 3; i++) save(i); JSON.stringify = () => "1\n2,\n3"; save(4); return "ended""#,
            as: "a", in: own)
        #expect(r.goes == nil && r.plainText.contains("ended"), "\(r.plainText)")
        #expect(saved("a.jsonl").hasPrefix("0\n1\n2\n"))
        #expect(ScriptSaves.taken("0,0,900000000\n") == nil && ScriptSaves.taken("unread") == nil)
        #expect(ScriptSaves.taken("1,0,1\n7\n2 of 3")?.said == "2 of 3")
    }

    /// A question of the page ends the wait for the script's result, but not what it saves.
    // Validates: FR-1770
    @Test func aQuestionLosesNothingThatWasSaved() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer {
            own.closeAll()
            try? FileManager.default.removeItem(at: folder)
        }
        let (r, page) = try await script("save(1); const ok = confirm('Go on?'); save(ok); return 1", as: "a", in: own)
        #expect(r.plainText.contains("Go on?") && r.plainText.contains("a.jsonl"), "\(r.plainText)")
        _ = try await page.answerDialog(ok: true, text: nil)
        for _ in 0..<100 where saved("a.jsonl") != "1\ntrue\n" { try await Task.sleep(for: .milliseconds(100)) }
        #expect(saved("a.jsonl") == "1\ntrue\n")
    }

    // Validates: FR-463e
    @Test func aSafariTabHasNoFile() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let act = try #require(OwnPagesToolTests().tools(FakeSafariTabs(), own)["browser_act"])
        let r = await BrowserDownloads.$savesFolder.withValue(folder) {
            await act.handler(
                .object([
                    "action": .string("script"), "tab": .string("10.1"), "code": .string("save(1)"),
                    "save_as": .string("a"),
                ]))
        }
        #expect(r.isError && r.plainText.contains("your own pages only"), "\(r.plainText)")
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// A loop that nobody awaits was taken for a script that had ended (chats of 2026-12).
    // Validates: FR-1772
    @Test(.enabled { await PageRequests.available }) func aScriptThatLeavesWorkBehindIsTold() async throws {
        let site = try await RegressionServerCasesTests().serve(["/": "<title>Shop</title>", "/n": "one"])
        defer { site.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let t = OwnPagesToolTests().tools(FakeSafariTabs(), own)
        let look = try #require(t["browser_look"]), act = try #require(t["browser_act"])
        let opened = await look.handler(.object(["url": .string("http://127.0.0.1:\(site.port)/")]))
        let name = try #require(OwnPagesToolTests().name(in: opened), "\(opened.plainText)")
        func run(_ code: String) async -> String {
            await act.handler(
                .object(["action": .string("script"), "page": .string(name), "code": .string(code)])
            ).plainText
        }
        #expect(await !run("await (await fetch('/n')).text()").contains("didn't await"))
        let loose = await run(
            "for (let i = 0; i < 5; i++) (async () => { for (;;) await fetch('/n?' + Math.random()) })(); 'started'")
        #expect(loose.contains("started") && loose.contains("didn't await"), "\(loose)")
    }
}
