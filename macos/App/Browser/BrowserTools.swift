import Foundation

/// The Browser tools Claude sees: read and act (consolidated 2026-10-23).
extension BrowserCapability {
    /// Runs one call with what it asked for (FR-445, FR-447): the page it names, and whether it
    /// names one of the owner's tabs, which it picks first.
    static func asked(
        _ args: JSONValue, _ ops: Operations, browser: SafariBrowser, own: OwnPages, opening: Bool = false,
        _ body: @escaping @Sendable () async -> ToolResult
    ) async -> ToolResult {
        let page: String?
        switch args["page"] {
        case nil, .null?: page = nil
        case .string(let s)?: page = s.trimmingCharacters(in: .whitespaces).isEmpty ? nil : s
        default: return .text("page is the name of one of your pages, like \"p4k2\".", isError: true)
        }
        let tab = args["tab"].flatMap { $0.isPresent ? $0 : nil }
        // FR-458: copies taken while the Mac was locked go once it is unlocked.
        await own.forgetCopiesIfUnlocked()
        // FR-455: a page of Claude's that is a Safari tab of Claude's is worked in through its own
        // driver (not when the call names one of the owner's tabs).
        // A url without page opens a new page: never the only page open, which may be another
        // chat's (one chat's url loaded into another chat's page).
        let safari = tab == nil && !(opening && page == nil) ? await own.safariCalled(page) : nil
        return await Asked.$page.withValue(page) {
            await Asked.$tab.withValue(tab != nil) {
                await Asked.$safari.withValue(safari?.browser) {
                    await Asked.$safariName.withValue(safari?.name) {
                        guard let tab else {
                            var r = await body()
                            // A Safari tab of Claude's that its driver lost in this call (a script
                            // sent it to another site, its tab was closed): the page is forgotten,
                            // or the tab list named it Claude's for ever with its old address
                            // (2026-11-27). Its tab may still be
                            // open, now among the owner's tabs:
                            // Claude is told, as
                            // browser_close tells it (security review 2026-11-27).
                            if let safari, await safari.browser.working() == nil,
                                await own.forgetLost(safari.name, driver: safari.browser)
                            {
                                r.appendText(
                                    "Latchkey lost this Safari tab of yours, so it forgot page \"\(safari.name)\". The tab may still be open in Safari: list the tabs with browser_look and tabs, where it is now among the owner's tabs, and close it by its reference if it is."
                                )
                            }
                            return r
                        }
                        // The pick and the action are one turn: another chat's pick can't come
                        // in between (a click meant for one tab landed in another chat's tab,
                        // 2026-11-19). Waited for at most 5 s, so the action still ends well
                        // within the tool's 30 s (review: never after Claude was told it failed).
                        guard await browser.turns.enter(within: .seconds(5)) else {
                            return .text(
                                "Another chat is working in the owner's Safari tabs right now, so nothing was done. Call again in a moment.",
                                isError: true)
                        }
                        let picked = await ops.call("browser_tabs", .object(["select": tab]))
                        let r = picked.isError ? picked : await body()
                        await browser.turns.leave()
                        return r
                    }
                }
            }
        }
    }

    static let lookText = """
        Opens and reads web pages on the Mac. Your own pages open in Latchkey's own \
        browser, in the background, where nobody sees them: while the Mac is unlocked without \
        the owner's Safari sign-ins (type a saved sign-in with logins_fill, or move the page \
        into Safari with sign_in_again), while it is locked with a copy of Safari's sign-ins (a \
        site may then sign the owner out in Safari). Only when the owner asks to see what you \
        do, pass show_in_safari with url: the page opens in a background Safari tab of \
        yours in the owner's front window, signed in as the owner (the owner's front tab \
        stays in front; the owner clicks the tab to watch). Each answer says which. With url: opens that page in a new page of \
        your own and answers with its name, like p4k2; with url and page, opens it in that \
        page. Pass page on every later call (other chats may have pages open \
        too; with several open, a call without page is refused with the list). tabs: lists every \
        tab of every Safari window of the owner's, each with a reference like 4213.2 (window, \
        then tab), and your own pages. With tab: reads that tab of the owner's, in the \
        background (name it on each call that should use it). With back: goes back. With \
        nothing else: reads the page. Answers with the page's text and the links, buttons, and \
        fields on it, and what a person would see as something to click (kind clickable, with \
        its state where it shows, like selected), each with a reference like e12 for \
        browser_act. In your own pages, controls in another site's frame (an embedded \
        sign-in form or button) end with "(in a frame of <site>)" and have \
        references like f1e3 (only a reference beginning with f is in such a frame), which \
        browser_act takes like the others, except to download. Long pages come in parts; \
        pass offset to read on. screenshot: shows the page as an image. sign_in_again: when a \
        page of yours in Latchkey's own browser is signed out but needs the owner's sign-in: \
        while the Mac is unlocked, moves it into a Safari tab of yours at the same address; \
        while locked, takes Safari's cookies again and loads the page again. A page's confirm or prompt that you didn't answer in \
        advance waits for you: the answer says what it asks, and browser_act action dialog \
        answers it. A page that is a file (a PDF) isn't shown: save it with browser_act \
        download.
        """

