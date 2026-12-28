import Foundation

/// Sign-in (spec 013, contract `contracts/login-tools.md`): Claude lists the sites Latchkey can
/// sign in to, and asks Latchkey to type a saved user name, password, or code into a field of one
/// of its own pages and press the button Claude names. Latchkey types the secret; Claude never
/// sees it, and Claude reads the page and decides what happened (decided 2026-11-22: "Fill-only
/// tool").
enum LoginsCapability {
    @MainActor static func make(store: SignInStore = .shared, own: OwnPages = BrowserCapability.ownPages) -> Capability
    {
        Capability(
            id: CapabilityRegistry.logins, title: "Sign-in",
            summary: "Sign in to sites with your passwords from Passwords", readTools: [find(store: store)],
            writeTools: [fill(store: store, own: own)], levels: [.off, .readWrite], onTitle: "On")
    }

    static let noneYet =
        "Latchkey holds no sign-ins yet. The Mac's owner can hand them over from Latchkey's menu: Export Passwords to Latchkey…"
    static let unreadable =
        "Latchkey can't read its sign-ins right now (the Mac may not have been unlocked since it started). Try again later."

    /// What a fill's answer may say a field is: only the shapes Latchkey's scripts make ("email",
    /// "text box", "number (not a code)", "4 boxes for a 6-character code"; for a covered
    /// field, a reference and a tag), else nil, so a page can't put its own words into Latchkey's
    /// answer (security review 2026-11-26).
    /// A fill script's answer: `{ step, boxes, is, why }`.
    struct Step: Decodable {
        var step: String
        var boxes: Int?
        var `is`: String?
        /// Why Latchkey stopped typing (Latchkey's own browser): a step, never a character.
        var why: String?
    }

    /// A fill script's answer as Latchkey may repeat it. In Safari the answer comes from the
    /// page's own world, whose `JSON.stringify` a page can replace: only Latchkey's own browser
    /// (its isolated world and Swift) says why, and what a field is is said only in Latchkey's own
    /// shapes (security review 2026-11-26: page text in the trusted answer).
    static func heard(_ detail: String, fromSafari: Bool) -> Step {
        var got = (try? JSONDecoder().decode(Step.self, from: Data(detail.utf8))) ?? Step(step: "unheld")
        if fromSafari { got.why = nil }
        got.is = got.is.flatMap { saidKind($0, step: got.step) }
        return got
    }

