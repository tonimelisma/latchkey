import Foundation
import Testing

@testable import Latchkey

/// Scripts that outlast their call, for an app that takes tasks (FR-463d).
@MainActor @Suite(.serialized) struct ScriptTaskTests {
    /// Runs `code` in a page of the AI's with a short time until it goes on; the page's name too.
    func script(_ code: String, in own: OwnPages, tasks: Bool = true) async throws -> (ToolResult, LockedBrowser) {
        let name = try await own.open(
            html: "<title>Shop</title><button>Buy</button>", base: URL(string: "https://shop.example/")!)
        let act = try #require(OwnPagesToolTests().tools(FakeSafariTabs(), own)["browser_act"])
        let r = await BrowserCapability.CallLimit.$goesOn.withValue(.seconds(1)) {
            await CallTools.$takesTasks.withValue(tasks) {
                await act.handler(
                    .object(["action": .string("script"), "page": .string(name), "code": .string(code)]))
            }
        }
        return (r, try own.page(name))
    }

    func result(_ goes: Ongoing) async throws -> ToolResult {
        try #require(await Deadline.first(within: .seconds(20)) { await goes.result() })
    }

    // Validates: FR-463d, FR-1076, FR-1077
    @Test func aScriptThatWaitsGoesOnWhileThePageIsUsed() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let (r, page) = try await script(
            "window.go = null; await new Promise(r => window.go = r); return 'all ' + 40 + 2",
            in: own)
        #expect(!r.isError && r.plainText.contains("still runs"), "\(r.plainText)")
        let goes = try #require(r.goes)
        #expect(try await page.run("document.title") == "Shop", "the page can be used")
        _ = try await page.run("window.go(); 1")
        let done = try await result(goes)
        #expect(!done.isError && done.plainText.contains("all 402"), "\(done.plainText)")
    }

    // Validates: FR-463d
    @Test func aShortScriptIsAnsweredAtOnce() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let (r, _) = try await script("1 + 1", in: own)
        #expect(r.goes == nil && r.plainText.contains("2"))
    }

    /// Only the AI can answer the page's question, so the task ends with it.
    // Validates: FR-463d
    @Test func aQuestionOfThePageEndsTheTask() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let (r, _) = try await script(
            "await new Promise(r => setTimeout(r, 6000)); return confirm('Remove item?')", in: own)
        let done = try await result(try #require(r.goes))
        #expect(!done.isError && done.plainText.contains("Remove item?"), "\(done.plainText)")
    }

    // Validates: FR-463d
    @Test func aPageThatIsClosedEndsTheTask() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let (r, page) = try await script("await new Promise(() => {})", in: own)
        let goes = try #require(r.goes)
        own.close(page.name)
        #expect(try await result(goes).isError)
    }

    /// The script goes with its document, and stopping its task then leaves the new page as it is.
    // Validates: FR-463d, FR-1078
    @Test func anotherAddressEndsTheTaskAndIsntLoadedAgain() async throws {
        let site = try await RegressionServerCasesTests().serve(["/other": "<title>Other</title><p>Here</p>"])
        defer { site.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let (r, page) = try await script("await new Promise(() => {})", in: own)
        let goes = try #require(r.goes)
        _ = try await page.open("http://127.0.0.1:\(site.port)/other")
        _ = try await page.run("window.typed = 'kept'; 1")
        await goes.stop()
        #expect(try await page.run("document.title + window.typed") == "Otherkept")
        #expect(try await result(goes).plainText.isEmpty == false, "the task ended")
    }

    /// The call was given up while its script waited for the page to come back from an earlier one.
    // Validates: FR-463c, FR-463d
    @Test func aScriptStillWaitingToStartDoesNotStartOnceItsCallIsGivenUp() async throws {
        let site = try await RegressionServerCasesTests().serve(["/": "<title>Shop</title>"])
        defer { site.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let name = try await own.open(html: "<title>Shop</title>", base: URL(string: "https://shop.example/")!)
        let page = try own.page(name)
        _ = try await page.open("http://127.0.0.1:\(site.port)/")
        let busy = Task { try await page.run("while (true) {}") }
        try await Task.sleep(for: .seconds(1))
        busy.cancel()  // the page is stopped and loaded again from here
        try await Task.sleep(for: .milliseconds(200))
        let late = Task { try await page.run("window.bought = 1; 1", goingOnAfter: .seconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        late.cancel()
        _ = await Deadline.first(within: .seconds(10)) { try? await late.value }
        #expect(try await page.run("String(window.bought)") == "undefined")
    }

    // Validates: FR-1078
    @Test func stoppingAScriptsTaskEndsTheScript() async throws {
        let site = try await RegressionServerCasesTests().serve(["/": "<title>Shop</title><button>Buy</button>"])
        defer { site.stop() }
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let t = OwnPagesToolTests().tools(FakeSafariTabs(), own)
        let look = try #require(t["browser_look"]), act = try #require(t["browser_act"])
        let opened = await look.handler(.object(["url": .string("http://127.0.0.1:\(site.port)/")]))
        let name = try #require(OwnPagesToolTests().name(in: opened), "\(opened.plainText)")
        let r = await BrowserCapability.CallLimit.$goesOn.withValue(.seconds(1)) {
            await CallTools.$takesTasks.withValue(true) {
                await act.handler(
                    .object([
                        "action": .string("script"), "page": .string(name),
                        "code": .string("window.mark = 'here'; await new Promise(() => {})"),
                    ]))
            }
        }
        let goes = try #require(r.goes)
        let done = Task { await goes.result() }
        await goes.stop()
        #expect(await Deadline.first(within: .seconds(10)) { await done.value } != nil, "the script's wait ended")
        #expect(try await own.page(name).run("String(window.mark) + document.title") == "undefinedShop")
    }

    /// A page kept busy by its script isn't left so: the script is stopped at the call's limit, as before.
    // Validates: FR-463d
    @Test func aBusyScriptDoesNotGoOn() async throws {
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let clock = ManualClock()
        let call = Task {
            try await BrowserCapability.CallLimit.$clock.withValue(clock) {
                try await script("while (true) {}", in: own)
            }
        }
        #expect(await clock.waitForSleepers(1))
        try await Task.sleep(for: .seconds(6))  // it was asked whether it still answers, for 3 s
        clock.advance(by: BrowserCapability.CallLimit.limit)
        let (r, _) = try await call.value
        #expect(r.isError && r.goes == nil && r.plainText.contains("stopped"), "\(r.plainText)")
    }

    /// A Safari tab of the AI's is looked at until its script ends. One of the owner's is known only
    /// during a call, so a script there gets the plain answer.
    // Validates: FR-463d
    @Test func aScriptInASafariTabOfTheAIsGoesOnButNotInTheOwners() async throws {
        let fake = FakeSafariTabs()
        fake.scriptGives = nil
        let own = OwnPages(cookies: { [] }, isLocked: { false })
        defer { own.closeAll() }
        let t = OwnPagesToolTests().tools(fake, own)
        let look = try #require(t["browser_look"]), act = try #require(t["browser_act"])
        let shown = await look.handler(
            .object(["url": .string("https://www.shop.example/cart"), "show_in_safari": .bool(true)]))
        let name = try #require(OwnPagesToolTests().name(in: shown), "\(shown.plainText)")
        func run(_ place: [String: JSONValue]) async -> ToolResult {
            await BrowserCapability.CallLimit.$goesOn.withValue(.seconds(1)) {
                await CallTools.$takesTasks.withValue(true) {
                    await act.handler(
                        .object(
                            place.merging(["action": .string("script"), "code": .string("await work()")]) { a, _ in a })
                    )
                }
            }
        }
        let owners = await run(["tab": .string("10.1")])
        #expect(owners.goes == nil && owners.plainText.contains("still running"), "\(owners.plainText)")
        let r = await run(["page": .string(name)])
        let goes = try #require(r.goes, "\(r.plainText)")
        fake.scriptGives = "all 42"
        let done = try await result(goes)
        #expect(!done.isError && done.plainText.contains("all 42"), "\(done.plainText)")
    }
}