    static func readTools(browser: SafariBrowser, own: OwnPages) -> [ToolEntry] {
        let ops = Operations(readOperations(browser: browser, own: own))
        return [
            ToolEntry(
                tool: .make(
                    "browser_look", title: "Read the Web",
                    description: lookText,
                    input: [
                        "url": .stringParam("A page to open"),
                        "page": .stringParam("Your page to use, by the name an earlier answer gave, like p4k2"),
                        "back": .boolParam("Go back to the previous page"),
                        "tab": .stringParam(
                            "Use this tab of the owner's: its reference from the tab list, like 4213.2"),
                        "tabs": .boolParam("List every tab of every Safari window, and your own pages"),
                        "screenshot": .boolParam("Show the page as an image"),
                        "show_in_safari": .boolParam(
                            "With url, only when the owner asked to see what you do: open the page in a Safari tab of yours the owner can watch (Mac unlocked)"
                        ),
                        "sign_in_again": .boolParam(
                            "Your page is signed out but needs the owner's sign-in: move it into Safari (unlocked) or take Safari's cookies again (locked)"
                        ),
                        "offset": .integerParam("Read the page from this character"),
                    ], readOnly: true, openWorld: true, deadlineMS: 30_000),
                handler: { args in
                    // FR-491: answered within the call's limit; a page it opens is named then.
                    let named = BrowserCapability.OpenedName()
                    let r = await bounded(CallKind(tool: "browser_look", opened: named)) {
                        await look(args, ops, browser: browser, own: own, named: named)
                    }
                    return own.secrets.blanked(r)
                })
        ]
    }

    /// browser_look's work (FR-444 to FR-455).
    static func look(
        _ args: JSONValue, _ ops: Operations, browser: SafariBrowser, own: OwnPages, named: OpenedName
    ) async -> ToolResult {
        // With a url, Claude's own page opens: a tab named with it isn't used.
        if args.hasAny("url") {
            let rest: JSONValue
            if case .object(var o) = args {
                o["tab"] = nil
                rest = .object(o)
            } else {
                rest = args
            }
            return await asked(rest, ops, browser: browser, own: own, opening: true) {
                let opened = await BrowserCapability.Asked.$opened.withValue(named) {
                    await ops.call("browser_open", rest)
                }
                // screenshot with url: the new page's picture too (2026-11-22: only
                // its text came back).
                guard args["screenshot"] == .bool(true), !opened.isError, let name = named.name
                else { return opened }
                var forShot = rest
                if case .object(var o) = forShot {
                    o["page"] = .string(name)
                    o["url"] = nil
                    forShot = .object(o)
                }
                let shot = forShot
                let picture = await asked(shot, ops, browser: browser, own: own) {
                    await BrowserCapability.Asked.$opened.withValue(named) {
                        await ops.call("browser_screenshot", shot)
                    }
                }
                return picture.isError ? opened : picture
            }
        }
        if args["tabs"] == .bool(true), args["tab"]?.isPresent != true {
            return await ops.call("browser_tabs", .object([:]))
        }
        return await asked(args, ops, browser: browser, own: own) {
            if args["back"] == .bool(true) { return await ops.call("browser_back", args) }
            if args["screenshot"] == .bool(true) { return await ops.call("browser_screenshot", args) }
            if args["sign_in_again"] == .bool(true) {
                return await ops.call("browser_sign_in_again", args)
            }
            return await ops.call("browser_read", args)
        }
    }

    static let actions = [
        "click", "type", "select", "key", "hover", "scroll", "upload", "download", "script", "dialog", "close",
    ]