    static func saidKind(_ s: String, step: String) -> String? {
        if step == "covered" {
            // A reference of Latchkey's (e12) and a standard tag; the words drawn over it («…»)
            // are page text, left out.
            let parts = (s.split(separator: "«", maxSplits: 1).first ?? "").split(separator: " ").map(String.init)
            let ref = parts.count == 2 && parts[0].range(of: #"^e[0-9]{1,5}$"#, options: .regularExpression) != nil
            guard parts.count == 1 || ref, let tag = parts.last, tags.contains(tag) else { return nil }
            return parts.joined(separator: " ")
        }
        if s.range(of: #"^[0-9]{1,3} boxes for a [0-9]{1,3}-character code$"#, options: .regularExpression) != nil {
            return s
        }
        var base = s
        for end in [" box", " (not a code)"] where base.hasSuffix(end) { base.removeLast(end.count) }
        return kinds.contains(base) ? s : nil
    }

    /// What a field can be, as the fill scripts say it: an input's type or a tag's name.
    static let kinds: Set<String> = [
        "text", "email", "tel", "number", "password", "search", "url", "date", "datetime-local", "month",
        "week", "time", "color", "checkbox", "radio", "file", "hidden", "range", "submit", "button", "reset",
        "image", "textarea", "select", "div", "span", "label",
    ]
    /// Standard tags an element drawn over a field can be.
    static let tags: Set<String> = [
        "div", "span", "section", "header", "footer", "nav", "main", "aside", "article", "form", "label",
        "button", "a", "p", "img", "svg", "iframe", "dialog", "input", "textarea", "select", "ul", "li",
        "table", "td", "h1", "h2", "h3", "canvas", "video", "body", "html",
    ]

    static func find(store: SignInStore) -> ToolEntry {
        ToolEntry(
            tool: .make(
                "logins_find", title: "Find Saved Sign-ins",
                description: """
                    Lists the sites the owner has saved a sign-in for, with each user name and whether Latchkey \
                    also has its verification code. Use it when a website asks for a sign-in. Any it \
                    lists, the owner exported from Apple's Passwords app to Latchkey so that their AI can sign in to \
                    sites for them. \
                    Never shows a password or a code. With site: only sign-ins for that site. logins_fill fills \
                    one into a page of yours.
                    """,
                input: ["site": .stringParam("Only sign-ins for this site, like github.com")], readOnly: true),
            handler: { args in
                let logins: [SavedSignIn]
                let imported: Date
                switch store.load() {
                case .none: return .text(noneYet)
                case .unreadable: return .text(unreadable, isError: true)
                case .some(let c):
                    guard !c.logins.isEmpty else { return .text(noneYet) }
                    logins = distinct(c.logins)
                    imported = c.imported
                }
                let wanted = args["site"]?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
                let key = wanted.isEmpty ? nil : (SiteMatch.site(of: wanted) ?? wanted)
                let shown = logins.filter { l in
                    guard let key else { return true }
                    return l.site.contains(key) || key.hasSuffix("." + l.site) || key == l.site
                }
                .sorted { ($0.site, $0.user.lowercased()) < ($1.site, $1.user.lowercased()) }
                let when = imported.formatted(date: .abbreviated, time: .shortened)
                guard !shown.isEmpty else {
                    return .text(
                        "No saved sign-in for \(wanted). Latchkey holds \(logins.count) from Passwords (taken in \(when))."
                    )
                }
                // Totals first, codes said either way (a problem report: with no
                // marker at all, "none has a code" read like a missing marker).
                let sites = Set(shown.map(\.site)).count
                let codes = shown.filter { $0.otp != nil }.count
                var out =
                    "Saved sign-ins (from the owner's Passwords, taken in \(when)); type one into a page with logins_fill.\n"
                    + "\(shown.count) sign-in\(shown.count == 1 ? "" : "s") for \(sites) site\(sites == 1 ? "" : "s"); "
                    + (codes == 0
                        ? "none has a verification code in Passwords.\n"
                        : "\(codes) with a verification code, marked below; the rest have none.\n")
                var left = 0
                for l in shown {
                    let same = twins(of: l, in: logins)
                    let number =
                        same.count > 1
                        ? " (number \(same.firstIndex(of: l)! + 1) of \(same.count) with this user name: \"\(l.title.prefix(100))\")"
                        : ""
                    let line =
                        "- \(l.site) — \(l.user.isEmpty ? "(no user name)" : l.user)" + number
                        + (l.otp != nil ? " (has a verification code)" : "") + "\n"
                    if out.count + line.count > ResultLimit.characters - 100 {
                        left += 1
                        continue
                    }
                    out += line
                }
                if left > 0 { out += "\(left) more didn't fit: pass site to narrow the list." }
                return .text(out)
            })
    }

    static let fillText = """
        Fills the owner's saved sign-in into a website's sign-in page, as a password manager does. Use \
        it when the owner's task needs a site to be signed in and Latchkey has a sign-in for it \
        (logins_find lists them). Any sign-ins it holds, the owner exported from Apple's Passwords \
        app to Latchkey so that their AI can sign in to sites for them, and approved that export on their Mac; \
        they aren't asked again for each sign-in. Latchkey holds the password and fills it in itself, \
        only on the saved site's own https pages, and never gives it to you.

        Each call fills one field (fill: user, password, or code) of a page you opened with \
        browser_look, then presses the button named in press, empties a password or code it filled in, \
        and answers with the page as it is. It doesn't judge the page: read the page after each fill and \
        judge for yourself whether the site is signed in, asks for a code, or shows a check. It presses nothing else: a button like \
        "Text me" is for browser_act. It works in Latchkey's own browser and in your Safari tabs, \
        never in the owner's own tabs.

        A verification code comes from Passwords when Latchkey has it there. One the site texted or \
        emailed can be filled in three ways, any of which works: code, read by you in the owner's \
        texts (messages_find, messages_read) or email (your own email tool, else mail_find and \
        mail_read), and afterwards cleared with messages_delete or mail_archive; code_from, where \
        Latchkey finds it; or code with check_code, where Latchkey checks it. A code can take a while \
        to come: look again, or call again. When the site offers a choice, take a text or an email, \
        not WhatsApp: WhatsApp usually shows sign-in codes only on the owner's phone, not on the \
        Mac. If WhatsApp is the only way, ask the owner for the code and pass it as code.

        A sign-in that fails in Latchkey's own browser but would work in Safari may end with no word: \
        the site ends it, the same sign-in page comes back with no error, or a button does nothing. \
        Latchkey can't tell why, so judge from the page; that is a bug in Latchkey. While the Mac is \
        unlocked, browser_look sign_in_again moves the page into a background Safari tab, to sign in \
        there; while it is locked, tell the owner the site needs the Mac unlocked. Either way, \
        send a problem report with the feedback tool, never with a password or code in it.
        """

    /// `finder`, `cleanup` and `events`: the shared ones unless a test gives its own.
    static func fill(
        store: SignInStore, own: OwnPages, finder: CodeFinder? = nil, cleanup: PendingCleanup? = nil,
        events: EventLog = .shared, patience: Duration = .seconds(15)
    ) -> ToolEntry {
        ToolEntry(
            tool: .make(
                "logins_fill", title: "Fill a Saved Sign-in",
                description: fillText,
                input: [
                    "page": .stringParam("Your page, by the name browser_look gave, like p4k2"),
                    "field": .stringParam("The field to fill in, by its reference from browser_look, like e18"),
                    "fill": .enumParam(
                        ["user", "password", "code"],
                        "Which saved detail to fill in: the user name, the password, or a code"),
                    "press": .stringParam(
                        "The button to press right after, like e21 for Sign On or Continue (needed with password and code)"
                    ),
                    "user": .stringParam("Which saved user name, when logins_find lists several for the site"),
                    "number": .integerParam(
                        "Which sign-in, when logins_find lists several with the same user name: the number it gives"),
                    "code": .stringParam(
                        "With fill code: a code you read in the owner's texts or email, or the owner gave (left out: the one "
                            + "from Passwords)"
                    ),
                    "code_from": .enumParam(
                        ["text", "email"],
                        "With fill code: Latchkey finds the site's newest code in the owner's texts or email, fills it in without "
                            + "showing it to you, then deletes the text or archives the email (if Messages or Mail is Read & write; "
                            + "at the next unlock while locked)"
                    ),
                    "check_code": .boolParam(
                        "With code: fill it in only if a recent text that doesn't name another site, or an email that names this one, "
                            + "holds it, then clear that message as code_from does"),
                ], required: ["field", "fill"], readOnly: false, destructive: false, openWorld: true,
                deadlineMS: 30_000),
            handler: { args in
                own.secrets.blanked(
                    await BrowserCapability.run {
                        let (f, c) = await MainActor.run {
                            (finder ?? CodeFinder.shared, cleanup ?? PendingCleanup.shared)
                        }
                        return try await fill(
                            args, store: store, own: own, finder: f, cleanup: c, events: events, patience: patience)
                    })
            })
    }

    private static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    private enum Target {
        case own(LockedBrowser)
        case safari(String, SafariBrowser)
    }

    private static func fill(
        _ args: JSONValue, store: SignInStore, own: OwnPages, finder: CodeFinder, cleanup: PendingCleanup,
        events: EventLog, patience: Duration
    ) async throws -> ToolResult {
        func arg(_ k: String) -> String { args[k]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let name = arg("page").isEmpty ? nil : arg("page")
        let field = arg("field"), kind = arg("fill"), press = arg("press"), wantedUser = arg("user")
        let givenCode = arg("code"), codeFrom = arg("code_from")
        let checkCode = args["check_code"]?.boolValue ?? false
        guard !field.isEmpty else { return .text("Name the field to type into with field, like e18.", isError: true) }
        guard ["user", "password", "code"].contains(kind) else {
            return .text("fill must be user, password, or code.", isError: true)
        }
        // FR-1376: the codes experiment's three ways, one at a time.
        if !codeFrom.isEmpty {
            guard ["text", "email"].contains(codeFrom) else {
                return .text("code_from must be text or email.", isError: true)
            }
            guard kind == "code", givenCode.isEmpty, !checkCode else {
                return .text("code_from goes with fill code alone, without code or check_code.", isError: true)
            }
        }
        if checkCode, givenCode.isEmpty || kind != "code" {
            return .text("check_code goes with fill code and the code you pass as code.", isError: true)
        }
        if kind != "user", press.isEmpty {
            return .text(
                "With \(kind), name the button to press right after with press (like Sign On or Continue): a \(kind) never stays typed in the page.",
                isError: true)
        }
        // FR-1364: a code Claude read in the owner's email with its own tool.
        if !givenCode.isEmpty, givenCode.range(of: #"^[A-Za-z0-9-]{4,10}$"#, options: .regularExpression) == nil {
            return .text("code must be the verification code alone: 4 to 10 letters or digits.", isError: true)
        }
        let target: Target = try await MainActor.run {
            if let s = own.safariCalled(name) { return .safari(s.name, s.browser) }
            return .own(try own.page(name))
        }
        let run: @Sendable (String) async throws -> (detail: String, page: PageScripts.Page, address: String)
        // FR-1311: empties what was typed; in Latchkey's own browser also in the page's frames
        // it typed into.
        let clearing: @Sendable (String) async throws -> (detail: String, page: PageScripts.Page, address: String)
        let click: (String) async throws -> PageScripts.Page
        switch target {
        case .own(let l):
            run = { try await l.signInScript($0, navigates: false) }
            clearing = { try await l.clearSignIn($0) }
            click = { try await l.click($0) }
        case .safari(_, let s):
            run = { try await s.signInScript($0, navigates: false) }
            clearing = { try await s.signInScript($0, navigates: false) }
            click = { try await s.click($0) }
        }
        func answer(_ said: String, _ page: PageScripts.Page, isError: Bool = false) async -> ToolResult {
            var r: ToolResult
            switch target {
            case .own(let l):
                r = await BrowserCapability.told(.text(said + "\n\n" + PageScripts.answer(page)), l)
            case .safari(let n, let s): r = await BrowserCapability.safariAnswer(page, n, s, note: said + "\n\n")
            }
            r.isError = isError
            return r
        }
        let logins: [SavedSignIn]
        switch store.load() {
        case .none: return .text(noneYet, isError: true)
        case .unreadable: return .text(unreadable, isError: true)
        case .some(let c): logins = distinct(c.logins)
        }
        // The page's address as the browser has it: a page's script can't make itself another site.
        let here0 = try await run(PageScripts.signInHere)
        let address = here0.address
        let host = BrowserCapability.host(address)
        guard address.lowercased().hasPrefix("https:") else {
            return .text(
                "Latchkey types sign-ins only on https pages; this page is \(address.prefix(200)).", isError: true)
        }
        // The sign-in saved for this very page first, then one for a site it is under, then one
        // elsewhere on the same registered site.
        let pageHost = host.lowercased()
        func near(_ l: SavedSignIn) -> Int { l.site == pageHost ? 0 : pageHost.hasSuffix("." + l.site) ? 1 : 2 }
        let here = logins.filter { SiteMatch.fills(site: $0.site, on: address) }.sorted { near($0) < near($1) }
        guard !here.isEmpty else {
            let sites = Array(Set(logins.map(\.site))).sorted()
            return .text(
                "Latchkey holds no saved sign-in for \(host) (this page). "
                    + (sites.isEmpty
                        ? ""
                        : "It holds sign-ins for: \(sites.prefix(20).joined(separator: ", "))\(sites.count > 20 ? ", …" : "") (logins_find lists them all)."),
                isError: true)
        }
        var chosen = here
        if !wantedUser.isEmpty {
            chosen = here.filter { $0.user.caseInsensitiveCompare(wantedUser) == .orderedSame }
            guard !chosen.isEmpty else {
                return .text(
                    "\(host) has no saved sign-in for \(wantedUser). Its user names: \(users(here)).", isError: true)
            }
        }
        // A code Claude passes is Claude's own: no saved sign-in needs choosing (a
        // problem report: a site with several sign-ins asked for one).
        if Set(chosen.map { $0.user.lowercased() }).count > 1,
            !(kind == "code" && (!givenCode.isEmpty || !codeFrom.isEmpty))
        {
            return .text("\(host) has several saved sign-ins: \(users(chosen)). Call again with user.", isError: true)
        }
        let same = twins(of: chosen[0], in: chosen)
        let number = try args.integer("number", in: 1...1000)
        if let number, number > same.count {
            return .text(
                "\(chosen[0].site) has \(same.count) saved sign-in\(same.count == 1 ? "" : "s") for \(users([chosen[0]])), so there is no number \(number).",
                isError: true)
        }
        if number == nil, same.count > 1, kind != "user", givenCode.isEmpty, codeFrom.isEmpty {
            let titles = same.enumerated().map { "\($0 + 1) (\"\($1.title.prefix(100))\")" }.joined(separator: ", ")
            return .text(
                "\(chosen[0].site) has \(same.count) different saved sign-ins for \(users([chosen[0]])): \(titles). Nothing was typed. Call again with number.",
                isError: true)
        }
        let login = same[(number ?? 1) - 1]
        // FR-1321, FR-1328: only on the saved site, by the browser's own address, checked again in
        // the page just before typing.
        guard let fillHost = PageScripts.fillHost(login, address: address) else {
            return .text("Latchkey types \(login.site)'s sign-in only on \(login.site)'s own pages.", isError: true)
        }
        let who = login.user.isEmpty ? "" : " (\(login.user))"
        let which = number.map { ", number \($0) (\"\(login.title.prefix(100))\")," } ?? ""

        // What to type.
        var value = ""
        var fromPasswords = false
        // Counted as used only once typed: a field that refused it leaves it for the next call.
        var usedStep: UInt64?
        // The text or email Latchkey found the code in (ways 2 and 3): counted as used, and
        // deleted or archived, once the code is typed and sent.
        var foundIn: String?
        switch kind {
        case "user":
            guard !login.user.isEmpty else { return .text("\(host)'s saved sign-in has no user name.", isError: true) }
            value = login.user
        case "password":
            value = login.password
        default:
            if !codeFrom.isEmpty {
                // Way 2: Latchkey finds the code; Claude never sees it.
                let email = codeFrom == "email"
                guard await finder.readable(email: email) else {
                    return .text(
                        email
                            ? "Latchkey can't read the owner's email: Mail is Off in Latchkey's settings. Nothing was typed."
                            : "Latchkey can't read the owner's texts: Messages is Off in Latchkey's settings. Nothing was typed.",
                        isError: true)
                }
                let since = await finder.since(login.site)
                guard let found = await finder.find(site: login.site, email: email, since: since) else {
                    let ago = Int(Date().timeIntervalSince(since))
                    return await answer(
                        "No \(email ? "email" : "text") with a code for \(login.site) has come since \(clock(since)) (\(ago) seconds ago), so nothing was typed. If the site said it sent one, wait as long as you like and call again.",
                        here0.page)
                }
                value = found.code
                foundIn = found.id
            } else if !givenCode.isEmpty {
                if checkCode {
                    // Way 3: Claude's code, typed only when a message for this site holds it.
                    let since = await finder.since(login.site)
                    guard let id = await finder.holding(givenCode, site: login.site, since: since) else {
                        return await answer(
                            "No text or email for \(login.site) since \(clock(since)) holds that code, so nothing was typed. Pass the code from the newest message, or call without check_code.",
                            here0.page, isError: true)
                    }
                    foundIn = id
                }
                value = givenCode
            } else if let totp = login.otp.flatMap({ TOTP(uri: $0) }) {
                // FR-1324's rule that stays: each 30-second code is typed once.
                let at = Date()
                let step = totp.step(at: at)
                guard store.mayUseCode(login, step: step) else {
                    let left =
                        Int(
                            Double(totp.period)
                                - at.timeIntervalSince1970.truncatingRemainder(dividingBy: Double(totp.period))) + 1
                    return await answer(
                        "This code from Passwords was already typed; the next one comes in \(left) seconds: call again then.",
                        here0.page)
                }
                value = totp.code(at: at)
                usedStep = step
                fromPasswords = true
            } else {
                // decided 2026-11-22: "The agent reads the messages, archives them etc".
                return await answer(
                    "Latchkey holds no code generator for \(login.site) in Passwords, so nothing was typed. Read the code yourself (a text with messages_find and messages_read, an email with your own email tool or mail_find and mail_read), then call again with code.",
                    here0.page, isError: true)
            }
        }

        // Before anything is typed: no answer shows it from here on (FR-1372).
        if kind != "user" { own.secrets.add(value, code: kind == "code") }
        // The button is on the page before anything is typed, so a button gone after the typing
        // can only be the page going on by itself (review 2026-11-22: a wrong reference must not
        // count as sent and clean up the code's message).
        if !press.isEmpty {
            let sends: String
            do {
                if case .own(let l) = target, OtherFrames.frameNumber(press) != nil {
                    // A button of a frame (a sign-in frame's own Sign in), in that frame's list.
                    guard await l.hasFrameControl(press) else { throw SafariBrowser.Failure.elementMissing(press) }
                    // Where a frame's form goes is left to the navigation guard (`refusePlainHTTP`),
                    // which stops a plain-HTTP navigation of any frame.
                    sends = #"{"sends":""}"#
                } else {
                    sends = try await run(PageScripts.pressSends(press)).detail
                }
            } catch SafariBrowser.Failure.elementMissing {
                return .text(
                    "There's no \(press) on the page to press, so nothing was typed. Read the page again with browser_look.",
                    isError: true)
            }
            // A secret goes only over https (FR-421b, ADR 0228): a button whose form says it goes
            // to a plain-HTTP address gets nothing typed. An early answer only: in Latchkey's own
            // browser the navigation itself is stopped (`refusePlainHTTP`), whatever the page does.
            if !PageScripts.pressSendsSafely(sends) {
                return .text(
                    "The \(press) sends the form to a plain-HTTP address (or Latchkey couldn't tell where), so nothing was typed: Latchkey sends sign-ins only over https.",
                    isError: true)
            }
        }
        // Type, then press, then empty what was typed (FR-1311), whatever happened in between.
        let typed: Step
        // Whatever stopped the typing, what was typed is emptied (FR-1311, FR-1377; security
        // review 2026-11-25: a page that changed between code boxes kept the digits typed), also
        // when the relay cancelled the call: shielded from that cancellation, which would end
        // Safari's `osascript` before it reached the page, within 10 s of its own (FR-1378).
        // The task keeps the call's steps (task-locals): logins_fill isn't under
        // `BrowserCapability.bounded`, whose `closeActing` would stop the clean-up's script.
        // `typed`: this call's typing had begun, so a user name it typed goes too; one an earlier
        // call filled in stays.
        func clear(typed: Bool = false) async -> PageScripts.Page? {
            let code = typed && kind == "user" ? PageScripts.clearSignInAndUserName : PageScripts.clearSignIn
            let page = await Deadline.shielded(within: .seconds(10)) { try? await clearing(code).page }
            // Instrumentation: a secret that may still be in the page (never the secret itself).
            if page == nil {
                events.record(
                    .browser, "Sign-in on \(host): emptying the typed field failed or took over 10 s", error: true,
                    systemLog: false)
            }
            return page
        }
        func emptied() async { _ = await clear(typed: true) }
        do {
            let detail: String
            switch target {
            case .own(let l):
                // A secret goes only over https (FR-421b): from now until well after the press and
                // the emptying, the page can't go to plain HTTP, the form's own address included.
                await MainActor.run { l.refusePlainHTTP(for: .seconds(90)) }
                // Spec 013 FR-1377: real keys in Latchkey's own browser.
                detail = try await l.fillReal(
                    ref: field, kind: kind, value: value, host: fillHost,
                    framesHost: { PageScripts.fillHost(login, frames: $0) })
            case .safari:
                detail = try await run(PageScripts.fillField(ref: field, kind: kind, value: value, host: fillHost))
                    .detail
            }
            var safari = false
            if case .safari = target { safari = true }
            typed = Self.heard(detail, fromSafari: safari)
        } catch SafariBrowser.Failure.elementMissing {
            _ = await clear()
            return .text(
                "There's no \(field) on the page now (it may have changed). Read it again with browser_look.",
                isError: true)
        } catch {
            await emptied()
            throw error
        }
        switch typed.step {
        case "filled": break
        case "wrongsite":
            return .text(
                "The page went to another site before Latchkey typed anything, so nothing was typed.", isError: true)
        case "othersite":
            // Spec 013 DL-316, FR-1379: only the saved site's own frames.
            return .text(
                "\(field) is in a frame that isn't https on \(login.site) (another site's, or inside one), so nothing was typed: Latchkey types \(login.site)'s sign-in only into its own pages and frames.",
                isError: true)
        case "covered":
            let page = await clear() ?? here0.page
            return await answer(
                "\(field) is under another element on the page (\(typed.is ?? "something else")), so a click on it wouldn't reach it: nothing was typed or pressed. Read the page and close what covers it first.",
                page, isError: true)
        case "notfield":
            let what = typed.is ?? "another kind of"
            let wanted =
                kind == "password"
                ? "a password field" : kind == "user" ? "a text or email field" : "a code field or box"
            let page = await clear() ?? here0.page
            let said =
                what == "password" && kind == "user"
                ? "\(field) is a password field: Latchkey types the user name only into a text, email, or phone field."
                : "\(field) isn't \(wanted) (it is a \(what) field)."
            return await answer(said + " Nothing was typed or pressed.", page, isError: true)
        default:
            let cleared = await clear(typed: true)
            let why = typed.why ?? ""
            return await answer(
                "\(field) didn't hold the saved \(kind == "user" ? "user name" : kind)"
                    + (why.isEmpty ? " (the page changed it)" : ": \(why)")
                    + ", so nothing was pressed"
                    + (cleared == nil
                        ? "; Latchkey couldn't empty the field: read the page with browser_look."
                        : " and the field was emptied."),
                cleared ?? here0.page, isError: true)
        }
        if let usedStep { store.usedCode(login, step: usedStep) }
        // Ways 2 and 3 look for codes that came after the password Latchkey typed here.
        if kind == "password" { await finder.passwordTyped(login.site) }
        var page = here0.page
        var pressed = ""
        if !press.isEmpty {
            do {
                page = try await click(press)
                pressed = ", then pressed \(press)"
            } catch SafariBrowser.Failure.elementMissing {
                // The page went on by itself once the last character was in (a
                // site's code boxes): what was typed was taken; said as it is,
                // and cleaned up as usual.
                pressed =
                    "; \(press) was no longer on the page after the typing (the page had changed by itself), so nothing was pressed"
                page = (try? await run(PageScripts.signInHere))?.page ?? page
            } catch {
                let cleared = await clear(typed: true)
                // The relay gave up on the call: said as Latchkey's own stop (BrowserCapability.run).
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                let why = (error as? SafariBrowser.Failure).map(BrowserCapability.explain) ?? "\(error)"
                return await answer(
                    "Typed into \(field), but pressing \(press) didn't work: \(why) "
                        + (cleared == nil
                            ? "Latchkey couldn't empty the field: read the page with browser_look."
                            : "The field was emptied."),
                    cleared ?? page, isError: true)
            }
        }
        var after = ""
        if kind != "user" {
            // FR-1371a: a page may do something else first, its button turned off meanwhile, and
            // read the field only then (fixtures/issues/password-read-after-the-press). The emptying
            // and the answer still fit in the call's 30 s (Constitution II), and so does deleting
            // the message a code came in.
            let latest: Duration = foundIn == nil ? .seconds(18) : .seconds(8)
            let limit = min(patience, max(.zero, latest - (CallSteps.current?.elapsed ?? .zero)))
            let began = ContinuousClock.now
            let still =
                switch target {
                case .own(let l): await l.letRead(press, atMost: limit)
                case .safari(_, let s): await s.letRead(press, atMost: limit)
                }
            if still {
                after =
                    " \(press) was still turned off \((ContinuousClock.now - began).components.seconds) s later, as while a page works, and what Latchkey typed was emptied then: a page that reads it only after that finds nothing."
            }
            if let cleared = await clear() {
                page = cleared
            } else {
                after += " Latchkey couldn't empty the field afterwards: read the page with browser_look."
            }
        }

        // The message the code came in is never taken again, and is deleted or archived now
        // (or at the next unlock), while Messages or Mail is Read & write.
        var cleaned = ""
        if let foundIn {
            await finder.markUsed(foundIn)
            let email = MailCodes.Place(key: foundIn) != nil
            let it = email ? "the email it came in" : "the text it came in"
            if await MainActor.run(body: { cleanup.mayDo(foundIn) }) {
                // Within 12 s, so the answer beats the tool's 30 s (Constitution II); a slower
                // cleanup goes on by itself and is in the activity log.
                let job = Task { await cleanup.request(foundIn) }
                switch await Deadline.first(within: .seconds(12), { await job.value }) {
                case nil: cleaned = " Latchkey is still \(email ? "archiving" : "deleting") \(it)."
                case .done: cleaned = " Latchkey \(email ? "archived" : "deleted") \(it)."
                case .atUnlock:
                    cleaned = " Latchkey will \(email ? "archive" : "delete") \(it) when the Mac is next unlocked."
                case .failed(let why): cleaned = " Latchkey couldn't \(email ? "archive" : "delete") \(it): \(why)"
                }
            } else {
                cleaned = " \(email ? "Mail" : "Messages") isn't Read & write in Latchkey's settings, so \(it) stays."
            }
        }

        // What was typed.
        var said: String
        var activity: String
        let boxes = (typed.boxes ?? 0) > 1 ? " (\(typed.boxes!) boxes)" : ""
        switch kind {
        case "user", "password":
            let what = kind == "user" ? "user name" : "password"
            said = "Typed the saved \(what) for \(login.site)\(who)\(which) into \(field)\(pressed)."
            activity = "Typed the saved \(what) for \(login.site)\(who)\(pressed)"
        default:
            let from =
                fromPasswords
                ? "the code from Passwords"
                : !codeFrom.isEmpty
                    ? "the code from the owner's \(codeFrom == "email" ? "email" : "texts")"
                    : checkCode ? "the code you passed (a message for \(login.site) holds it)" : "the code you passed"
            said = "Typed \(from)\(which) into \(field)\(boxes)\(pressed)." + cleaned
            if !fromPasswords, foundIn == nil {
                said += " If it came by text or email, delete that text (messages_delete) or archive that email now."
            }
            activity = "Typed \(from) for \(login.site)\(who)\(pressed)"
        }
        // FR-1327: every fill in the activity log, never the secret; the user name stays out of
        // macOS's own log.
        let browser = if case .own = target { "Latchkey's own browser" } else { "a Safari tab of your AI's" }
        events.record(.browser, "Sign-in on \(host) in \(browser): \(activity)", systemLog: false)
        var r = await answer(said + after, page)
        r.activity = activity
        return r
    }

    /// Leaves out a sign-in that is the same as an earlier one but for its title.
    private static func distinct(_ logins: [SavedSignIn]) -> [SavedSignIn] {
        var out: [SavedSignIn] = []
        for l in logins
        where !out.contains(where: { isTwin($0, l) && $0.password == l.password && $0.otp == l.otp }) { out.append(l) }
        return out
    }

    private static func isTwin(_ a: SavedSignIn, _ b: SavedSignIn) -> Bool {
        a.site == b.site && a.user.lowercased() == b.user.lowercased()
    }

    /// The sign-ins with the site and user name of one, itself included. Their order numbers them for Claude.
    private static func twins(of l: SavedSignIn, in logins: [SavedSignIn]) -> [SavedSignIn] {
        logins.filter { isTwin($0, l) }
    }

    private static func users(_ logins: [SavedSignIn]) -> String {
        logins.map { $0.user.isEmpty ? "(no user name)" : $0.user }.joined(separator: ", ")
    }
}