    static let actText = """
        Acts on a page, in the background, then answers with the page: your own page (name \
        it with page, like p4k2, as browser_look gave it), or a tab of the owner's Safari (name \
        it with tab on each call, like 4213.2). action: click (ref: a link or button; \
        hold: seconds to keep the mouse button pressed, for a "press and hold" button, in \
        your own pages only), type \
        (ref: a field, text; or a list and the option's text; submit sends the form), select \
        (ref: a list, options: the texts to choose, several in a list that takes several), key \
        (keys: like "Enter", "Tab Tab", "Escape", "ArrowDown", "cmd+a", pressed in ref or the \
        focused field), hover (ref), scroll (direction: down, up, left, right, top, bottom; \
        amount in pixels; ref to scroll inside an element), upload (ref: a file field or drop \
        place, paths: files on the Mac), download (ref: a link, or url, or neither for the page \
        itself, e.g. a PDF: saved to the Mac's Downloads folder, and the answer names the path \
        for files_read; with screenshot, a picture of the page as it looks now is saved there \
        instead, to keep or attach), script (code: JavaScript run in the page, or code_path: a file of it on the Mac; its result is returned, or the error the page gave; await works, and it runs also where the page forbids eval. Work on many addresses is one script with a loop that \
        awaits each, since what a script starts and doesn't await isn't followed to its end. With save_as, in your own \
        pages, save(value) in the script adds a line of JSON to a file right away, which stays whatever happens to the \
        page, progress("40 of 212 read") says how far it is, and the script goes on in the page after the answer), \
        dialog (answers the dialog your page waits on: confirm true for OK or false for \
        Cancel, prompt_text for a prompt), close (closes the page or the owner's tab). In your own \
        pages, click, type, key and hover are a real mouse's and keyboard's, inside Latchkey's \
        own hidden window (never the owner's screen or pointer): a click scrolls the element \
        into view and presses at its middle, landing on whatever is drawn there (the answer \
        says when that isn't the element); type clicks the field, selects what it holds, and \
        types key by key (submit presses Enter); a list is chosen with select, a colour or date \
        field filled with type. In the owner's Safari tabs they are a script's events: when \
        such an answer says the page didn't change, try key Enter or Space in the element, or \
        open the page as your own; computer control is the last way, and only while the \
        Mac is unlocked. The page's own dialogs: an alert is dismissed and told; \
        confirm and prompt_text answer a dialog the action brings up in advance (in your \
        page also one that comes up to 5 seconds later); otherwise, in your page a confirm \
        or prompt waits for your answer (action dialog; Cancel after 5 minutes), and in the \
        owner's tabs it gets Cancel.
        """

    static func writeTools(browser: SafariBrowser, own: OwnPages) -> [ToolEntry] {
        // browser_act's tab picks the tab first, through the tab list's own operation.
        let ops = Operations(
            writeOperations(browser: browser, own: own)
                + readOperations(browser: browser, own: own).filter { $0.tool.name == "browser_tabs" })
        return [
            ToolEntry(
                tool: .make(
                    "browser_act", title: "Act on the Page",
                    description: actText,
                    input: [
                        "action": .enumParam(actions, "What to do"),
                        "page": .stringParam("Your page, by the name browser_look gave, like p4k2"),
                        "tab": .stringParam(
                            "A tab of the owner's instead: its reference from the tab list, like 4213.2"),
                        "ref": .stringParam(
                            "The element's reference from browser_look, like e12 (or f1e3 in another site's frame)"),
                        "hold": .integerParam(
                            "For click: seconds to keep the button pressed, 1 to 15 (default: a plain click)"),
                        "text": .stringParam("For type: the text, or the option to choose"),
                        "submit": .boolParam("For type: send the form afterwards"),
                        "code": .stringParam("For script: the JavaScript"),
                        "code_path": .stringParam("For script, instead of code: a JavaScript file on the Mac"),
                        "save_as": .stringParam(
                            "For script: the name of a new file in the Mac's Downloads folder, like births.jsonl, for save(value) in the script"
                        ),
                        "confirm": .boolParam(
                            "OK (true) or Cancel (false) to a confirm dialog: for dialog, or in advance for this action"
                        ),
                        "prompt_text": .stringParam(
                            "The text for a prompt dialog: for dialog, or in advance for this action"),
                        "options": listParam("For select: the options' texts or values"),
                        "keys": listParam("For key: keys like Enter, Tab, Escape, ArrowDown, cmd+a"),
                        "direction": .enumParam(directions, "For scroll: which way (default down)"),
                        "amount": .integerParam("For scroll: pixels (default most of what shows)"),
                        "paths": listParam("For upload: the files' paths on the Mac"),
                        "url": .stringParam("For download: an address to save instead of a link"),
                        "screenshot": .boolParam("For download: save a picture of the page as it looks now"),
                    ], required: ["action"], readOnly: false, destructive: true, openWorld: true, deadlineMS: 30_000),
                handler: { args in
                    let action = args["action"]?.stringValue
                    guard actions.contains(action ?? "") else { return .unknown("action", action, allowed: actions) }
                    guard args["screenshot"] != .bool(true) || action == "download" else {
                        return .text(
                            "screenshot is for download, where it saves a picture of the page. To see one, use browser_look with screenshot.",
                            isError: true)
                    }
                    // FR-491: answered within the call's limit, saying whether the action may have run.
                    let answer = await bounded(CallKind(tool: "browser_act", action: action)) {
                        await asked(args, ops, browser: browser, own: own) {
                            switch action {
                            case "click": return await ops.call("browser_click", args)
                            case "type": return await ops.call("browser_type", args)
                            case "script": return await ops.call("browser_script", args)
                            case "select": return await ops.call("browser_select", args)
                            case "key": return await ops.call("browser_key", args)
                            case "hover": return await ops.call("browser_hover", args)
                            case "scroll": return await ops.call("browser_scroll", args)
                            case "upload": return await ops.call("browser_upload", args)
                            case "download": return await ops.call("browser_download", args)
                            case "dialog": return await ops.call("browser_dialog", args)
                            case "close": return await ops.call("browser_close", args)
                            default: return .unknown("action", action, allowed: actions)
                            }
                        }
                    }
                    return own.secrets.blanked(answer)
                })
        ]
    }
}
