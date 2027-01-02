import AppKit
import WebKit

/// One page of Claude's in Latchkey's own browser (spec 005 FR-420, FR-444, decided 2026-11-02 and
/// 2026-11-15): an off-screen WebKit view, first made for while the Mac is locked (Safari stops
/// answering scripts then, seen live 2026-11-01), and since 2026-11-15 used for every page Claude
/// opens, locked or not, so a page's dialog can wait for Claude's answer instead of freezing a
/// background Safari tab (FR-448). It holds Safari's cookies, read from Safari's file into a
/// store that lives only in memory, and taken again with every page Claude opens (FR-441), so
/// the Owner's signed-in sites work; it is discarded, cookies and all, when Claude closes it or
/// leaves it unused (`OwnPages`). It runs the same page scripts as Safari (`PageScripts`), so
/// Claude's answers look the same; it has one page and no tabs.
@MainActor
final class LockedBrowser: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private var web: WKWebView? {
        didSet { leftovers.web = web }
    }
    /// The window the view is in, never on screen (`holder`). It holds the view, so it goes when
    /// this browser goes, discarded or not: else the view lives on and WebKit calls back into a
    /// browser that is gone (a crash in the tests, 2026-11-22).
    private var holderWindow: NSWindow? {
        didSet { leftovers.window = holderWindow }
    }
    /// Tidies the view and its window away on the main thread when this browser goes, from
    /// whichever thread lets go of it last. An `isolated deinit` did this until 2026-11-23, and
    /// crashed on macOS 26 when a browser was let go off the main thread (a failed page load in
    /// browser_open).
    private let leftovers = Leftovers()
    /// The page's running record for problem reports, memory only; `OwnPages` keeps it for a while
    /// after the close (spec 014 FR-1446).
    let record = PageRecord()

    private final class Leftovers: @unchecked Sendable {
        var web: WKWebView?
        var window: NSWindow?

        deinit {
            nonisolated(unsafe) let web = web
            nonisolated(unsafe) let window = window
            guard web != nil || window != nil else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    web?.navigationDelegate = nil
                    web?.uiDelegate = nil
                    window?.orderOut(nil)
                    window?.contentView = nil
                }
            }
        }
    }
    /// The page's name, as Claude passes it (FR-445); set by `OwnPages`.
    var name = ""
    /// What the page's own dialogs said since the last answer, told to Claude with the next
    /// page: alerts (dismissed), dialogs answered by what Claude gave in advance, and held ones
    /// that got Cancel (FR-449). Latchkey never says OK on its own (2026-11-02).
    private(set) var dialogs: [String] = []
    /// What Claude answered in advance with its action (FR-432, FR-450): good during the action
    /// and until `presetUntil`.
    private var dialogAnswer = DialogAnswer()
    private var presetUntil: ContinuousClock.Instant?
    /// A confirm or prompt waiting for Claude's answer (FR-448).
    struct Held {
        let id = UUID()
        let kind: String
        let message: String
        let defaultText: String
        let reply: @MainActor (Bool, String?) -> Void
    }
    private(set) var held: Held? {
        didSet {
            for b in [self] + family.browsers {
                if let w = b.web { RealInput.asks(w, b.holding != nil) }
            }
        }
    }
    /// Set when the page is a file this browser doesn't show (a PDF, an archive): its address and
    /// type. An off-screen view can't show a PDF, and its load never finished (live check
    /// 2026-11-15: a PDF's address timed out), so the load is stopped at once and the file is
    /// saved with browser_act download instead (FR-452).
    private(set) var file: (address: String, type: String)?
    /// Scripts of Latchkey's waiting on the page: answered with the held dialog when one comes,
    /// since the page can't finish them until it is answered.
    private var waiters: [UUID: (Result<String, Error>) -> Void] = [:]
    /// How long a held dialog waits for Claude (FR-449), and how long an answer Claude gave in
    /// advance lasts after its action (FR-450); tests shorten them.
    private let holdLimit: Duration
    private let presetWindow: Duration
    private var droppedDialogs = 0
    /// True while Claude's own click, typing, or script runs: only then may the page open a new
    /// window (security review 2026-11-02: a page's own pop-up can't take Claude's page away).
    /// Not past a call's limit: a script whose Promise the page never settles would otherwise leave
    /// the page acting on Claude's behalf after Claude's call was answered.
    private var acting: Bool { inAction && ContinuousClock.now - actionBegan < BrowserCapability.CallLimit.limit }
    private var inAction = false
    private var finished: CheckedContinuation<Bool, Never>?
    /// Where a load failed, for the answer.
    private var failure: String?

    /// Spec 005 FR-475: where the files the page offers to save go (the Owner's Downloads; tests
    /// give their own folder).
    private let downloadsFolder: URL
    /// FR-476: how long after Claude's action a save the page starts still counts as Claude's (a
    /// click's save can start just after the click returned, as a dialog can, FR-450).
    private let downloadWindow: Duration
    private var actedUntil: ContinuousClock.Instant?
    /// When Claude's last action began: an answer waits only for saves started since (FR-477).
    private var actionBegan = ContinuousClock.now
    /// One save running: WebKit writes it to a staging file of Latchkey's own (a hidden name
    /// nobody else uses), moved to a free name in Downloads once complete, so a failed or stopped
    /// save never removes a file someone else put there (security review 2026-11-24).
    struct Saving {
        let download: WKDownload
        var staging: URL?
        var name = ""
        let started: ContinuousClock.Instant
    }
    private var saving: [ObjectIdentifier: Saving] = [:]
    /// Saves started in this action's window, and those refused past the most (FR-476).
    private var savesInWindow = 0
    private var savesRefused = 0
    static let savesPerAction = 5
    /// Set when the response check turned the current load into a save: WebKit then ends that
    /// load with "frame load interrupted" (102), which is not a page that is a file (FR-452).
    private var loadBecameSave = false
    /// What Claude is told of saves with the next answer (FR-477), at most 5 (as dialogs: a page
    /// could flood Claude).
    private var savedNotes: [String] = []

    static let loadLimit: Duration = .seconds(20)

    /// The view's size, and whether the page's own scripts run: not in a copy drawn for a
    /// picture (FR-439), whose page is the markup of a page that already ran them.
    private let size: CGSize
    private let pageScripts: Bool
    /// Safari's cookies as they are now (tests give their own).
    private let cookies: @Sendable () -> [SafariCookies.Cookie]
    /// The cookie store, shared by all of Claude's pages (`OwnPages`), in memory only (FR-421);
    /// nil: one of this page's own.
    private let store: WKWebsiteDataStore?
    /// Logs each copy of Safari's cookies (FR-453); Claude's pages share one (`OwnPages`).
    private let watch: CookieWatch?
    private let fileAge: @Sendable () -> TimeInterval?
    /// Whether Safari's cookies may be copied now: while the Mac is locked only, for Claude's
    /// pages (FR-456: a copy that renews a rotating sign-in signs Safari out). Tests: always.
    private let mayCopy: @MainActor () -> Bool
    /// Latchkey's own sign-ins (spec 013 FR-1350): no copy of Safari's cookies for a site
    /// Latchkey signs in to itself, nor of a cookie that would reach one. Nil: none (tests).
    private let sessions: OwnSessions?
    /// Waited for before the first page: Latchkey's kept sign-ins going into the store (FR-1353).
    private let ready: @MainActor () async -> Void
    /// The sites whose Safari cookies this page has taken (by host), so a page going back and forth
    /// doesn't take them again.
    private var taken: Set<String> = []
    /// This page with the windows it opened, or the one it is a window of (FR-446b).
    private(set) var family = WindowFamily()

    /// logins_fill is about to type a secret: for `time`, any navigation to plain HTTP (the form
    /// sent, a redirect after it, a script's own navigation), of any frame and of any window that
    /// can reach the page, is stopped (FR-421b, ADR 0228). Decided from WebKit's own request.
    func refusePlainHTTP(for time: Duration) {
        let until = ContinuousClock.now + time
        if let was = family.plainHTTPRefusedUntil, was > until { return }
        family.plainHTTPRefusedUntil = until
    }
    /// Other sites' frames (FR-496): each frame's number in this page's references, by WebKit's
    /// lasting number for the frame, and the number its next new page's references start at,
    /// so a reference never names an element of a later page in the frame.
    private var frameNumbers: [UInt64: Int] = [:]
    private var frameStarts: [Int: Int] = [:]
    /// What the last reading found in other sites' frames, for a problem report (FR-1447).
    private var framesSeen: [JSONValue] = []

    init(
        size: CGSize = CGSize(width: 1280, height: 900), pageScripts: Bool = true,
        cookies: @escaping @Sendable () -> [SafariCookies.Cookie] = SafariCookies.current,
        store: WKWebsiteDataStore? = nil, watch: CookieWatch? = nil,
        fileAge: @escaping @Sendable () -> TimeInterval? = { nil },
        mayCopy: @escaping @MainActor () -> Bool = { true }, sessions: OwnSessions? = nil,
        ready: @escaping @MainActor () async -> Void = {}, holdLimit: Duration = .seconds(300),
        presetWindow: Duration = .seconds(5), downloads: URL = BrowserDownloads.downloads,
        downloadWindow: Duration = .seconds(5)
    ) {
        self.downloadsFolder = downloads
        self.downloadWindow = downloadWindow
        self.mayCopy = mayCopy
        self.sessions = sessions
        self.ready = ready
        self.watch = watch
        self.fileAge = fileAge
        self.size = size
        self.pageScripts = pageScripts
        self.cookies = cookies
        self.store = store
        self.holdLimit = holdLimit
        self.presetWindow = presetWindow
        super.init()
        family.add(self)
    }

    /// Takes Safari's cookies for a site again, as they are now (FR-441): Safari's cookies whose
    /// domain covers `host` (the page's own when nil). With `overwrite`, each one this browser
    /// lacks or holds with another value is set, so Safari's copy wins, also for a cookie the site
    /// took away here; without, only those it lacks. What only this browser holds stays. Answers
    /// how many it set. Only one site's (2026-11-15): copying all of Safari's cookies was
    /// slow, so every new page timed out.
    @discardableResult
    func takeSafarisCookies(for host: String? = nil, overwrite: Bool = true) async -> Int {
        guard let web, let site = (host ?? web.url?.host())?.lowercased(), !site.isEmpty else { return 0 }
        guard mayCopy(), sessions?.isOwn(site) != true else { return 0 }  // FR-1350
        taken.insert(site)
        let wanted = cookies().filter { Self.covers($0.domain, site) && sessions?.reaches($0.domain) != true }
        let set = await Self.copy(
            wanted, into: web.configuration.websiteDataStore.httpCookieStore, overwrite: overwrite,
            still: mayCopy)
        watch?.copied(site: site, set: set, fileAge: fileAge())
        return set.count
    }

    /// Whether a cookie for `domain` goes to `host`, as browsers decide: the same host, or a host
    /// under it ("example.com" and ".example.com" cover "www.example.com").
    static func covers(_ domain: String, _ host: String) -> Bool {
        var d = domain.lowercased()
        if d.hasPrefix(".") { d.removeFirst() }
        return !d.isEmpty && (host == d || host.hasSuffix("." + d))
    }

    /// The cookie stores something was written to (`copy`).
    private static var written: Set<ObjectIdentifier> = []

    /// Per store, the domains a copy of Safari's cookies went to (each cookie's domain, bare): no
    /// cookie of those sites is kept as Latchkey's own sign-in from that store, also once a site
    /// becomes one Latchkey signs in to itself, and also under a name the site gave a copied
    /// session later, until the store's cookies are wiped (spec 013 FR-1353; security reviews
    /// 2026-11-21).
    private static var copiedDomains: [ObjectIdentifier: Set<String>] = [:]

    static func copied(in store: WKHTTPCookieStore) -> Set<String> { copiedDomains[ObjectIdentifier(store)] ?? [] }

    /// The store's copies of `these` domains are gone (wiped at unlock); nil: the store is gone.
    static func forgetCopied(in store: WKHTTPCookieStore, these: Set<String>? = nil) {
        let id = ObjectIdentifier(store)
        guard let these else {
            copiedDomains[id] = nil
            return
        }
        copiedDomains[id]?.subtract(these)
    }

    /// What the store holds is asked for first; with no answer in 2 s (WebKit doesn't answer for
    /// a store not yet in use, seen live 2026-11-14), every one is set, which changes nothing a
    /// page can see. The cookies are set all at once, not one after another.
    /// `still`: asked again after the wait, whether a copy is allowed (the Mac may be unlocked now).
    private static func copy(
        _ cookies: [SafariCookies.Cookie], into store: WKHTTPCookieStore, overwrite: Bool, still: () -> Bool
    ) async -> [HTTPCookie] {
        guard !cookies.isEmpty else { return [] }
        func key(_ c: HTTPCookie) -> String { "\(c.domain)\t\(c.path)\t\(c.name)" }
        var held: [String: String] = [:]
        let offered = cookies.compactMap(SafariCookies.httpCookie)
        // Marked before the first wait: whoever fills the store with Latchkey's own sign-ins
        // meanwhile leaves these domains out.
        let domains = offered.map { OwnSessions.bare($0.domain) }
        copiedDomains[ObjectIdentifier(store), default: []].formUnion(domains)
        // A store nothing was written to holds nothing: not asked (WebKit wouldn't answer).
        if written.contains(ObjectIdentifier(store)), let now = await holding(store) {
            for c in now { held[key(c)] = c.value }
        }
        guard still() else { return [] }
        // Marked again, with no wait before the cookies are set: an unlock's wipe during the wait
        // forgot the marks.
        copiedDomains[ObjectIdentifier(store), default: []].formUnion(domains)
        written.insert(ObjectIdentifier(store))
        let todo = offered.filter {
            let here = held[key($0)]
            return overwrite ? here != $0.value : here == nil
        }
        guard !todo.isEmpty else { return [] }
        final class Left { var count: Int; init(_ n: Int) { count = n } }
        let left = Left(todo.count)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            for cookie in todo {
                store.setCookie(cookie) {
                    left.count -= 1
                    if left.count == 0 { done.resume() }
                }
            }
        }
        return todo
    }

    /// What the store holds, or nil when WebKit doesn't say within 2 s.
    static func holding(_ store: WKHTTPCookieStore) async -> [HTTPCookie]? {
        final class Once { var done = false }
        let once = Once()
        return await withCheckedContinuation { (c: CheckedContinuation<[HTTPCookie]?, Never>) in
            store.getAllCookies { cookies in
                MainActor.assumeIsolated {
                    guard !once.done else { return }
                    once.done = true
                    c.resume(returning: cookies)
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard !once.done else { return }
                once.done = true
                c.resume(returning: nil)
            }
        }
    }

    /// Whether this page has Safari's sign-ins now (they are copied only while that is allowed).
    var signedInFromSafari: Bool { mayCopy() }

    /// The site of the page Latchkey signs in to itself, if it is one (FR-1355).
    var ownSite: String? { web?.url?.host().flatMap { sessions?.ownSite($0) } }

    /// Sets Latchkey's kept sign-ins into a store (`OwnPages`, FR-1353), noting it was written to.
    static func set(_ cookies: [HTTPCookie], into store: WKHTTPCookieStore) async {
        guard !cookies.isEmpty else { return }
        written.insert(ObjectIdentifier(store))
        for c in cookies { await store.setCookie(c) }
    }

    /// The sites taken are forgotten, so their cookies are taken again when next allowed
    /// (FR-458: the copies were dropped).
    func forgetTaken() { taken = [] }

    /// FR-442: Safari's cookies again, then the page Claude is on loaded again.
    func signInAgain() async throws -> PageScripts.Page {
        if let stopping { await stopping.value }
        try Task.checkCancellation()
        guard web != nil else { throw SafariBrowser.Failure.noWindow }
        await takeSafarisCookies()
        let load = try await navigate { $0.reload() }
        return try await page(offset: 0, load: load)
    }

    /// The view, made on first use; Safari's cookies come per site, as pages go there.
    func view() async -> WKWebView {
        if let web { return web }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store ?? .nonPersistent()  // memory only: nothing written to disk
        return makeView(config)
    }

    private func makeView(_ config: WKWebViewConfiguration) -> WKWebView {
        config.defaultWebpagePreferences.allowsContentJavaScript = pageScripts
        Self.keepTimersRunning(config.preferences)
        if pageScripts { record.install(in: config) }  // the hidden world's recorder (spec 014 FR-1446)
        // FR-485: counts the trusted events the page took, in Latchkey's input world.
        config.userContentController.addUserScript(RealInput.userScript)
        // The Owner's clipboard stays out of the page's reach (`RealInput.noClipboard`).
        config.userContentController.addUserScript(RealInput.clipboardScript)
        config.userContentController.addUserScript(
            WKUserScript(
                source: "try { Object.defineProperty(window, '__latchkeyPrivate', { value: true }); } catch (e) {}",
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: RealInput.world))
        let signal = InputSignal()
        config.userContentController.add(
            InputSignal.Handler(signal), contentWorld: RealInput.world, name: RealInput.handlerName)
        // FR-497: where WebKit's own pointer reached each frame, checked before a click there.
        config.userContentController.addUserScript(OtherFrames.moveScript)
        let w = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        w.navigationDelegate = self
        w.uiDelegate = self
        // Sites see Safari, as they do in the Owner's Safari: some refuse an app's own web view
        // (Google's sign-in, for one).
        w.customUserAgent = Self.safariUserAgent
        holderWindow = Self.holder(for: w)
        RealInput.register(signal, for: w)
        if pageScripts { record.requests.watch(w) }  // FR-1446a
        web = w
        return w
    }

    /// FR-467a: with the Mac locked or its display asleep, WebKit counts every page "visually idle",
    /// though the page still says it is visible, runs its timers once a second and lets macOS
    /// slow its process. A site that saves its sign-in in steps on a timer then never finished.
    /// WebKit's own two settings turn that off; neither has a public name.
    private static func keepTimersRunning(_ preferences: WKPreferences) {
        for name in ["_setHiddenPageDOMTimerThrottlingEnabled:", "_setPageVisibilityBasedProcessSuppressionEnabled:"] {
            set(preferences, name, false)
        }
    }

    /// A setting of WebKit's without a public name. Called directly: key-value coding has no such
    /// key and throws (2026-11-22, a hang in the tests). One this macOS lacks is left alone.
    @discardableResult
    private static func set(_ object: NSObject, _ name: String, _ value: Bool) -> Bool {
        let selector = Selector((name))
        guard let method = class_getInstanceMethod(Swift.type(of: object), selector) else { return false }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(object, selector, value)
        return true
    }

    /// A window for the view that never comes on screen: far off every screen, see-through,
    /// never taking the mouse or the keyboard, in no window list, behind every other window, never
    /// brought forward (Constitution IV). Without a window WebKit counts every page hidden and
    /// holds back its animation frames, so pages that draw themselves on one never appear
    /// (a bank's sign-in steps: blank, its components never started); and an
    /// off-screen window would count as covered, so WebKit's check for that is off for this view
    /// (its own setting, as Safari has for its tabs; no public name). Spec 005 FR-467.
    static func holder(for view: WKWebView) -> NSWindow {
        let window = HolderWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: view.frame.width, height: view.frame.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.sharingType = .none  // never listed by screen sharing or recording
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
        window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        window.contentView = view
        // The view takes the keys of its window (FR-480); the window counts as key only while
        // Claude acts (`HolderWindow.active`, FR-483), and never really becomes key.
        window.makeFirstResponder(view)
        // Only the window ordered in with this off makes the page visible (tried: no window, a
        // window not ordered in, and the check left on all leave it hidden).
        set(view, "_setWindowOcclusionDetectionEnabled:", false)
        window.orderBack(nil)
        return window
    }

    /// The window a page is told it is in, in the screen's coordinates (origin at the bottom
    /// left): a browser window at the top left of the main screen's free area, as big as the page
    /// plus a toolbar (Safari's is 90 points). WebKit asks the app for it, as it asks Safari; an
    /// app that doesn't answer gets a 0×0 window at no place on the screen. That 0×0 window made
    /// a bank end the sign-in after its code (2026-11-22), a Latchkey bug fixed by answering the
    /// window frame (decided: "change the background tab to be more real so this legitimate use case
    /// can work"). Nothing comes on screen: there is no window.
    static func windowFrame(page: CGSize, screen: CGRect?) -> CGRect {
        let free = screen ?? CGRect(x: 0, y: 0, width: 1512, height: 949)
        let height = page.height + 90
        return CGRect(x: free.minX, y: free.maxY - height, width: page.width, height: height)
    }

    /// Where the never-shown window says it is: at the top left of the main screen's free area,
    /// as a browser window usually is.
    static func windowFrame(_ size: CGSize) -> NSRect {
        let free = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1512, height: 949)
        return NSRect(
            x: free.minX, y: max(free.minY, free.maxY - size.height - 28), width: size.width, height: size.height)
    }

    /// Safari's own user agent, built from its installed version.
    nonisolated static let safariUserAgent: String = {
        let info =
            NSDictionary(
                contentsOfFile: "/Applications/Safari.app/Contents/Info.plist") as? [String: Any]
        let safari = (info?["CFBundleShortVersionString"] as? String) ?? "18.0"
        return
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safari) Safari/605.1.15"
    }()

    /// Whether the answer will tell of something the page did: a dialog, a window, a saved file (FR-446c).
    var hasNews: Bool { !dialogs.isEmpty || !savedNotes.isEmpty || savesRefused > 0 || !saving.isEmpty }

    /// Takes the dialogs noted since the last call.
    func takeDialogs() -> [String] {
        defer {
            dialogs = []
            droppedDialogs = 0
        }
        return dialogs + (droppedDialogs > 0 ? ["…and \(droppedDialogs) more."] : [])
    }

    /// At most 5 notes (security review 2026-11-02: a page could flood Claude), worded as in
    /// Safari (`PageScripts.dialogNote`).
    private func note(_ kind: String, _ message: String, _ answer: String?) {
        guard dialogs.count < 5 else {
            droppedDialogs += 1
            return
        }
        dialogs.append(PageScripts.dialogNote(kind: kind, message: message, answer: answer))
    }

    // MARK: the page's dialogs and new windows

    nonisolated func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        MainActor.assumeIsolated {
            note("alert", message, nil)
            completionHandler()
        }
    }

    nonisolated func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        MainActor.assumeIsolated {
            // FR-450: what Claude answered in advance; else the dialog waits for Claude (FR-448).
            if let ok = preset.confirm {
                note("confirm", message, ok ? "ok" : "cancel")
                completionHandler(ok)
                return
            }
            hold("confirm", message, "") { ok, _ in completionHandler(ok) }
        }
    }

    nonisolated func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        MainActor.assumeIsolated {
            let given = preset
            if given.text != nil || given.confirm == false {
                let text = given.confirm == false ? nil : given.text
                note("prompt", prompt, text ?? "")
                completionHandler(text)
                return
            }
            hold("prompt", prompt, defaultText ?? "") { ok, text in completionHandler(ok ? text : nil) }
        }
    }

    /// What Claude answered in advance, while it counts: during its action and for a moment after
    /// (FR-450); none otherwise.
    private var preset: DialogAnswer {
        if acting { return dialogAnswer }
        if let until = presetUntil, ContinuousClock.now < until { return dialogAnswer }
        return DialogAnswer()
    }

    /// Keeps a dialog for Claude (FR-448): the scripts waiting on the page are told at once, and
    /// the dialog gets Cancel when Claude hasn't answered within the limit (FR-449).
    private func hold(
        _ kind: String, _ message: String, _ defaultText: String, reply: @escaping @MainActor (Bool, String?) -> Void
    ) {
        if let old = held {  // a page shows one at a time; should another come, the old one is let go
            held = nil
            old.reply(false, nil)
        }
        let h = Held(kind: kind, message: message, defaultText: defaultText, reply: reply)
        held = h
        let told = SafariBrowser.Failure.dialogHeld(page: name, kind: kind, message: message)
        // The dialog stops the web process, which a page shares with its windows (FR-446b).
        for b in family.browsers { b.failWaiters(told) }
        failWaiters(told)
        let limit = holdLimit
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            guard let self, self.held?.id == h.id else { return }
            self.cancelHeld(why: "after 5 minutes without your answer")
        }
    }

    private func failWaiters(_ failure: SafariBrowser.Failure) {
        let waiting = waiters
        waiters = [:]
        for w in waiting.values { w(.failure(failure)) }
    }

    /// The dialog that keeps this page's scripts from running: its own, or one of a window that
    /// shares its web process (FR-446b).
    private var holding: SafariBrowser.Failure? {
        for b in [self] + family.browsers {
            if let h = b.held { return .dialogHeld(page: b.name, kind: h.kind, message: h.message) }
        }
        return nil
    }

    /// Gives a held dialog Cancel (a prompt: no text) and notes it for Claude (FR-449).
    private func cancelHeld(why: String) {
        guard let h = held else { return }
        held = nil
        note(h.kind, h.message, h.kind == "confirm" ? "cancel" : "")
        if let last = dialogs.indices.last, dialogs[last].hasSuffix(".") {
            dialogs[last] = String(dialogs[last].dropLast()) + ", \(why)."
        }
        h.reply(false, nil)
        Task { @MainActor [weak self] in await self?.emptyTyped() }
    }

    /// Claude's answer to the held dialog (FR-448): OK or Cancel, and for a prompt its text (or
    /// the page's own suggestion). Then the page as it is once it settled.
    func answerDialog(ok: Bool, text: String?) async throws -> PageScripts.Page {
        let load = loads
        guard let h = held else {
            throw SafariBrowser.Failure.failed(
                "No dialog is waiting in page \"\(name)\". Read the page with browser_look to see it as it is.")
        }
        let before = web?.url?.absoluteString
        // FR-491: answering the dialog lets the page go on: Claude's action from here. Let go of
        // only once the step may start: a refused answer leaves the dialog held, its reply to
        // WebKit still owed (commit review 2026-11-29).
        try await CallSteps.step("answering the dialog", acts: true) {
            held = nil
            h.reply(ok, h.kind == "prompt" ? (text ?? h.defaultText) : nil)
        }
        await settle(from: before, atMost: .seconds(2))
        await emptyTyped()
        return try await page(offset: 0, load: load, acted: true)
    }

    /// FR-1311: a dialog holds the scripts of a page and its windows, so a password or code typed
    /// just before one is emptied once it ends, also when the call was cancelled. Only the fields
    /// Latchkey typed into, and not as an action of Claude's, during which a page may open windows
    /// and save files.
    private func emptyTyped() async {
        for b in family.browsers {
            _ = await Deadline.shielded(within: .seconds(5)) { @MainActor @Sendable [weak b] in
                await b?.emptyTypedHere()
            }
        }
    }

    private func emptyTypedHere() async {
        _ = try? await script(PageScripts.emptyTyped, world: Self.signInWorld)
        guard !signInFrames.isEmpty, let w = web, let frames = await OtherFrames.tree(of: w, within: .seconds(2))
        else { return }
        for f in frames.dropFirst() where signInFrames[f.id] == f.info.securityOrigin.host.lowercased() {
            _ = try? await inFrame(PageScripts.emptyTyped, f.info, within: .seconds(2), world: Self.signInWorld)
        }
    }

    /// WebKit's question for the page's window (`windowFrame`). WebKit's own name for it, which
    /// it asks of any delegate that answers it (WKUIDelegatePrivate); there is no public one.
    @objc(_webView:getWindowFrameWithCompletionHandler:)
    nonisolated func pageWindow(_ webView: WKWebView, completion: @escaping @MainActor @Sendable (CGRect) -> Void) {
        MainActor.assumeIsolated {
            completion(Self.windowFrame(page: webView.frame.size, screen: NSScreen.main?.visibleFrame))
        }
    }

    /// FR-446b: what makes the page for a window this page opens (`OwnPages`); without it (a page
    /// not among Claude's), or when it makes none, no window opens.
    var makeWindowPage: (@MainActor () -> LockedBrowser?)?
    /// Told when a window a page opened closes itself.
    var windowClosed: (@MainActor () -> Void)?
    /// A window that closed itself (an "Allow" button in a sign-in's window): its view isn't made
    /// again, and a call still working in it is told why it is gone.
    private var closedItself = false
    private var goneFailure: SafariBrowser.Failure {
        .failed(
            "The window (your page \"\(name)\") closed itself, as a site does when it is done with one. Don't repeat the action: go on in the page that opened it."
        )
    }

    /// What Claude is told of a new window, in Latchkey's own words (`place` is the site's host).
    private func windowNote(_ said: String) {
        guard dialogs.count < 5 else {
            droppedDialogs += 1
            return
        }
        dialogs.append(said)
    }

    /// FR-446b: a window the page's script opens during Claude's action (window.open, a form for a
    /// new window) is another page of Claude's, which knows its opener as in Safari. A link made
    /// for a new window opens here: Claude asked for that page. On its own a page opens none.
    nonisolated func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        MainActor.assumeIsolated {
            let url = navigationAction.request.url
            let scheme = url?.scheme?.lowercased() ?? ""
            let web = ["http", "https"].contains(scheme)
            let place = "«\(PageScripts.dialogText(url?.host() ?? "an empty page"))»"
            if acting, web, navigationAction.navigationType == .linkActivated {
                windowNote("The link is made for a new window; it opened in this page instead (back returns).")
                webView.load(navigationAction.request)
                return nil
            }
            // window.open() without an address gives an empty page the script fills.
            let empty = scheme.isEmpty || url?.absoluteString == "about:blank"
            guard acting, web || empty, let makeWindowPage else {
                windowNote("The page tried to open a new window at \(place) (ignored).")
                return nil
            }
            guard family.hasRoom, let page = makeWindowPage() else {
                windowNote(
                    "The page tried to open a new window at \(place); it wasn't opened, because this page has \(WindowFamily.windowLimit) already or all of your pages are in use. Close one that isn't needed, then try again."
                )
                return nil
            }
            windowNote(
                "The page opened a new window at \(place): your page \"\(page.name)\". This page stays as it is.")
            return page.window(with: configuration, of: self)
        }
    }

    /// The view of a window another page opened: WebKit gives the configuration that ties it to
    /// its opener; Latchkey's own scripts in it are this page's, not the opener's.
    private func window(with config: WKWebViewConfiguration, of opener: LockedBrowser) -> WKWebView {
        config.userContentController = WKUserContentController()
        // No sound (FR-489): the opener's click doesn't let the window play.
        config.mediaTypesRequiringUserActionForPlayback = .all
        family.remove(self)
        family = opener.family
        family.add(self)
        // A window opened for a file saves it, as the same address in the opener would: one, of the
        // opener's saves for this action (FR-476).
        if opener.savesInWindow < Self.savesPerAction {
            opener.savesInWindow += 1
            actedUntil = ContinuousClock.now + downloadWindow
            savesInWindow = Self.savesPerAction - 1
        }
        return makeView(config)
    }

    /// A window a page opened closes itself (window.close); any other page stays.
    nonisolated func webViewDidClose(_ webView: WKWebView) {
        MainActor.assumeIsolated {
            guard let windowClosed else { return }
            closedItself = true
            windowClosed()
        }
    }

    /// Drops the page and its cookies (Claude closed it, or left it unused). A held dialog gets
    /// Cancel first, so the page's script isn't left waiting.
    func discard() {
        if let h = held {
            held = nil
            h.reply(false, nil)
        }
        failWaiters(closedItself ? goneFailure : .noWindow)
        family.remove(self)
        // A save running when the page closes stops; its staging file goes (FR-475).
        let running = saving.values
        saving = [:]
        for r in running { Self.stop(r) }
        web?.stopLoading()
        web?.navigationDelegate = nil
        web?.uiDelegate = nil
        if let w = web { RealInput.unregister(w) }
        web = nil
        holderWindow?.orderOut(nil)
        holderWindow?.contentView = nil
        holderWindow = nil
        dialogs = []
        frameNumbers = [:]
        frameStarts = [:]
        signInFrames = [:]
        framesSeen = []
        finished?.resume(returning: false)
        finished = nil
        record.clear()  // nothing of the page stays (spec 014 FR-1446)
    }

    // MARK: problem reports (spec 014 FR-1447)

    /// The page as it is, for a problem report: read in the hidden world, so the page can't see it
    /// or answer for it; every field's value blanked; the record; the site's cookie names, never
    /// a value; whether it draws; a screenshot. Each step has its own limit: a page that doesn't
    /// answer leaves its part out, with a note.
    /// `step`: the limit of each read (tests on a busy runner give more).
    func describe(name: String, macLocked: Bool, displayAsleep: Bool, step: Duration = .seconds(3)) async -> JSONValue {
        var o: [String: JSONValue] = ["name": .string(name), "where": .string("own")]
        var notes: [String] = []
        guard let w = web else {
            o["note"] = .string("the page has no view (closed or never loaded)")
            return .object(o)
        }
        o["address"] = .string(PageRecord.shownAddress(w.url?.absoluteString ?? ""))
        o["title"] = .string(w.title ?? "")
        if holding != nil { notes.append("the page holds a dialog for the AI, so its scripts can't run") }
        if holding == nil, pageScripts {
            let snap: String? = await Deadline.first(within: step) { @MainActor @Sendable [weak self] in
                await self?.hidden(PageRecord.snapshot, async: false)
            }
            if let snap, case .object(let page)? = try? JSONDecoder().decode(JSONValue.self, from: Data(snap.utf8)) {
                var drawing: [String: JSONValue] = [:]
                for k in ["visibility", "hidden", "focus", "window", "screen"] { drawing[k] = page[k] }
                drawing["animations"] = PageRecord.animations(page["animations"])
                o["drawing"] = .object(drawing)
                if case .string(let src)? = page["source"] {
                    o["source"] = .string(String(src.prefix(PageRecord.maxSource)))
                    o["source_cut"] = .bool(src.count > PageRecord.maxSource)
                }
                if let t = page["title"] { o["title"] = t }
                if let s = page["storage"] { o["storage"] = s }
            } else {
                notes.append("the page's source couldn't be read within \(step)")
            }
            let counted: [Int]? = await Deadline.first(within: step) { @MainActor @Sendable [weak self] in
                await self?.hidden(PageRecord.frames, async: true).map {
                    $0.split(separator: ",").compactMap { Int($0) }
                }
            }
            if case .object(var d)? = o["drawing"] {
                d["frames_half_second"] = counted?.first.map { .number(Double($0)) } ?? .null
                d["timer_ticks_half_second"] = counted?.dropFirst().first.map { .number(Double($0)) } ?? .null
                o["drawing"] = .object(d)
            }
        }
        var d: [String: JSONValue] = [:]
        if case .object(let drawn)? = o["drawing"] { d = drawn }
        d["mac_locked"] = .bool(macLocked)
        d["display_asleep"] = .bool(displayAsleep)
        d["window_on_screen"] = .bool(false)  // Latchkey's own window never comes on screen (FR-467)
        o["drawing"] = .object(d)
        // The site's cookies, also those of its other hosts (a sign-in host sets its
        // own), each with its domain; never a value.
        if let host = w.url?.host()?.lowercased() {
            let all = await Self.holding(w.configuration.websiteDataStore.httpCookieStore) ?? []
            let site = PublicSuffix.registrable(host)
            let named = Set(
                all.compactMap { c -> [String]? in
                    let bare = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
                    return PublicSuffix.registrable(bare.lowercased()) == site ? [c.name, c.domain] : nil
                }
            ).sorted { ($0[0], $0[1]) < ($1[0], $1[1]) }
            o["cookies"] = .array(named.map { .object(["name": .string($0[0]), "domain": .string($0[1])]) })
        }
        o["record"] = .array(
            record.reported.map { e in
                (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(e))) ?? .null
            })
        o["record_dropped"] = .number(Double(record.dropped))
        // FR-496: other sites' frames as the last reading found them (host, size, controls listed).
        o["other_frames"] = .array(framesSeen)
        o["closed_shadow_roots_seen"] = .bool(OtherFrames.seesClosedShadowRoots)
        if held == nil {
            let shot: PreparedImage? = await Deadline.first(within: step) { @MainActor @Sendable [weak self] in
                try? await self?.screenshot()
            }
            if let shot {
                o["screenshot"] = .object([
                    "mimeType": .string(shot.mimeType), "data": .string(shot.data.base64EncodedString()),
                ])
            } else {
                notes.append("no screenshot within \(step)")
            }
        }
        if !notes.isEmpty { o["notes"] = .array(notes.map { .string($0) }) }
        return .object(o)
    }

    /// Runs a script of the report's in the hidden world (`PageRecord.world`) and gives its value
    /// as text; nil when it failed. Not `evaluate`: nothing here waits on Claude's dialogs.
    private func hidden(_ code: String, async: Bool) async -> String? {
        guard let w = web else { return nil }
        return await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            let text: @MainActor @Sendable (Result<Any, any Error>) -> Void = { result in
                switch result {
                case .success(let v as String): c.resume(returning: v)
                case .success(let v as NSNumber): c.resume(returning: v.stringValue)
                default: c.resume(returning: nil)
                }
            }
            if async {
                w.callAsyncJavaScript(code, arguments: [:], in: nil, in: PageRecord.world) { text($0) }
            } else {
                w.evaluateJavaScript(code, in: nil, in: PageRecord.world) { text($0) }
            }
        }
    }

    // MARK: files the page saves (FR-475 to FR-477)

    nonisolated func webView(
        _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
    ) {
        MainActor.assumeIsolated { started(download) }
    }

    nonisolated func webView(
        _ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
    ) {
        MainActor.assumeIsolated { started(download) }
    }

    /// FR-476: a save may come from the page itself or a frame of the page's own host, never a
    /// frame of another site in it (security review 2026-11-24).
    nonisolated static func isOwnFrame(main: Bool, frameHost: String, pageHost: String?) -> Bool {
        if main { return true }
        guard let pageHost, !pageHost.isEmpty else { return false }
        return frameHost.lowercased() == pageHost.lowercased()
    }

    /// FR-476: at most `savesPerAction` saves per action of Claude's (a page could start
    /// hundreds); the rest are refused and counted for Claude. Each action of Claude's starts a
    /// new count (`begin`).
    func takeSaveSlot() -> Bool {
        guard savesInWindow < Self.savesPerAction else {
            savesRefused += 1
            return false
        }
        savesInWindow += 1
        return true
    }

    private func started(_ download: WKDownload) {
        download.delegate = self
        saving[ObjectIdentifier(download)] = Saving(download: download, started: ContinuousClock.now)
        watchSize(download)
    }

    /// WebKit writes the save to a staging file of Latchkey's own in Downloads (a hidden name
    /// with a fresh UUID, so nobody else's file); it gets its own name when complete.
    nonisolated func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        MainActor.assumeIsolated {
            let id = ObjectIdentifier(download)
            guard saving[id] != nil else { return completionHandler(nil) }
            let name = BrowserDownloads.name(
                disposition: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition"),
                suggested: suggestedFilename, address: response.url?.absoluteString ?? "", type: response.mimeType)
            if response.expectedContentLength > Int64(BrowserDownloads.directLimit) {
                saving[id] = nil
                saved(
                    "The page offered \(Self.quoted(name)) (\(BrowserDownloads.size(Int(response.expectedContentLength)))) to save; Latchkey saves at most \(BrowserDownloads.size(BrowserDownloads.directLimit)), so nothing was saved."
                )
                return completionHandler(nil)
            }
            do {
                try FileManager.default.createDirectory(at: downloadsFolder, withIntermediateDirectories: true)
            } catch {
                saving[id] = nil
                saved("Latchkey couldn't save \(Self.quoted(name)): \(downloadsFolder.path) can't be written.")
                return completionHandler(nil)
            }
            BrowserDownloads.sweepStaging(in: downloadsFolder, keeping: Set(saving.values.compactMap(\.staging)))
            let staging = BrowserDownloads.stagingFile(in: downloadsFolder)
            saving[id]?.staging = staging
            saving[id]?.name = name
            completionHandler(staging)
        }
    }

    nonisolated func downloadDidFinish(_ download: WKDownload) {
        MainActor.assumeIsolated {
            guard let r = saving.removeValue(forKey: ObjectIdentifier(download)), let staging = r.staging else {
                return
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: staging.path)[.size] as? Int) ?? 0
            do {
                // To a free name, never over another file (FR-438), marked as from the web.
                let file = try BrowserDownloads.move(
                    staging, name: r.name, from: download.originalRequest?.url?.absoluteString ?? "",
                    in: downloadsFolder)
                saved(
                    "Saved \(Self.quoted(file.lastPathComponent)) (\(BrowserDownloads.size(size))), which the page offered to save, to \(file.path). Read it with files_read and that path; it is marked as downloaded from the web, as Safari marks downloads."
                )
            } catch {
                try? FileManager.default.removeItem(at: staging)
                saved(
                    "The page's file \(Self.quoted(r.name)) arrived but couldn't be put in \(downloadsFolder.path); nothing was saved."
                )
            }
        }
    }

    nonisolated func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        MainActor.assumeIsolated {
            guard let r = saving.removeValue(forKey: ObjectIdentifier(download)) else { return }
            if let f = r.staging { try? FileManager.default.removeItem(at: f) }
            saved(
                "The page's file \(r.name.isEmpty ? "" : Self.quoted(r.name) + " ")couldn't be saved (\(error.localizedDescription)). Nothing was saved."
            )
        }
    }

    /// Stops a save and removes its staging file, also once WebKit has stopped writing it.
    private static func stop(_ r: Saving) {
        let staging = r.staging
        r.download.cancel { _ in
            if let staging { try? FileManager.default.removeItem(at: staging) }
        }
        if let staging { try? FileManager.default.removeItem(at: staging) }
    }

    /// Stops a save that grows past the most Latchkey saves (a stream with no length given), or
    /// the saves running together past it, and one still running after 10 minutes
    /// (Constitution II: nothing runs without a deadline).
    private func watchSize(_ download: WKDownload) {
        let id = ObjectIdentifier(download)
        Task { @MainActor [weak self] in
            while let self, let r = self.saving[id] {
                let total = self.saving.values.reduce(Int64(0)) { $0 + $1.download.progress.completedUnitCount }
                let tooBig = total > Int64(BrowserDownloads.directLimit)
                let tooLong = ContinuousClock.now - r.started > .seconds(600)
                if tooBig || tooLong {
                    self.saving[id] = nil
                    Self.stop(r)
                    self.saved(
                        "The page's file\(r.name.isEmpty ? "" : " " + Self.quoted(r.name)) was stopped: "
                            + (tooBig
                                ? "the page's saves grew past \(BrowserDownloads.size(BrowserDownloads.directLimit)), the most Latchkey saves."
                                : "it was still arriving after 10 minutes.") + " Nothing was saved.")
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Waits, up to `atMost`, for the saves started during Claude's last action to end, so the
    /// answer can say what was saved (FR-477); a save still running is told as such.
    func savesEnded(atMost: Duration = .seconds(20)) async {
        let deadline = ContinuousClock.now + atMost
        while saving.values.contains(where: { $0.started >= actionBegan }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Whether a response is sent to be saved (`Content-Disposition: attachment`).
    nonisolated static func isAttachment(_ response: URLResponse) -> Bool {
        guard let d = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") else {
            return false
        }
        return d.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment")
    }

    /// An address for a note: a blob's or data address says only what it is; a web address is
    /// quoted and short (the website's text, not Latchkey's).
    nonisolated static func shown(_ url: URL?) -> String {
        guard let url else { return "no address" }
        switch url.scheme?.lowercased() {
        case "blob": return "a file the page made"
        case "data": return "a file in the page"
        default: return "the address " + quoted(url.absoluteString)
        }
    }

    /// A name or address the website chose, in Latchkey's notes: quoted, one line, at most 80
    /// characters (security review 2026-11-24: a file name could read as Latchkey talking).
    nonisolated static func quoted(_ text: String) -> String {
        let line = text.map { $0.isNewline || $0 == "«" || $0 == "»" ? " " : $0 }
        let short = line.count > 80 ? String(line.prefix(79)) + "…" : String(line)
        return "«" + short + "»"
    }

    private func saved(_ line: String) {
        if savedNotes.count < 5 { savedNotes.append(line) }
    }

    /// The notes of saves since the last answer (FR-477), told once: what was saved, what was
    /// refused, and what is still arriving.
    func takeSaved() -> [String] {
        defer {
            savedNotes = []
            savesRefused = 0
        }
        var out = savedNotes
        if savesRefused > 0 {
            out.append(
                "The page tried to save \(savesRefused) more file\(savesRefused == 1 ? "" : "s") in one action of yours; Latchkey saves at most \(Self.savesPerAction) per action, so those weren't saved."
            )
        }
        for r in saving.values {
            let got = Int(r.download.progress.completedUnitCount)
            out.append(
                "Still saving\(r.name.isEmpty ? "" : " " + Self.quoted(r.name)) (\(BrowserDownloads.size(got)) so far); a later answer says when it is in Downloads."
            )
        }
        return out
    }

    // MARK: navigation

    /// A page going to a site whose Safari cookies it hasn't taken (a click, a redirect, a frame)
    /// takes those it lacks first, never replacing what the site set here during the visit
    /// (FR-441: swapping a cookie under a form could break its own token).
    nonisolated func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        MainActor.assumeIsolated {
            let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            record.loading(navigationAction.request, mainFrame: mainFrame)
            let url = navigationAction.request.url
            if mainFrame { asked = url }
            if let until = family.plainHTTPRefusedUntil, ContinuousClock.now < until,
                url?.scheme?.lowercased() == "http"
            {
                saved(
                    "The page tried to go to a plain-HTTP address (\(url?.host() ?? "?")) right after a sign-in was typed: Latchkey stopped it, and the page stayed."
                )
                decisionHandler(.cancel)
                return
            }
            // FR-475, FR-476: a link the page marks to save (`download`, often a blob of its own)
            // is saved, as Safari saves it, and the page stays; without this WebKit went to the
            // file's address, which ended Claude's script (problem report 2026-11-24).
            if navigationAction.shouldPerformDownload {
                // Only the page's own frames, not another site's frame in it (security review).
                let source = navigationAction.sourceFrame
                let ownFrame = Self.isOwnFrame(
                    main: source.isMainFrame, frameHost: source.securityOrigin.host, pageHost: webView.url?.host())
                if !mayDownload || !ownFrame {
                    saved(
                        "The page tried to save a file (\(Self.shown(url))) "
                            + (ownFrame ? "on its own, not during your action" : "from a frame of another site")
                            + ": nothing was saved, and the page stayed.")
                    decisionHandler(.cancel)
                } else if takeSaveSlot() {
                    decisionHandler(.download)
                } else {
                    decisionHandler(.cancel)
                }
                return
            }
            guard mayCopy(), let host = url?.host()?.lowercased(), !host.isEmpty, !taken.contains(host),
                ["http", "https"].contains(url?.scheme?.lowercased() ?? ""), sessions?.isOwn(host) != true
            else {
                decisionHandler(.allow)
                return
            }
            taken.insert(host)
            Task { @MainActor [weak self] in
                await self?.takeSafarisCookies(for: host, overwrite: false)
                decisionHandler(.allow)
            }
        }
    }

    nonisolated func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        MainActor.assumeIsolated {
            record.answered(navigationResponse.response, mainFrame: navigationResponse.isForMainFrame)
            let type = navigationResponse.response.mimeType ?? ""
            // FR-475: during Claude's own action, a file the server sends to save (an attachment)
            // or that no page shows (an archive) is saved, as Safari saves it; a PDF stays a page
            // that is a file (FR-452), as Safari shows it.
            if navigationResponse.isForMainFrame, mayDownload, type != "application/pdf",
                !navigationResponse.canShowMIMEType || Self.isAttachment(navigationResponse.response)
            {
                if takeSaveSlot() {
                    loadBecameSave = true
                    decisionHandler(.download)
                } else {
                    decisionHandler(.cancel)
                }
                return
            }
            if navigationResponse.isForMainFrame, let url = navigationResponse.response.url,
                !navigationResponse.canShowMIMEType || type == "application/pdf"
            {
                file = (url.absoluteString, type)
                decisionHandler(.cancel)
                done(true)
                return
            }
            decisionHandler(.allow)
        }
    }

    // MARK: a load under way, and how each load ends (FR-421c, FR-1446)

    /// The main frame's load that started and hasn't been shown yet: its address and when it
    /// started. A reading of the page says so first (FR-421c): a site's next address got no answer
    /// while Claude read the old page and its spinner, with nothing saying a load was under way
    /// (problem report, 2026-12-03).
    private var pending: (navigation: WKNavigation?, address: URL?, since: ContinuousClock.Instant)?
    /// The address the main frame was last asked to load (WebKit's own, never the page's word).
    private var asked: URL?

    nonisolated func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            pending = (navigation, asked ?? webView.url, ContinuousClock.now)
        }
    }

    nonisolated func webView(
        _ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
    ) {
        MainActor.assumeIsolated {
            record.add(PageRecord.Event(time: record.time(), kind: "redirect", address: webView.url?.absoluteString))
            if let p = pending, p.navigation === navigation { pending?.address = webView.url ?? p.address }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            commits += 1
            closedRefs = []
            record.requests.pageShown()
            record.add(PageRecord.Event(time: record.time(), kind: "commit", address: webView.url?.absoluteString))
            if pending?.navigation === navigation { pending = nil }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            record.add(PageRecord.Event(time: record.time(), kind: "finish", address: webView.url?.absoluteString))
            if pending?.navigation === navigation { pending = nil }
            if isCurrent(navigation) { done(true) }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        MainActor.assumeIsolated {
            ended(navigation, error)
            if isCurrent(navigation) { failed(error) }
        }
    }

    /// A load that failed, or was replaced by another (-999), into the record with its error's
    /// domain and code (never its message, which may hold the address).
    private func ended(_ navigation: WKNavigation?, _ error: any Error) {
        let e = error as NSError
        let address =
            (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? (pending?.navigation === navigation ? pending?.address : nil)
        record.add(
            PageRecord.Event(
                time: record.time(), kind: "fail", address: address?.absoluteString, text: "\(e.domain) \(e.code)"))
        if pending?.navigation === navigation { pending = nil }
    }

    /// FR-421c: what a reading of the page says first while a load of a new address has no answer.
    private func loadUnderWay() -> String? {
        guard web?.isLoading == true, let p = pending else { return nil }
        var shown = "a new address"
        if let a = p.address, var c = URLComponents(url: a, resolvingAgainstBaseURL: false) {
            c.query = nil
            c.fragment = nil
            c.user = nil
            c.password = nil
            shown = c.string ?? shown
        }
        return Self.loadNote(address: shown, waited: ContinuousClock.now - p.since)
    }

    /// How long a reading waits, from its start, for the site's answers to what the page asked for.
    static let answerLimit: Duration = .seconds(4)
    /// How far into its call a reading still waits for them: after a long load the rest of a call's 27 seconds
    /// (FR-491) is for reading the page and its frames.
    static let answerLatest: Duration = .seconds(18)
    /// How old a request without an end may be and still be said to be waiting.
    static let answerNoted: Duration = .seconds(30)

    /// Waits while the page's own scripts wait for its site (FR-499): a list can say "0 results" and stand still
    /// until the answer comes. Then for the page to draw it, or the page it went on to. Ends with a dialog, the
    /// limit, or the call.
    private func siteAnswered(since began: ContinuousClock.Instant) async {
        let left = Self.answerLatest - (CallSteps.current?.elapsed ?? .zero)
        let end = min(began + Self.answerLimit, ContinuousClock.now + left)
        func waits() -> Bool {
            web?.url?.host().map { !record.requests.open(toSiteOf: $0, within: Self.answerLimit).isEmpty } ?? false
        }
        guard waits(), ContinuousClock.now < end else { return }
        let shown = commits
        await CallSteps.step("waiting for the site's answer to the page") {
            while shown == commits, holding == nil, waits(), ContinuousClock.now < end {
                guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
            }
        }
        guard holding == nil, !Task.isCancelled else { return }
        await PageScripts.quiet(atMost: .milliseconds(1500)) { try await script(PageScripts.changes) }
    }

    /// What the page still waits for (FR-499).
    private func siteUnderWay() -> String? {
        guard let host = web?.url?.host() else { return nil }
        let waiting = record.requests.open(toSiteOf: host, within: Self.answerNoted)
        guard !waiting.isEmpty else { return nil }
        var each = waiting.prefix(3).map { "\($0.method) \($0.to) (\(CallSteps.secondsWords($0.asked)) so far)" }
        if waiting.count > 3 { each.append("\(waiting.count - 3) more") }
        return
            "(The page still waits for the site's answer to \(each.joined(separator: "; ")): what it shows below may be from before it, such as an empty list or 0 results. Read it again in a moment with browser_look and this page's name.)\n"
    }

    /// The note on a load. `address` is shown cut to 300 characters, so a page that starts a load
    /// to a long address can't fill every answer with it.
    nonisolated static func loadNote(address: String, waited: Duration) -> String {
        let shown = address.count > 300 ? String(address.prefix(300)) + "…" : address
        return
            "(A load of \(shown) started \(CallSteps.secondsWords(waited)) ago and has no answer yet: the page below is what showed before it. Read it again in a moment with browser_look and this page's name.)\n"
    }

    /// Instrumentation (spec 014 FR-1446): WebKit ended the page's web process (memory pressure,
    /// a crash). Nothing said so before: a site came back signed out with the Mac locked,
    /// and its report couldn't tell whether this happened (problem report of 2026-11-29). The
    /// page then loads again, as WebKit itself does when no delegate handles this (handling it
    /// turns that off), and a dialog it held is gone with it, so the page isn't left refusing
    /// scripts for it (security review 2026-11-29).
    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        MainActor.assumeIsolated {
            cancelHeld(why: "because the page's web process ended")
            if stopping != nil { return }  // Latchkey's own doing, and it loads this page (`stopScript`)
            record.add(PageRecord.Event(time: record.time(), kind: "ended", text: "the web process ended"))
            EventLog.shared.record(
                .browser, "Your AI's page \(name)'s web process ended (WebKit stopped it); the page loads again",
                error: true)
            // Its address, not a reload, which could send a form again: a window that shares the web
            // process ends with a script Latchkey stopped (FR-463c).
            if let address = shownAddress { web?.load(URLRequest(url: address)) }
        }
    }

    /// The address of the page shown, not of a load that has no answer yet: WebKit's `url` is that one.
    private var shownAddress: URL? {
        guard let w = web else { return nil }
        return pending == nil ? w.url : w.backForwardList.currentItem?.url
    }

    /// Whether WebKit's news is of the load Latchkey waits for: a late word of an earlier load (a
    /// file whose load was stopped, seen with the suites side by side) must not end or fail the
    /// next one. A load WebKit gave no navigation for counts as the current one.
    private func isCurrent(_ navigation: WKNavigation?) -> Bool {
        current == nil || navigation == nil || navigation === current
    }

    /// "Cancelled" (-999) is a page replaced by the next one, or back served from memory (seen live
    /// 2026-11-02: back said -999 and showed the page): not a failure.
    private func failed(_ error: any Error) {
        // A file's load was stopped on purpose (FR-452), and a cancelled one (-999) is a page
        // replaced by the next one, or back served from memory: not failures.
        let e = error as NSError
        // A load the response check turned into a save (FR-475) ends with 102: the page stayed.
        if loadBecameSave, e.code == 102 {
            loadBecameSave = false
            done(true)
            return
        }
        // WebKit stops a load it won't show itself too (102, "Frame load interrupted"), at times
        // before the response check above has run (seen with the suites side by side): a file.
        if file == nil, e.code == 102, ["WebKitErrorDomain", WKError.errorDomain].contains(e.domain) {
            let address = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? web?.url?.absoluteString
            if let address { file = (address, "") }
        }
        if file != nil || e.code == NSURLErrorCancelled {
            done(true)
            return
        }
        failure = error.localizedDescription
        done(false)
    }

    nonisolated func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        MainActor.assumeIsolated {
            ended(navigation, error)
            if isCurrent(navigation) { failed(error) }
        }
    }

    private func done(_ ok: Bool) {
        finished?.resume(returning: ok)
        finished = nil
    }

    /// The load `navigate` waits for, as WebKit named it.
    private var current: WKNavigation?

    /// How many loads calls have started in this page. A call remembers the number its page has:
    /// another number later means another call loaded its own address, so what the page shows
    /// isn't this call's to answer with (FR-445b; several addresses opened at
    /// once in one page, and every answer was the same page).
    private(set) var loads = 0

    /// Stops a call whose page another call has loaded over since `load`.
    func check(_ load: Int, acted: Bool = false) throws {
        guard load == loads else { throw SafariBrowser.Failure.replaced(acted: acted) }
    }

    /// An action of Claude's on the page of `load` (now's when nil): it goes no further once another
    /// call loaded over that page, and what it fails with then is that, not what the other page made
    /// of it.
    private func turn<T>(_ load: Int?, _ work: () async throws -> T) async throws -> T {
        try notHeld()
        let turn = PageTurn(load: load ?? loads)
        do {
            let r = try await PageTurn.$current.withValue(turn) {
                try check(turn.load)
                return try await work()
            }
            try check(turn.load, acted: turn.acted)
            return r
        } catch {
            try check(turn.load, acted: turn.acted)
            throw error
        }
    }

    /// FR-478a: one of Claude's calls keeps the mouse button pressed in this page. Another action
    /// would let go of it, or take the focus from the page.
    private var buttonHeld = false
    /// How many documents this page has shown, also those it went to by itself.
    private var commits = 0

    /// FR-1371a: a password or code waits in the page for the page to read it.
    private var lettingRead = false

    /// Waits while the page keeps the button `press` turned off and still holds what logins_fill
    /// typed, at most `limit`: true when it does even then. It only looks, so nothing the page does
    /// meanwhile counts as Claude's action, and no other call acts in the page.
    func letRead(_ press: String, atMost limit: Duration) async -> Bool {
        lettingRead = true
        defer { lettingRead = false }
        return await PageScripts.waitWhile(limit) { [weak self] in await self?.unread(press) ?? false }
    }

    private func unread(_ press: String) async -> Bool {
        let off: String?
        if OtherFrames.frameNumber(press) != nil {
            guard let f = try? await otherFrame(press) else { return false }
            off = try? await inFrame(OtherFrames.turnedOff(press), f)
        } else {
            off = try? await script(PageScripts.turnedOff(press), world: Self.signInWorld)
        }
        guard off == "yes" else { return false }
        if (try? await script(PageScripts.holdsTyped, world: Self.signInWorld)) == "yes" { return true }
        guard !signInFrames.isEmpty, let w = web, let frames = await OtherFrames.tree(of: w) else { return false }
        for f in frames.dropFirst() where signInFrames[f.id] == f.info.securityOrigin.host.lowercased() {
            if (try? await inFrame(PageScripts.holdsTyped, f.info, world: Self.signInWorld)) == "yes" { return true }
        }
        return false
    }

    private func notHeld() throws {
        guard !lettingRead else { throw SafariBrowser.Failure.failed(SafariBrowser.signingIn) }
        guard buttonHeld else { return }
        throw SafariBrowser.Failure.failed(
            "Nothing was done: another call is holding the mouse button pressed in this page. Wait for its answer first."
        )
    }

    /// `press` with the button held for `time`, for as long as the document that took the press is
    /// there, so that no other gets the release: no other action comes in between, and the page's
    /// sound is paused all along (FR-489). `landed`: asked once, soon after the press; `stays`:
    /// asked all along, for an element in a frame; on false the button is let go at once.
    private func holding(
        _ time: Duration, in w: WKWebView, landed: @escaping @MainActor () async -> Bool,
        stays: @escaping @MainActor () async -> Bool, _ press: (RealInput.Hold) async -> Void
    ) async {
        buttonHeld = true
        defer { buttonHeld = false }
        let load = PageTurn.current?.load ?? loads
        let shown = commits
        var asked = false
        await press(
            RealInput.Hold(time: time) {
                if !asked {
                    asked = true
                    guard await landed() else { return false }
                }
                await self.pauseMedia()
                guard self.holding == nil, await stays() else { return false }
                return self.web === w && self.loads == load && self.commits == shown
            })
    }

    /// Whether the frame still shows the site and address it did, as WebKit has it (the frame
    /// itself isn't asked: a busy one wouldn't answer).
    private static func isThere(_ t: FrameTarget, in w: WKWebView) async -> Bool {
        guard let now = await OtherFrames.tree(of: w)?.first(where: { $0.id == t.id })?.info else { return false }
        return OtherFrames.origin(now.securityOrigin) == OtherFrames.origin(t.frame.securityOrigin)
            && now.request.url == t.frame.request.url
    }

    /// Right before each click, key or script of an action: the page is still the one it is for.
    private func touch() throws {
        try notHeld()
        guard let t = PageTurn.current else { return }
        try check(t.load, acted: t.acted)
        t.begins()
    }

    /// Runs `start`, then waits for the page it loads to finish, at most `loadLimit`. The load's number.
    @discardableResult
    private func navigate(_ start: (WKWebView) -> WKNavigation?) async throws -> Int {
        try await CallSteps.step("loading the page", acts: true) { try await loading(start) }
    }

    private func loading(_ start: (WKWebView) -> WKNavigation?) async throws -> Int {
        let w = await view()
        loads += 1
        let mine = loads
        cancelHeld(why: "before the page was replaced")  // FR-449
        failure = nil
        file = nil
        finished?.resume(returning: false)
        let before = w.url
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            finished = c
            current = nil
            current = start(w)
            // A page that changes without loading (history.pushState, back within one page) never
            // says it finished: done once its address changed and nothing loads (2026-11-02).
            Task { @MainActor [weak self] in
                let deadline = ContinuousClock.now + Self.loadLimit
                while ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard let self, self.loads == mine, self.finished != nil else { return }
                    if w.url != before, !w.isLoading {
                        self.done(true)
                        return
                    }
                }
                guard let self, self.loads == mine else { return }
                self.done(false)
            }
        }
        try check(mine)  // before `failure`, which is the newer load's by then
        if !ok, let failure {
            throw SafariBrowser.Failure.failed("The page didn't load: \(failure)")
        }
        return mine
    }

    /// After a click or a form: waits up to 5 s for the address to change and the page to
    /// finish, or for a dialog the page holds for Claude (FR-448).
    private func settle(from address: String?, atMost: Duration = .seconds(5)) async {
        await CallSteps.step("waiting for the page to load", folded: true) {
            await settling(from: address, atMost: atMost)
        }
    }

    private func settling(from address: String?, atMost: Duration) async {
        let deadline = ContinuousClock.now + atMost
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            guard let w = web, holding == nil else { return }
            if w.url?.absoluteString != address, !w.isLoading { return }
            // No new page after a second: the action changed this one; `quiet` waits for it.
            if !w.isLoading, ContinuousClock.now > deadline - atMost + .seconds(1) { return }
        }
    }

    /// Runs a script in the page, as text (`text` turns its value into text). A page holding a
    /// dialog runs no script until the dialog is answered: one that would start is refused, and
    /// one running when a dialog comes is answered with the dialog (its late result is dropped).
    private func evaluate(
        _ code: String, async: Bool = false, world: WKContentWorld = RealInput.world,
        text: @escaping @MainActor @Sendable (Any?) -> String
    ) async throws -> String {
        if let stopping {
            let before = loads
            await stopping.value
            // Given up or closed during that wait: nothing more runs, and no new view is made.
            try Task.checkCancellation()
            guard web != nil else { throw closedItself ? goneFailure : SafariBrowser.Failure.noWindow }
            // Only in the page it was for, as it was or loaded again: not in one another call opens.
            guard leaving == 0, loads == before || loads == loadedAgain else {
                throw SafariBrowser.Failure.replaced(acted: false)
            }
        }
        if let holding { throw holding }
        if closedItself, web == nil { throw goneFailure }
        if let file { throw SafariBrowser.Failure.failed(Self.fileNote(name, file)) }
        let w = await view()
        let id = UUID()
        let answered = RealInput.asked(w)
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            waiters[id] = { c.resume(with: $0) }
            // The reply is taken as WebKit delivers it, in order with the page's dialogs: a dialog
            // the page shows right after the script finished doesn't take the script's result.
            if async {
                // An async function body: WebKit awaits its promise (scripts with await).
                w.callAsyncJavaScript(code, arguments: [:], in: nil, in: world) { [weak self] result in
                    answered()
                    guard let self, let waiter = self.waiters.removeValue(forKey: id) else { return }
                    switch result {
                    case .success(let value): waiter(.success(text(value)))
                    case .failure(let error): waiter(.failure(error))
                    }
                }
            } else if world == .page {
                w.evaluateJavaScript(code) { [weak self] value, error in
                    answered()
                    guard let self, let waiter = self.waiters.removeValue(forKey: id) else { return }
                    waiter(error.map { .failure($0) } ?? .success(text(value)))
                }
            } else {
                // A world of Latchkey's own: the page's scripts can't change what this one uses
                // (spec 013: a sign-in's checks and filling, security review 2026-11-21).
                w.evaluateJavaScript(code, in: nil, in: world) { [weak self] result in
                    answered()
                    guard let self, let waiter = self.waiters.removeValue(forKey: id) else { return }
                    switch result {
                    case .success(let value): waiter(.success(text(value)))
                    case .failure(let error): waiter(.failure(error))
                    }
                }
            }
        }
    }

    /// Spec 013: the world sign-in scripts run in, apart from the page's own.
    static let signInWorld = RealInput.world

    private func script(_ code: String, world: WKContentWorld = RealInput.world) async throws -> String {
        do {
            return try await evaluate(code, world: world) { value in
                if let s = value as? String { return s }
                if let n = value as? NSNumber { return n.stringValue }
                return value.map { "\($0)" } ?? ""
            }
        } catch let f as SafariBrowser.Failure {
            throw f
        } catch {
            throw SafariBrowser.Failure.failed("The page's script failed: \(PageScripts.failure(error))")
        }
    }

    /// Claude's action starts: its answers in advance count until it ends (FR-432).
    private func begin(_ answer: DialogAnswer) {
        inAction = true
        dialogAnswer = answer
        presetUntil = nil
        actionBegan = ContinuousClock.now
        savesInWindow = 0
    }

    /// Claude's action ended: its answers in advance count for a moment more (FR-450).
    private func end() {
        // A page's own script can set a cookie WebKit doesn't announce (macOS 26, 2026-11-25):
        // the store is looked at after each of Claude's actions too (FR-454).
        watch?.check()
        inAction = false
        presetUntil = dialogAnswer.given ? ContinuousClock.now + presetWindow : nil
        actedUntil = ContinuousClock.now + downloadWindow
    }

    /// FR-476: whether a save the page starts now is Claude's: during Claude's own action, or the
    /// moment after it. A page saves nothing on its own (security: a page could fill Downloads).
    private var mayDownload: Bool {
        acting || actedUntil.map { ContinuousClock.now < $0 } == true
    }

    /// `load`: the load whose page this call answers with (its turn's, else now's, when nil); `acted`: the call's
    /// action ran before. A page another call loads meanwhile is never read as this one's (FR-445b).
    private func page(offset: Int, waiting: Bool = true, load: Int? = nil, acted: Bool = false) async throws
        -> PageScripts.Page
    {
        let load = load ?? PageTurn.current?.load ?? loads
        let acted = acted || PageTurn.current?.acted == true
        try check(load, acted: acted)
        do {
            let p = try await reading(offset: offset, waiting: waiting)
            try check(load, acted: acted)
            return p
        } catch {
            // A reading the other load cut off failed because of it.
            try check(load, acted: acted)
            throw error
        }
    }

    private func reading(offset: Int, waiting: Bool) async throws -> PageScripts.Page {
        if let file {  // FR-452: nothing to read; the answer says what it is (`fileNote`)
            let name = URL(string: file.address)?.lastPathComponent ?? ""
            return PageScripts.Page(title: name, url: file.address, total: 0, text: "", elements: [])
        }
        if offset == 0, waiting {
            let began = ContinuousClock.now
            await PageScripts.quiet { try await script(PageScripts.changes) }
            await siteAnswered(since: began)
        }
        var p: PageScripts.Page
        do {
            p = try PageScripts.decode(
                try await CallSteps.step("reading the page") { try await script(PageScripts.read(offset: offset)) })
        } catch is DecodingError {
            throw SafariBrowser.Failure.failed("The page didn't answer as expected.")
        }
        await CallSteps.step("reading closed shadow roots") { await addClosedParts(to: &p) }
        await CallSteps.step("reading other sites' frames") { await addOtherFrames(to: &p, offset: offset) }
        if offset == 0 { p.note = loadUnderWay() ?? siteUnderWay() }
        return p
    }

    /// The references given to controls in closed shadow roots of this document: scripts that act on
    /// one run in a world that sees it. Latchkey's own record, never the page's word.
    private var closedRefs: Set<String> = []

    /// The world an action's script on `ref` runs in: the page's own, unless only one of Latchkey's
    /// can see the element.
    private func world(for ref: String?) -> WKContentWorld {
        RealInput.world
    }

    /// FR-466a: the controls in closed shadow roots of the page and of its own site's frames, after
    /// the page's others. A page that doesn't answer in time is read without them.
    private func addClosedParts(to p: inout PageScripts.Page) async {
        guard pageScripts, OtherFrames.seesClosedShadowRoots else { return }
        guard
            let json = try? await bounded(
                PageScripts.read(offset: 0, closedOnly: true), world: RealInput.world, within: .seconds(3)),
            let closed = try? PageScripts.decode(json)
        else {
            EventLog.shared.record(.browser, "A page's closed shadow roots couldn't be read; it was read without them")
            return
        }
        let fit = closed.elements.prefix(max(0, 400 - p.elements.count))
        p.elements += fit
        p.unlisted += closed.unlisted + closed.elements.count - fit.count
        closedRefs.formUnion(closed.elements.map(\.ref))
    }

    /// FR-496: the controls of other sites' frames that show, after the page's own, each marked
    /// with the frame's site as WebKit names it (never as the page says), and at the start of the
    /// page their text. At most 10 frames, 40 controls each, 400 in all; 2 s per frame, 4 s in all:
    /// a frame that doesn't answer is left out (Constitution II).
    private func addOtherFrames(to p: inout PageScripts.Page, offset: Int) async {
        guard pageScripts, holding == nil, file == nil, let w = web else { return }
        guard let frames = await OtherFrames.tree(of: w) else { return }
        var seen: [JSONValue] = []
        let deadline = ContinuousClock.now + .seconds(4)
        for i in OtherFrames.unreached(frames) {
            let f = frames[i]
            let host = f.info.securityOrigin.host.lowercased()
            let left = deadline - ContinuousClock.now
            guard left > .zero, p.elements.count < 400 else {
                seen.append(
                    .object([
                        "host": .string(host),
                        "note": .string("not read: the page's time or 400 controls were used up"),
                    ]))
                continue
            }
            // Without WebKit's lasting number a frame's references couldn't be told from another's.
            guard f.id != 0 else {
                seen.append(.object(["host": .string(host), "note": .string("not read: WebKit gave no frame number")]))
                continue
            }
            let number = frameNumbers[f.id] ?? (frameNumbers.values.max() ?? 0) + 1
            frameNumbers[f.id] = number
            let code = OtherFrames.list(prefix: "f\(number)", start: frameStarts[number] ?? 1)
            guard let json = try? await inFrame(code, f.info, within: min(left, .seconds(2))),
                let listing = try? JSONDecoder().decode(OtherFrames.Listing.self, from: Data(json.utf8))
            else {
                seen.append(.object(["host": .string(host), "note": .string("didn't answer within 2 s")]))
                continue
            }
            frameStarts[number] = listing.next
            seen.append(
                .object([
                    "host": .string(host), "size": .string("\(Int(listing.w))x\(Int(listing.h))"),
                    "controls": .number(Double(listing.elements.count)),
                ]))
            // A frame too small to show anything (an ad script's 1x1) adds nothing.
            guard listing.w >= 2, listing.h >= 2 else { continue }
            for var e in listing.elements.prefix(400 - p.elements.count) {
                e.label = (e.label.isEmpty ? "" : e.label + " ") + "(in a frame of \(host))"
                p.elements.append(e)
            }
            let text = listing.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if offset == 0, !text.isEmpty { p.text += "\n\n[In a frame of \(host):]\n" + text }
        }
        framesSeen = seen
    }

    /// Runs a script in one frame, in `world` (`OtherFrames.world` unless said), as text, within
    /// `within`.
    private func inFrame(
        _ code: String, _ frame: WKFrameInfo, within: Duration = .seconds(10), world: WKContentWorld = OtherFrames.world
    ) async throws -> String {
        if let holding { throw holding }
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        nonisolated(unsafe) let info = frame
        let r: Result<String, SafariBrowser.Failure>? = await Deadline.first(within: within) { @MainActor @Sendable in
            await withCheckedContinuation { (c: CheckedContinuation<Result<String, SafariBrowser.Failure>, Never>) in
                w.evaluateJavaScript(code, in: info, in: world) { result in
                    switch result {
                    case .success(let v): c.resume(returning: .success((v as? String) ?? ""))
                    case .failure(let e):
                        c.resume(returning: .failure(.failed("The frame's script failed: \(PageScripts.failure(e))")))
                    }
                }
            }
        }
        switch r {
        case .success(let text)?: return text
        case .failure(let f)?: throw f
        case nil:
            throw SafariBrowser.Failure.failed(
                "The frame didn't answer within \(within.components.seconds) seconds (it may be busy); nothing more was done."
            )
        }
    }

    /// FR-497: where a person would click `ref`, an element of another site's frame: its point in
    /// the frame (`RealInput.spot` there, with the same checks as on the page), then that point
    /// carried out frame by frame, each frame found in its parent and checked to be what the
    /// parent shows there (`OtherFrames.place`). Answers the point on the page, the frame, and
    /// the point in the frame.
    /// `typing`: for typing or keys, where a date, time or colour field is refused
    /// with its own words (the script that sets one in the page doesn't run in such a frame).
    /// `frameOf`: the reference whose frame the element is in, when `ref` is a name a sign-in
    /// script gave a field of that frame (`OtherFrames.adopt`).
    private func frameSpot(_ ref: String, typing: Bool = false, frameOf: String? = nil) async throws -> FrameTarget {
        guard let number = OtherFrames.frameNumber(frameOf ?? ref), let w = web else {
            throw SafariBrowser.Failure.elementMissing(ref)
        }
        // One budget for the whole climb, and at most 8 frames deep (Constitution II).
        let deadline = ContinuousClock.now + .seconds(10)
        func left() throws -> Duration {
            let l = deadline - ContinuousClock.now
            guard l > .zero else {
                throw SafariBrowser.Failure.failed(
                    "The frames of the page didn't answer within 10 seconds (they may be busy); nothing was done.")
            }
            return l
        }
        // 5 s: a busy Mac's frame tree took over 2 s.
        guard let frames = await OtherFrames.tree(of: w, within: .seconds(5)) else {
            throw SafariBrowser.Failure.failed("WebKit didn't say which frames the page has in time; nothing was done.")
        }
        guard let id = frameNumbers.first(where: { $0.value == number })?.key,
            let i = frames.firstIndex(where: { $0.id == id }), i > 0
        else { throw SafariBrowser.Failure.elementMissing(ref) }
        let host = frames[i].info.securityOrigin.host.lowercased()
        let json = try await inFrame(
            RealInput.spot(ref, lookup: OtherFrames.lookup(ref)), frames[i].info, within: try left())
        guard let at = try? JSONDecoder().decode(RealInput.Spot.self, from: Data(json.utf8)) else {
            throw SafariBrowser.Failure.failed("The frame didn't answer as expected.")
        }
        if at.missing == true { throw SafariBrowser.Failure.elementMissing(ref) }
        if typing, at.refuse == "date" || at.refuse == "colour" {
            throw SafariBrowser.Failure.failed(
                "\(ref) is a date, time or colour field in \(host)'s frame: Latchkey doesn't type into those there (their picker needs the screen). Nothing was typed."
            )
        }
        if let why = Self.refused(ref, at) { throw SafariBrowser.Failure.failed(why) }
        if at.hidden == true { throw SafariBrowser.Failure.failed(Self.notShown(ref, at)) }
        guard var x = at.x, var y = at.y, var vw = at.vw, var vh = at.vh else {
            throw SafariBrowser.Failure.failed("The frame didn't answer as expected.")
        }
        if let c = at.covered { inputNote("The click on \(ref) landed on what is drawn over it there: \(c).") }
        let local = (x: x, y: y)
        var child = i
        var depth = 0
        while let parent = frames[child].parent {
            depth += 1
            guard depth <= 8 else {
                throw SafariBrowser.Failure.failed(
                    "Nothing was clicked: \(host)'s frame with \(ref) is more than 8 frames deep in the page.")
            }
            let code = OtherFrames.place(
                origin: OtherFrames.origin(frames[child].info.securityOrigin), w: vw, h: vh, x: x, y: y)
            let answer = try await inFrame(code, frames[parent].info, within: try left())
            guard let place = try? JSONDecoder().decode(OtherFrames.Place.self, from: Data(answer.utf8)) else {
                throw SafariBrowser.Failure.failed("The page didn't answer as expected.")
            }
            guard let px = place.x, let py = place.y else {
                EventLog.shared.record(
                    .browser,
                    "A click or hover in another site's frame (\(host)) wasn't made: its place on the page "
                        + (place.covered != nil
                            ? "has something drawn over it"
                            : place.hidden == true
                                ? "isn't shown" : place.several != nil ? "matched several frames" : "wasn't found"))
                throw SafariBrowser.Failure.failed(OtherFrames.refusal(ref, host: host, place))
            }
            x = px
            y = py
            child = parent
            guard frames[child].parent != nil else { break }
            let size = try await inFrame(
                "JSON.stringify([innerWidth, innerHeight])", frames[child].info, within: try left())
            guard let wh = try? JSONDecoder().decode([Double].self, from: Data(size.utf8)), wh.count == 2 else {
                throw SafariBrowser.Failure.failed("The page didn't answer as expected.")
            }
            vw = wh[0]
            vh = wh[1]
        }
        return FrameTarget(x: x, y: y, frame: frames[i].info, host: host, local: local, id: frames[i].id, at: at)
    }

    /// An element of another site's frame as `frameSpot` found it: its point on the page, the
    /// frame (and WebKit's lasting number for it), its site, its point in the frame, what the
    /// frame's spot script said of it, and, once the pointer moved there, the window's point.
    private struct FrameTarget {
        var x: Double
        var y: Double
        var frame: WKFrameInfo
        var host: String
        var local: (x: Double, y: Double)
        var id: UInt64
        var at: RealInput.Spot
        var point = NSPoint.zero
    }

    /// FR-497: the pointer moves to the element's point on the page, and only when WebKit itself
    /// delivered that move into the element's frame, at the element's point and onto the element
    /// (`OtherFrames.moveRecorder`, `reached`), is anything more done: else the frame isn't where
    /// it was found, and nothing is pressed. Answers the point and what to check the press by.
    private func pointAtFrameElement(
        _ ref: String, _ w: WKWebView, typing: Bool = false, frameOf: String? = nil
    ) async throws -> FrameTarget {
        var target = try await frameSpot(ref, typing: typing, frameOf: frameOf)
        _ = try await inFrame(OtherFrames.forgetMove, target.frame)
        let p = RealInput.windowPoint(target.x, target.y, in: w)
        try touch()
        await RealInput.move(to: p, in: w)
        let said = try await inFrame(OtherFrames.reached(ref, which: "move"), target.frame)
        let move = try? JSONDecoder().decode(OtherFrames.Reached.self, from: Data(said.utf8))
        guard OtherFrames.at(move, target.local.x, target.local.y) else {
            EventLog.shared.record(
                .browser,
                "A click or hover in another site's frame (\(target.host)) wasn't made: the pointer at its place reached "
                    + (move == nil ? "another frame" : "the frame at another point or element"))
            throw SafariBrowser.Failure.failed(
                "Nothing was clicked: the pointer at \(ref)'s place didn't reach it in \(target.host)'s frame (the page may be moving). Read the page again with browser_look."
            )
        }
        target.point = p
        return target
    }

    /// FR-497: the click on an element of another site's frame. With the pointer on it, the
    /// frame's place is found again (the page may have drawn something over the frame as the
    /// pointer came: its own pointer events see it arrive) and must be where the pointer is; then
    /// the press; then the frame must have taken the press at the element. When it didn't, the
    /// press reached something else of the page, and the answer says so.
    @discardableResult
    private func clickFrameElement(
        _ ref: String, _ w: WKWebView, typing: Bool = false, frameOf: String? = nil, hold: Duration? = nil
    ) async throws -> FrameTarget {
        let at = try await pointAtFrameElement(ref, w, typing: typing, frameOf: frameOf)
        let again = try await frameSpot(ref, typing: typing, frameOf: frameOf)
        guard abs(RealInput.windowPoint(again.x, again.y, in: w).x - at.point.x) <= 1.5,
            abs(RealInput.windowPoint(again.x, again.y, in: w).y - at.point.y) <= 1.5
        else {
            throw SafariBrowser.Failure.failed(
                "Nothing was clicked: \(ref) moved in \(at.host)'s frame as the pointer came. Read the page again with browser_look."
            )
        }
        try touch()
        var landed = false
        if let hold {
            // Asked while the button is down: a button held long enough is often gone after it.
            await holding(
                hold, in: w,
                landed: {
                    landed = await self.pressReached(ref, at)
                    return landed
                }, stays: { await Self.isThere(at, in: w) }
            ) { await RealInput.press(at: at.point, in: w, hold: $0) }
        } else {
            await RealInput.press(at: at.point, in: w)
            landed = await pressReached(ref, at)
        }
        if let holding { throw holding }  // FR-478b
        guard landed else {
            EventLog.shared.record(
                .browser, "A click meant for another site's frame (\(at.host)) reached something else of the page")
            throw SafariBrowser.Failure.failed(
                "The press meant for \(ref) didn't reach it in \(at.host)'s frame: the page put something else there as the pointer came, and that took the click. Read the page with browser_look to see what changed."
            )
        }
        return at
    }

    /// Whether the frame took the press at the element.
    private func pressReached(_ ref: String, _ at: FrameTarget) async -> Bool {
        let said = try? await inFrame(OtherFrames.reached(ref, which: "down"), at.frame)
        let down = said.flatMap { try? JSONDecoder().decode(OtherFrames.Reached.self, from: Data($0.utf8)) }
        return OtherFrames.at(down, at.local.x, at.local.y)
    }

    /// The focus into a control of another site's frame as a person puts it there (a
    /// field: the real click of FR-497, with all its checks; anything else: as Tab gives it),
    /// then checked as `frameFocusLost` does. `nothing` starts the refusal ("Nothing was typed").
    private func focusFrameElement(_ ref: String, _ w: WKWebView, typing: Bool = false, nothing: String)
        async throws -> FrameTarget
    {
        let probe = try await frameSpot(ref, typing: true)
        let target: FrameTarget
        if probe.at.off == "disabled" || (typing && probe.at.off != nil) {
            throw SafariBrowser.Failure.failed(Self.turnedOff(ref))
        }
        if probe.at.field == true {
            target = try await clickFrameElement(ref, w, typing: true)
        } else {
            target = probe
            try check(try await inFrame(OtherFrames.focusScript(ref), probe.frame), ref: ref)
        }
        if let lost = await frameFocusLost(ref, target, w) {
            throw SafariBrowser.Failure.failed(
                "\(nothing): the focus isn't on \(ref) in \(target.host)'s frame (\(lost)). Read the page with browser_look."
            )
        }
        return target
    }

    /// Keys go into another site's frame only while that very frame (the one WebKit
    /// knows by the reference's lasting number) has the page's focus, as WebKit tells the frame
    /// itself (`hasFocus`), and the frame's focus is on the element Claude named. A refusal goes
    /// to the browser log.
    /// Nil while it holds; else why not, in Latchkey's words (said in the answer and the log, so
    /// a refusal is diagnosable).
    private func frameFocusLost(_ ref: String, _ t: FrameTarget, _ w: WKWebView) async -> String? {
        let held = try? await inFrame(OtherFrames.holdsFocus(ref), t.frame, within: .seconds(5))
        if held == "yes" { return nil }
        let why =
            switch held {
            case "blur"?: "the focus is elsewhere in the page"
            case "no"?: "the frame's focus is on another element"
            case "missing"?: "it is no longer in the frame"
            default: "the frame didn't say in time what has its focus"
            }
        EventLog.shared.record(
            .browser, "Typing or keys meant for another site's frame (\(t.host)) weren't sent: \(why)")
        return why
    }

    /// FR-498: an action other than a click or a hover on a reference in another site's frame.
    private func pointerOnly(_ ref: String?) throws {
        if let ref, OtherFrames.frameNumber(ref) != nil {
            throw SafariBrowser.Failure.failed(OtherFrames.onlyPointer(ref))
        }
    }

    // MARK: what Claude does

    func open(_ url: String) async throws -> PageScripts.Page { try await opened(url, offset: 0).page }

    /// Opens an address: the page from `offset` on, and the load it is of (FR-445b).
    func opened(_ url: String, offset: Int) async throws -> (page: PageScripts.Page, load: Int) {
        let address = try SafariBrowser.normalize(url)
        guard let u = URL(string: address) else { throw SafariBrowser.Failure.failed("That address isn't valid.") }
        actedUntil = nil  // FR-476: a page opened isn't Claude's action on the last one
        try await scriptEnded()
        _ = await CallSteps.step("making the page's view") { await view() }
        await CallSteps.step("kept sign-ins") { await ready() }  // FR-1353: Latchkey's kept sign-ins first
        // FR-441: Safari's copy wins
        _ = await CallSteps.step("Safari's cookies") { await takeSafarisCookies(for: u.host()) }
        let load = try await navigate { $0.load(URLRequest(url: u)) }
        var p = try await page(offset: 0, load: load)
        if offset > 0 { return (try await page(offset: offset, load: load), load) }
        // A slow site still loading after the limit answered with an empty page and no word of
        // why (a slow public site).
        if file == nil, p.note == nil, web?.isLoading == true,
            p.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            p.text =
                "(The page is still loading after \(Self.loadLimit.components.seconds) seconds: read it again in a moment with browser_look and this page's name.)"
        }
        return (p, load)
    }

    /// A page from text, at `base` (tests: the real WebKit view, no network).
    func open(html: String, base: URL) async throws -> PageScripts.Page {
        actedUntil = nil  // FR-476: a page opened isn't Claude's action on the last one
        _ = await view()
        await ready()
        await takeSafarisCookies(for: base.host())
        let load = try await navigate { $0.loadHTMLString(html, baseURL: base) }
        return try await page(offset: 0, load: load)
    }

    func read(offset: Int) async throws -> PageScripts.Page {
        guard web != nil else { throw SafariBrowser.Failure.noWindow }
        return try await page(offset: offset)
    }

    /// The page as it is now, without waiting for its own work (FR-492a): what an action's
    /// answer is compared with.
    func current() async throws -> PageScripts.Page {
        guard web != nil else { throw SafariBrowser.Failure.noWindow }
        return try await page(offset: 0, waiting: false)
    }

    /// `load`: the load Claude's action is for, when the caller already looked at the page.
    /// `hold`: how long the button stays pressed (FR-478a).
    func click(_ ref: String, answer: DialogAnswer = DialogAnswer(), load: Int? = nil, hold: Duration? = nil)
        async throws -> PageScripts.Page
    {
        try await turn(load) { try await clicking(ref, answer: answer, hold: hold) }
    }

    private func clicking(_ ref: String, answer: DialogAnswer, hold: Duration?) async throws -> PageScripts.Page {
        begin(answer)
        defer { end() }
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        let before = w.url?.absoluteString
        // FR-478: a real mouse's click; the browser itself follows a link or sends a form.
        // FR-497: in another site's frame, pressed only where WebKit's pointer reached it.
        if OtherFrames.frameNumber(ref) != nil {
            try await active { try await self.clickFrameElement(ref, w, hold: hold) }
        } else {
            try await active { _ = try await self.mouseClick(ref, w, hold: hold) }
        }
        // Closed meanwhile, or the call given up: no page to answer with (none is made for it).
        guard web === w else { throw closedItself ? goneFailure : SafariBrowser.Failure.noWindow }
        try Task.checkCancellation()
        await settle(from: before)
        return try await page(offset: 0)
    }

    func type(_ ref: String, text: String, submit: Bool, answer: DialogAnswer = DialogAnswer()) async throws
        -> PageScripts.Page
    {
        try await turn(nil) { try await typing(ref, text: text, submit: submit, answer: answer) }
    }

    private func typing(_ ref: String, text: String, submit: Bool, answer: DialogAnswer) async throws
        -> PageScripts.Page
    {
        begin(answer)
        defer { end() }
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        if OtherFrames.frameNumber(ref) != nil { return try await typeInFrame(ref, text: text, submit: submit, w) }
        let before = w.url?.absoluteString
        // Typed into a password or code field: kept to be blanked in a problem report (spec 014
        // FR-1448), asked in the hidden world before typing.
        // Not while the page holds a dialog or is a file (the script would wait, and typing must
        // fail at once as before), and at most 2 s. Fails closed: anything but "no" keeps the
        // text to blank (security review 2026-11-25).
        if holding == nil, file == nil {
            let answer: String? = await Deadline.first(within: .seconds(2)) { @MainActor @Sendable [weak self] in
                await self?.hidden(PageRecord.secretField(ref), async: false)
            }
            if answer != "no" { record.typedSecret(text) }
        } else {
            record.typedSecret(text)
        }
        let at = try await spot(ref)
        // FR-480a: known before any key, so none goes to the page instead.
        if at.off != nil { throw SafariBrowser.Failure.failed(Self.turnedOff(ref)) }
        if at.kind == "select" || at.refuse == "colour" || at.dateField == true {
            // FR-484: a list takes the option as its menu's choice gives it, a colour or date
            // field the value as its panel or calendar gives it (input, change).
            try touch()
            try check(
                (try await CallSteps.step("typing script", acts: true) {
                    try await script(PageScripts.type(ref, text: text, submit: false), world: world(for: ref))
                }).split(separator: "\n").first.map(String.init) ?? "", ref: ref, option: text)
            return try await page(offset: 0)
        }
        // FR-480: click the field, Select All when it holds something, then a key per character;
        // submit presses Enter.
        try await active(keys: true) {
            try await self.focusField(ref, at, w)
            if at.filled == true {
                try touch()
                _ = NSApp.sendAction(#selector(NSText.selectAll(_:)), to: w, from: nil)
                if text.isEmpty, let back = RealInput.stroke(for: try PageScripts.Key("Backspace")) {
                    await self.beforeKey?(w, "Backspace")
                    await RealInput.press(back, in: w)
                    try reached(w, "Backspace", before: "\(ref) may still hold its text. ")
                }
            }
            // FR-498: typing doesn't start with the focus in another site's frame (the click
            // reached the page's field, but the page's own script may have moved the focus). Not
            // asked per character: such a frame refuses the keys itself (`RealInput.counter`), however
            // late it takes the focus, and each goes only once the one before was taken.
            if let site = await OtherFrames.focusedFrame(of: w) {
                throw SafariBrowser.Failure.failed(
                    "Nothing was typed: the focus is in another site's frame (\(site)), not on \(ref). Read the page with browser_look; to type into the frame's field, name its reference (like f1e2)."
                )
            }
            try touch()
            let load = loads
            let typed = await RealInput.type(text, in: w, while: { self.loads == load })
            // Never on out of order (a character after keys the page hadn't taken lands before
            // them: "Céaf", on a busy Mac), and never Enter on a half-typed text.
            try notStrayed(w, "The typing into \(ref) stopped")
            guard typed.taken else {
                throw SafariBrowser.Failure.failed(Self.notTaken(typed.count, of: text.count, submit: submit))
            }
            if submit, let enter = RealInput.stroke(for: try PageScripts.Key("Enter")) {
                try touch()
                await self.beforeKey?(w, "Enter")
                await RealInput.press(enter, in: w)
                try notStrayed(w, "The text was typed into \(ref), but Enter didn't reach the page")
                try reached(w, "Enter", before: "The text was typed into \(ref). ")
            }
        }
        if submit { await settle(from: before) }
        return try await page(offset: 0)
    }

    /// FR-498: ends an action whose key came to another site's frame that it wasn't for. The frame got
    /// nothing of it.
    private func notStrayed(_ w: WKWebView, _ what: String, after: String = "") throws {
        guard RealInput.strayed(w) else { return }
        EventLog.shared.record(.browser, "Keys stopped: another site's frame took the focus meanwhile, and got none")
        throw SafariBrowser.Failure.failed(
            "\(what): another site's frame took the focus meanwhile. That frame got none of it. Read the page with browser_look to see what the page took; to type into the frame's field, name its reference (like f1e2)."
                + after)
    }

    /// Ends an action whose last key's press wasn't told by the page it was for: another site's frame that got rid
    /// of Latchkey's script may have taken it, or a page that did the same took it. `before`: what the action did until
    /// then. A question the page asks meanwhile, or a page that closed itself on the key, is told as that.
    private func reached(_ w: WKWebView, _ key: String, before: String, after: String = "") throws {
        guard web === w else { throw closedItself ? goneFailure : SafariBrowser.Failure.noWindow }
        if let holding { throw holding }  // FR-448
        guard !RealInput.arrived(w) else { return }
        EventLog.shared.record(.browser, "Keys stopped: a key's press wasn't told by the page it was for")
        throw SafariBrowser.Failure.failed(
            "\(before)\(key) may not have reached the page: the page didn't tell Latchkey of it, so nothing more was pressed. Something else in the page may have taken the focus, or the page is busy or still loading. Read the page with browser_look before pressing it again."
                + after)
    }

    /// Runs `work` with one frame of another site taking Latchkey's keys (`RealInput.allowKeys`), its word alone
    /// counting for them (`RealInput.only`), and refusing them again whatever happened: told without waiting, as a frame that asks something or is
    /// busy answers nothing, and in line before any later key.
    private func keys<T>(for frame: WKFrameInfo, _ work: () async throws -> T) async throws -> T {
        let w = web
        if let w { RealInput.only(frame, in: w) }
        defer {
            if let w { RealInput.only(nil, in: w) }
            w?.evaluateJavaScript(RealInput.refuseKeys, in: frame, in: RealInput.world) { _ in }
        }
        _ = try await inFrame(RealInput.allowKeys(until: Date.now + 25), frame, world: RealInput.world)
        return try await work()
    }

    /// FR-498: typing into a field of another site's frame, as on the page (FR-480):
    /// the frame's field gets the real click of FR-497, Select All when it holds something, then a
    /// key per character; Enter only while the focus is still on it. Unlike on the page, each
    /// character goes only after `frameFocusLost` again (security review 2026-11-29: what the frame
    /// keeps from the page, such as a card number, must not flow to the page when the page moves
    /// the focus mid-typing), all within 20 s. What is typed there is always kept to be blanked in
    /// a problem report (the frame controls every attribute that would say it isn't a secret).
    private func typeInFrame(_ ref: String, text: String, submit: Bool, _ w: WKWebView) async throws
        -> PageScripts.Page
    {
        let before = w.url?.absoluteString
        record.typedSecret(text)
        let until = ContinuousClock.now + .seconds(20)
        try await active(keys: true) {
            let t = try await self.focusFrameElement(ref, w, typing: true, nothing: "Nothing was typed")
            try await self.keys(for: t.frame) {
                if t.at.filled == true {
                    try touch()
                    _ = NSApp.sendAction(#selector(NSText.selectAll(_:)), to: w, from: nil)
                    if text.isEmpty, let back = RealInput.stroke(for: try PageScripts.Key("Backspace")) {
                        await self.beforeKey?(w, "Backspace")
                        await RealInput.press(back, in: w)
                        try reached(w, "Backspace", before: "\(ref) may still hold its text. ")
                    }
                }
                var n = 0
                for ch in text {
                    guard ContinuousClock.now < until else {
                        throw SafariBrowser.Failure.failed(
                            "Typing into \(ref) ran out of its 20 seconds (\(t.host)'s frame was slow to answer): \(n) of \(text.count) characters were typed, and nothing more"
                                + (submit ? "; Enter wasn't pressed." : "."))
                    }
                    if let lost = await self.frameFocusLost(ref, t, w) {
                        throw SafariBrowser.Failure.failed(
                            (n == 0
                                ? "Nothing was typed"
                                : "\(n) of \(text.count) characters were typed, then nothing more")
                                + ": the focus isn't on \(ref) in \(t.host)'s frame (\(lost)). Read the page with browser_look."
                        )
                    }
                    try touch()
                    await self.beforeKey?(w, String(ch))
                    let typed = await RealInput.type(String(ch), in: w)
                    if RealInput.wentElsewhere(w) {
                        throw SafariBrowser.Failure.failed(
                            "\(n) of \(text.count) characters were typed into \(ref), and the next one went elsewhere in the page: something there took the focus from \(t.host)'s frame. Nothing more was typed. Read the page with browser_look."
                        )
                    }
                    guard typed.taken else {
                        throw SafariBrowser.Failure.failed(Self.notTaken(n, of: text.count, submit: submit))
                    }
                    n += 1
                }
                if submit, let enter = RealInput.stroke(for: try PageScripts.Key("Enter")) {
                    if let lost = await self.frameFocusLost(ref, t, w) {
                        throw SafariBrowser.Failure.failed(
                            "Typed into \(ref), but Enter wasn't pressed: the focus isn't on it in \(t.host)'s frame (\(lost)). Read the page with browser_look."
                        )
                    }
                    try touch()
                    await self.beforeKey?(w, "Enter")
                    await RealInput.press(enter, in: w)
                    try reached(w, "Enter", before: "The text was typed into \(ref). ")
                }
            }
        }
        if submit { await settle(from: before) }
        return try await page(offset: 0)
    }

    func back() async throws -> PageScripts.Page {
        if let stopping { await stopping.value }
        try Task.checkCancellation()
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        let before = w.url
        var load = loads
        if w.canGoBack {
            load = try await navigate { $0.goBack() }
        } else {
            // WebKit's own list may not have an entry the page made (history.pushState): the
            // page's history goes back then.
            _ = try await CallSteps.step("back script", acts: true) {
                try? await w.evaluateJavaScript("history.back(); 1")
            }
            await settle(from: before?.absoluteString)
            guard w.url != before else { throw SafariBrowser.Failure.failed("There's no page to go back to.") }
        }
        return try await page(offset: 0, load: load, acted: true)
    }

    /// What the page holds in writing (`PageScripts.written`), asked in Latchkey's own world, where
    /// the page can't change the answer; nil when it doesn't say.
    func written() async -> String? {
        try? await bounded(PageScripts.written, world: RealInput.world)
    }

    func run(_ code: String, answer: DialogAnswer = DialogAnswer()) async throws -> String {
        let load = loads
        begin(answer)
        defer { end() }
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        return try await withTaskCancellationHandler {
            try await running(code, w, load: load)
        } onCancel: {
            Task { @MainActor [weak self] in self?.stopScript(in: w) }
        }
    }

    /// A script for an app that takes tasks (FR-463d): its result, or once it ran for `limit`, the script
    /// itself, which goes on in the page after the call. Only one that waits for something goes on: a page
    /// that doesn't answer is busy in the script, which is stopped at the call's limit like any other.
    /// With `saves`, what it saves is in the file while it runs (FR-1770).
    func run(
        _ code: String, answer: DialogAnswer = DialogAnswer(), goingOnAfter limit: Duration,
        saves: ScriptSaves? = nil
    ) async throws -> ScriptRun {
        let load = loads
        begin(answer)
        defer { end() }  // also once it goes on: what the page does later is no action of the AI's
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        let shown = commits
        let script = Task { @MainActor in try await running(code, w, load: load, saves: saves) }
        return try await withTaskCancellationHandler {
            // In slices, so that the wait can end early when the relay is about to restart (FR-014c).
            let end = ContinuousClock.now + limit
            while !Task.isCancelled, !WrapUp.asked {
                let slice = min(end - ContinuousClock.now, .milliseconds(500))
                guard slice > .zero else { break }
                if let ended = await Deadline.first(within: slice, { await script.result }) {
                    return .ended(try ended.get())
                }
            }
            if !Task.isCancelled, holding == nil, await RealInput.evaluate(w, "'ok'", within: .seconds(3)) != nil,
                web === w, commits == shown, holding == nil, !Task.isCancelled
            {
                return .goesOn(script, document: shown)
            }
            return .ended(try await script.value)
        } onCancel: {
            script.cancel()  // one still waiting to start doesn't start once the call was given up
            Task { @MainActor [weak self] in self?.stopScript(in: w) }
        }
    }

    /// Ends a script that waits (FR-1078): WebKit can't end one, so the page's address is loaded again, as a
    /// plain visit (a reload could send a form again). Not when the page shows another document by now, or is
    /// about to: the script went with its own.
    func endWaitingScript(document: Int) async {
        guard commits == document, pending == nil, let address = shownAddress else { return }
        do {
            try await navigate { $0.load(URLRequest(url: address)) }
            inputNote(
                "The AI's app stopped a script that waited in this page, so Latchkey loaded the page's address again: what was typed or changed in the page is gone, and its references are new."
            )
        } catch {
            EventLog.shared.record(
                .browser, "Your AI's page \(name) didn't load again after a waiting script was stopped", error: true)
        }
    }

    /// The page being stopped and loaded again after a script without an end: other calls' scripts
    /// wait for it.
    private var stopping: Task<Void, Never>?

    /// FR-463c: the call that ran the AI's script was given up. A page that still answers only waits
    /// for something (a Promise) and is left as it is. One that doesn't is busy in the script, which
    /// WebKit can end only with the page's web process; the address of the page it ran in is then loaded
    /// anew, as a plain visit (reloading could send a form again), outside the call's steps, which take
    /// no action after its limit.
    private func stopScript(in w: WKWebView) {
        guard stopping == nil, web === w, holding == nil else { return }
        let shown = commits
        stopping = CallSteps.$current.withValue(nil) {
            Task { @MainActor [weak self] in await self?.endScript(in: w, shown: shown) }
        }
    }

    /// Calls that wait to load another address: the page isn't loaded again for them.
    private var leaving = 0
    /// The script was ended, and its page's address is on its way (`endScript`).
    private var loadingAgain = false
    /// The load by which it came back.
    private var loadedAgain = 0

    /// Before a call's own load: waits until a script being stopped is ended, so that the load isn't
    /// ended with it; a page only being loaded again is replaced at once.
    private func scriptEnded() async throws {
        guard let stopping, !loadingAgain else { return }
        leaving += 1
        defer { leaving -= 1 }
        await stopping.value
        try Task.checkCancellation()
    }

    /// `shown`: the documents that had come when the call was given up; the script isn't in a later one.
    private func endScript(in w: WKWebView, shown: Int) async {
        defer { stopping = nil }
        guard await RealInput.evaluate(w, "'ok'", within: .seconds(3)) == nil, web === w, holding == nil,
            commits == shown
        else { return }
        let end = Selector(("_killWebContentProcessAndResetState"))
        guard w.responds(to: end) else {
            EventLog.shared.record(
                .browser, "A script without an end couldn't be stopped: this WebKit has no way to", error: true)
            return
        }
        EventLog.shared.record(
            .browser, "Your AI's page \(name) didn't answer after a script was given up; it is loaded again",
            error: true)
        let address = shownAddress
        w.perform(end)
        guard leaving == 0 else { return }
        let stopped = "The page was still busy with a script that didn't end, so Latchkey stopped it"
        loadingAgain = true
        defer { loadingAgain = false }
        do {
            guard let address else { throw SafariBrowser.Failure.failed("The page has no address.") }
            loadedAgain = try await navigate { $0.load(URLRequest(url: address)) }
            inputNote(
                "\(stopped) and loaded the page's address again: what was typed or changed in the page is gone, and its references are new."
            )
        } catch SafariBrowser.Failure.replaced {
            // Another call opened its own address meanwhile.
        } catch {
            inputNote("\(stopped). Its address didn't load again: open it anew.")
            EventLog.shared.record(
                .browser, "Your AI's page \(name) didn't load again after a script was stopped", error: true)
        }
    }

    /// Runs a script that saves, and writes what it saved each second until it ends or its document is gone. A
    /// question of the page ends the wait for its result, but the script goes on once that is answered, so
    /// its saves are followed all the same.
    private func saving(
        _ script: String, _ key: String, into saves: ScriptSaves, _ w: WKWebView,
        _ shown: @escaping @MainActor @Sendable (Any?) -> String
    ) async throws -> String {
        saves.follows = true
        let follow = CallSteps.$current.withValue(nil) {
            Task { @MainActor [weak self] in
                defer { saves.close() }
                while true {
                    var waited = Duration.zero
                    repeat {
                        try? await Task.sleep(for: .milliseconds(100))
                        waited += .milliseconds(100)
                    } while waited < ScriptSaves.every && !saves.ended
                    guard let self, await self.take(key, into: saves, w) else { return }
                }
            }
        }
        do {
            let value = try await evaluate(script, async: true, world: .page, text: shown)
            saves.ended = true
            // A page that doesn't hand over the rest in time keeps no call waiting.
            _ = await Deadline.first(within: .seconds(10)) { await follow.value }
            return value
        } catch {
            if holding == nil {
                saves.ended = true
                _ = await Deadline.first(within: .seconds(10)) { await follow.value }
            }
            throw error
        }
    }

    /// Fetches what a script saved. False once there is nothing more to come.
    private func take(_ key: String, into saves: ScriptSaves, _ w: WKWebView) async -> Bool {
        while web === w {
            if holding != nil { return true }
            let got = try? await evaluate(
                PageScripts.takeSaved(key, have: saves.have, stop: saves.stopped), world: .page,
                text: { $0 as? String ?? "" })
            guard web === w else { return false }  // closed meanwhile, as when the Owner turns this off
            // A dialog came first: what was fetched is still in the page, and is asked for again.
            guard let got else { return holding != nil || !saves.ended }
            if got.isEmpty { return false }  // its document is gone
            guard let taken = ScriptSaves.taken(got) else {
                saves.stop("the page didn't hand over all of it")
                return false
            }
            saves.write(taken)
            if taken.more, !taken.lines.isEmpty { continue }
            if taken.over {
                _ = try? await evaluate(PageScripts.forgetSaved(key), world: .page, text: { _ in "" })
                return false
            }
            return true
        }
        return false
    }

    /// Whether the page asked its own site for something since then that has no answer WebKit told of (FR-1772).
    /// Asked right after a script's end: WebKit tells of a request some milliseconds after the page sent it,
    /// so often after the script's result, and this looks for a moment: a short one, and in the same document
    /// only, since what the page asks for later isn't the script's.
    func waits(since: ContinuousClock.Instant) async -> Bool {
        let end = ContinuousClock.now + .milliseconds(20)
        let shown = commits
        while shown == commits, let host = web?.url?.host() {
            if record.requests.waits(for: host, since: since) { return true }
            guard ContinuousClock.now < end, (try? await Task.sleep(for: .milliseconds(5))) != nil else { return false }
        }
        return false
    }

    private func running(_ code: String, _ w: WKWebView, load: Int, saves: ScriptSaves? = nil) async throws -> String {
        let before = w.url?.absoluteString
        do {
            let shown: @MainActor @Sendable (Any?) -> String = { value in
                if let s = value as? String { return s }
                if let v = value, JSONSerialization.isValidJSONObject(v),
                    let data = try? JSONSerialization.data(withJSONObject: v)
                {
                    return String(decoding: data, as: UTF8.self)
                }
                return value.map { "\($0)" } ?? "undefined"
            }
            if let saves {
                let body = PageScripts.asyncBodies(code).first ?? code
                let key = "latchkey" + UUID().uuidString.replacing("-", with: "")
                return try await CallSteps.step("the AI's script", acts: true) {
                    try await saving(PageScripts.savingFunction(body, key: key), key, into: saves, w, shown)
                }
            }
            if !PageScripts.usesAwait(code), !PageScripts.returnsOutsideFunction(code) {
                // FR-463a: all of Claude's code in one run, in the page as it is, so its variables
                // stay the page's and no line of it can run in another page; its last value, which
                // may be a Promise, is kept in the page, and the second script only waits for it.
                if let parts = PageScripts.promiseLast(code) {
                    let key = "latchkey" + UUID().uuidString.replacing("-", with: "")
                    return try await CallSteps.step("the AI's script", acts: true) {
                        _ = try await evaluate(PageScripts.keepingLast(parts, key: key), world: .page, text: shown)
                        return try await evaluate(PageScripts.keptValue(key), async: true, world: .page, text: shown)
                    }
                }
                // Given to WebKit as it is: a page's Content Security Policy forbids the eval that
                // Safari's wrapper uses (seen live on GitHub), but not a script the app itself runs.
                return try await CallSteps.step("the AI's script", acts: true) {
                    try await evaluate(code, world: .page, text: shown)
                }
            }
            // One body, chosen by the syntax check, run once (security review 2026-11-23: a page
            // could throw a SyntaxError from its own code and have Claude's run again).
            let body = PageScripts.asyncBodies(code).first ?? code
            return try await CallSteps.step("the AI's script", acts: true) {
                try await evaluate(PageScripts.asyncFunction(body), async: true, world: .page, text: shown)
            }
        } catch let f as SafariBrowser.Failure {
            throw f
        } catch {
            // A script that sends the page elsewhere ends with the page it ran in (seen live).
            await settle(from: before)
            try check(load, acted: true)
            if let now = w.url?.absoluteString, now != before { return "The page went to \(now)." }
            if (error as? WKError)?.code == .javaScriptResultTypeIsUnsupported {
                throw SafariBrowser.Failure.failed(
                    "The script ran, but its last value can't be shown as text (a page element, a function or a Promise). Don't run it again for that: read what you need with another script. A Promise's value comes with await."
                )
            }
            throw SafariBrowser.Failure.failed("Error: \(PageScripts.failure(error))")
        }
    }

    /// One of the action scripts of 2026-11-04 (`PageActions.swift`), as in Safari: what it did,
    /// and the page after it. `mayNavigate`: Claude's own action, which may open a page (as a
    /// click), so the answer waits for it.
    private func act(
        _ code: String, ref: String, mayNavigate: Bool, answer: DialogAnswer, world: WKContentWorld = RealInput.world
    ) async throws
        -> (detail: String, page: PageScripts.Page)
    {
        try await turn(nil) {
            try await acting(code, ref: ref, mayNavigate: mayNavigate, answer: answer, world: world)
        }
    }

    private func acting(
        _ code: String, ref: String, mayNavigate: Bool, answer: DialogAnswer, world: WKContentWorld
    ) async throws -> (detail: String, page: PageScripts.Page) {
        begin(answer)
        defer { end() }
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        let before = w.url?.absoluteString
        try touch()
        let detail = try SafariBrowser.detail(
            try await CallSteps.step("action script", acts: true) { try await script(code, world: world) }, ref: ref)
        if mayNavigate { await settle(from: before) }
        return (detail, try await page(offset: 0))
    }

    /// A sign-in script (spec 013, `SignInScripts.swift`), in Latchkey's own world: what it
    /// answered, the page after it, and the page's address as WebKit has it (never as the page's
    /// script says).
    func signInScript(_ code: String, navigates: Bool) async throws
        -> (detail: String, page: PageScripts.Page, address: String)
    {
        let r = try await act(code, ref: "", mayNavigate: navigates, answer: DialogAnswer(), world: Self.signInWorld)
        return (r.detail, r.page, web?.url?.absoluteString ?? "")
    }

    /// FR-481: real keys, in the field Claude names (clicked) or a button or link it names (the
    /// focus moved there as Tab would), else where the focus is. Answers the keys pressed (JSON)
    /// and the page.
    func press(_ keys: [PageScripts.Key], ref: String?, answer: DialogAnswer = DialogAnswer()) async throws
        -> (detail: String, page: PageScripts.Page)
    {
        try await turn(nil) { try await pressing(keys, ref: ref, answer: answer) }
    }

    /// Tests only: called between the last check of where the focus is and the press of a key.
    var beforeKey: (@MainActor (WKWebView, String) async -> Void)?

    private func pressing(_ keys: [PageScripts.Key], ref: String?, answer: DialogAnswer) async throws
        -> (detail: String, page: PageScripts.Page)
    {
        begin(answer)
        defer { end() }
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        let before = w.url?.absoluteString
        var strokes: [(PageScripts.Key, RealInput.Stroke)] = []
        for k in keys {
            let name = Self.keyName(k)
            // They would use the Owner's clipboard (Constitution IV).
            if k.meta || k.ctrl, ["c", "x", "v"].contains(k.key.lowercased()) {
                throw SafariBrowser.Failure.failed(
                    "\(name) isn't pressed: copy, cut and paste would use the owner's clipboard. Type the text with type instead."
                )
            }
            // Any other Command shortcut the page doesn't take could reach Latchkey's own menu
            // (security review 2026-11-25: Cmd+Q would quit it).
            guard RealInput.allowedCommand(k) else {
                throw SafariBrowser.Failure.failed(
                    "\(name) isn't pressed: of the Command shortcuts, only cmd+a, cmd+z, cmd+shift+z, and Command with an arrow or Backspace are."
                )
            }
            guard let s = RealInput.stroke(for: k) else {
                throw SafariBrowser.Failure.failed("\(name) isn't a key of a keyboard Latchkey can press.")
            }
            strokes.append((k, s))
        }
        var did: [String] = []
        try await active(keys: true) {
            var frameTarget: FrameTarget?
            if let ref, OtherFrames.frameNumber(ref) != nil {
                frameTarget = try await self.focusFrameElement(ref, w, nothing: "No key was pressed")
            } else if let ref {
                let at = try await self.spot(ref)
                try await self.focusField(ref, at, w)
            }
            let until = ContinuousClock.now + .seconds(20)
            @MainActor func press() async throws {
                for (k, s) in strokes {
                    let pressedBefore = did.isEmpty ? "" : " Pressed before: \(did.joined(separator: ", "))."
                    if frameTarget != nil, ContinuousClock.now > until {
                        throw SafariBrowser.Failure.failed(
                            "\(Self.keyName(k)) isn't pressed: the keys ran out of their 20 seconds (the frame was slow to answer)."
                                + pressedBefore)
                    }
                    if let t = frameTarget, let ref {
                        // Keys for a control of another site's frame go only while that
                        // frame, and that control in it, has the focus: asked before every key.
                        if let lost = await self.frameFocusLost(ref, t, w) {
                            throw SafariBrowser.Failure.failed(
                                "\(Self.keyName(k)) isn't pressed: the focus isn't on \(ref) in \(t.host)'s frame (\(lost))."
                                    + pressedBefore)
                        }
                    } else if let site = await OtherFrames.focusedFrame(of: w) {
                        // FR-498: no key goes into another site's frame Claude didn't name (a click
                        // there leaves the focus in it; Tab, or the page's own script on a key, can
                        // move it there): asked before every key. Keys come a few at a time, so this
                        // costs little.
                        throw SafariBrowser.Failure.failed(
                            "\(Self.keyName(k)) isn't pressed: the focus is in another site's frame (\(site)), where Latchkey presses keys only for a control you name (key with its reference, like f1e2). Click a field of the page first, or name the frame's control."
                                + pressedBefore
                        )
                    }
                    // FR-484: a one-line list's menu would hold Latchkey up until answered.
                    let opensMenu = ["ArrowUp", "ArrowDown", " ", "Enter"].contains(k.key)
                    let focused: String? =
                        if let t = frameTarget {
                            try? await self.inFrame(RealInput.focused, t.frame, within: .seconds(2))
                        } else {
                            await RealInput.evaluate(w, RealInput.focused)
                        }
                    // In another site's frame, a frame that doesn't say counts as a list (fails
                    // closed), and the focus is checked again right before the key (security review
                    // 2026-11-29: the frame could move it during the question).
                    if let t = frameTarget, let ref {
                        if opensMenu, focused == nil {
                            throw SafariBrowser.Failure.failed(
                                "\(Self.keyName(k)) isn't pressed: \(t.host)'s frame didn't say in time what has the focus, and the key could open a list's menu."
                                    + pressedBefore)
                        }
                        if let lost = await self.frameFocusLost(ref, t, w) {
                            throw SafariBrowser.Failure.failed(
                                "\(Self.keyName(k)) isn't pressed: the focus isn't on \(ref) in \(t.host)'s frame (\(lost))."
                                    + pressedBefore)
                        }
                    }
                    if opensMenu, focused == "select" {
                        throw SafariBrowser.Failure.failed(
                            "\(Self.keyName(k)) isn't pressed in a list or a colour or date field: it would open its menu or picker. Choose with select, or type the value with type."
                        )
                    }
                    try touch()
                    await self.beforeKey?(w, Self.keyName(k))
                    await RealInput.press(s, in: w)
                    try notStrayed(w, "\(Self.keyName(k)) didn't reach the page", after: pressedBefore)
                    try reached(w, Self.keyName(k), before: "", after: pressedBefore)
                    // Cmd+A selects all, as the Edit menu does, unless the page took the key.
                    if k.meta, k.key.lowercased() == "a", !(await RealInput.lastKeyTaken(w)) {
                        _ = NSApp.sendAction(#selector(NSText.selectAll(_:)), to: w, from: nil)
                    }
                    did.append(Self.keyName(k))
                }
            }
            if let t = frameTarget { try await self.keys(for: t.frame, press) } else { try await press() }
        }
        await settle(from: before)
        let focus = await RealInput.evaluate(w, RealInput.focused, within: .seconds(10))
        let line =
            "pressed " + did.joined(separator: ", ")
            + (focus == nil
                ? "; the page didn't say in time where the focus is"
                : focus == "" ? "; nothing on the page has the focus" : "; the focus is on \(focus ?? "")")
        let data = (try? JSONEncoder().encode([line])) ?? Data("[]".utf8)
        return (String(decoding: data, as: UTF8.self), try await page(offset: 0))
    }

    /// The page didn't take the typed keys in time (FR-485): what was typed, and that nothing
    /// more was.
    static func notTaken(_ typed: Int, of all: Int, submit: Bool) -> String {
        "The page didn't take the keys in time (it may be busy, or the field didn't accept a character): "
            + "\(typed) of \(all) characters were typed, and "
            + (submit ? "nothing more was typed and Enter wasn't pressed." : "nothing more was typed.")
            + " Read the page to see what the field holds before typing again."
    }

    static func keyName(_ k: PageScripts.Key) -> String {
        (k.meta ? "cmd+" : "") + (k.ctrl ? "ctrl+" : "") + (k.alt ? "alt+" : "") + (k.shift ? "shift+" : "")
            + (k.key == " " ? "Space" : k.key)
    }

    /// FR-482: the view's own pointer moves onto the element; answers how many more things show.
    func hover(_ ref: String) async throws -> (detail: String, page: PageScripts.Page) {
        try await turn(nil) { try await hovering(ref) }
    }

    private func hovering(_ ref: String) async throws -> (detail: String, page: PageScripts.Page) {
        begin(DialogAnswer())
        defer { end() }
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        let shown =
            "(function () { var n = 0; document.querySelectorAll('body *').forEach(function (x) { if (x.getClientRects().length) n++; }); return String(n); })()"
        let before = Int(await RealInput.evaluate(w, shown) ?? "") ?? 0
        try await active {
            if OtherFrames.frameNumber(ref) != nil {
                _ = try await self.pointAtFrameElement(ref, w)
                try? await Task.sleep(for: .milliseconds(100))
                return
            }
            let at = try await self.spot(ref)
            if at.hidden == true { throw SafariBrowser.Failure.failed(Self.notShown(ref, at)) }
            guard let x = at.x, let y = at.y else {
                throw SafariBrowser.Failure.failed("The page didn't answer as expected.")
            }
            try touch()
            await RealInput.move(to: RealInput.windowPoint(x, y, in: w), in: w)
            try? await Task.sleep(for: .milliseconds(100))
        }
        let after = Int(await RealInput.evaluate(w, shown) ?? "") ?? 0
        return (String(max(after - before, 0)), try await page(offset: 0))
    }

    /// Spec 013 FR-1377: logins_fill's typing, as a keyboard's. The sign-in world checks the
    /// field as `fillField` does and names the fields to type into; each gets a real click, and
    /// before every character the focus is checked to be still on it (or, for a code, on the
    /// page's next code box after it), else typing stops. The secret goes only as key events to
    /// this page's view, and is never logged. Answers what `fillField` answers (JSON), and
    /// `{ step: "covered", is }` when something is drawn over the field.
    /// `framesHost`: for a field of a frame the page's reading can't reach, the scheme and host to
    /// type on given the origins from that frame up to the page (`PageScripts.fillHost(_:frames:)`),
    /// nil when the saved sign-in doesn't fill there.
    func fillReal(
        ref: String, kind: String, value: String, host: String,
        framesHost: ([(scheme: String, host: String)]) -> (scheme: String, host: String)? = { _ in nil }
    ) async throws -> String {
        // Spec 013 DL-316: never into another site's frame; a frame of the same site is
        // `fillRealInFrame`'s.
        if OtherFrames.frameNumber(ref) != nil {
            return try await fillRealInFrame(ref: ref, kind: kind, value: value, framesHost: framesHost)
        }
        let load = loads
        begin(DialogAnswer())
        defer { end() }
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        struct Plan: Decodable {
            struct Field: Decodable {
                var ref: String
                var count: Int
            }
            var step: String
            var fields: [Field]?
            var follow: Bool?
            var ref: String?
        }
        func run(_ code: String) async throws -> Plan? {
            let text = try SafariBrowser.detail(try await bounded(code, world: Self.signInWorld), ref: ref)
            return try? JSONDecoder().decode(Plan.self, from: Data(text.utf8))
        }
        let unheld = #"{"step":"unheld"}"#
        // This fill's own token, stamped on the fields it checked (`markField`).
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let planText = try SafariBrowser.detail(
            try await bounded(
                PageScripts.fillPlan(ref: ref, kind: kind, length: value.count, host: host, token: token),
                world: Self.signInWorld),
            ref: ref)
        // Past it nothing more is typed, and what was typed is emptied.
        let until = Self.typingEnd()
        // The slowest of each, said when the time ran out: a page that answers once a second
        // (2026-12-26) and one that takes keys slowly need different fixes. Times only.
        var slowestCheck = Duration.zero
        var slowestKey = Duration.zero
        guard let plan = try? JSONDecoder().decode(Plan.self, from: Data(planText.utf8)) else { return unheld }
        guard plan.step == "plan", let fields = plan.fields, !fields.isEmpty else { return planText }
        let follow = plan.follow == true
        let chars = Array(value)
        var covered: String?
        // Why the typing stopped, said in the answer (decided 2026-11-25: "if you can't see the
        // issue you're missing instrumentation"). Steps, references and hosts only, never a
        // character typed.
        var why = ""
        var typedCount = 0
        // What has the focus, never in the page's own words (`RealInput.focused`). Nothing derived from the
        // secret (no counts) goes into the answer.
        func focusSaid() async -> String {
            guard let f = await RealInput.evaluate(w, RealInput.focused) else { return "unknown" }
            return f.isEmpty ? "nothing" : f
        }
        func safe(_ r: String) -> String {
            r.range(of: #"^(e[0-9]{1,5}|lkf[a-z0-9]{1,10})$"#, options: .regularExpression) != nil ? r : "the field"
        }
        func when(_ n: Int) -> String { n == 0 ? "before the first character" : "partway through" }
        let typed: Bool = try await active(keys: true) {
            var from = 0
            for f in fields {
                let part = chars[min(from, chars.count)..<min(from + f.count, chars.count)]
                from += f.count
                let at = try await self.spot(f.ref)
                // Drawn over: the click would land on something else, which must never get a
                // secret.
                if let c = at.covered {
                    covered = c
                    return false
                }
                guard at.refuse == nil, at.hidden != true, let x = at.x, let y = at.y else {
                    why =
                        "\(safe(f.ref)) couldn't be clicked (\(at.refuse ?? (at.hidden == true ? "it doesn't show" : "no place")))"
                    return false
                }
                guard loads == load else {
                    why = "another call loaded its own address in this page \(when(typedCount))"
                    return false
                }
                await RealInput.click(at: RealInput.windowPoint(x, y, in: w), in: w)
                var current = f.ref
                let mark = try await self.bounded(RealInput.markField(current, token: token), world: RealInput.world)
                guard mark == "ok" else {
                    let said =
                        [
                            "several": "another element carries this fill's mark",
                            "notfocused": "it doesn't have the focus",
                            "missing": "it is gone",
                        ][mark] ?? "it couldn't be marked"
                    why = "after the click on \(safe(current)), \(said) (the focus is on \(await focusSaid()))"
                    return false
                }
                let first = try await run(PageScripts.fillFocus(ref: current, kind: kind, host: host, follow: false))
                guard first?.step == "same" else {
                    why = "after the click on \(safe(current)), the focus is on \(await focusSaid()), not on it"
                    return false
                }
                if at.filled == true, let back = RealInput.stroke(for: try PageScripts.Key("Backspace")) {
                    _ = NSApp.sendAction(#selector(NSText.selectAll(_:)), to: w, from: nil)
                    await RealInput.press(back, in: w)
                    guard RealInput.arrived(w) else {
                        why = "Backspace, to empty \(safe(current)), didn't reach the page"
                        return false
                    }
                }
                for ch in part {
                    guard loads == load else {
                        why = "another call loaded its own address in this page \(when(typedCount))"
                        return false
                    }
                    if Task.isCancelled || ContinuousClock.now > until {
                        why =
                            "the call's time for typing ran out \(when(typedCount)) (slowest answer of the page \(CallSteps.seconds(slowestCheck)), slowest key \(CallSteps.seconds(slowestKey)), Low Power Mode \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off"))"
                        return false
                    }
                    // The focus is checked before every character: a page that moved it elsewhere
                    // gets nothing more (FR-1377); a code may go on in the page's next code box,
                    // checked to be one (FR-1372).
                    let asked = ContinuousClock.now
                    let now = try await run(
                        PageScripts.fillFocus(ref: current, kind: kind, host: host, follow: follow, token: token))
                    slowestCheck = max(slowestCheck, ContinuousClock.now - asked)
                    let pressed = ContinuousClock.now
                    if now?.step == "next", let next = now?.ref {
                        current = next
                        let nextMark = try await self.bounded(
                            RealInput.markField(current, token: token), world: RealInput.world)
                        guard nextMark == "ok" else {
                            why = "the page's next code box \(safe(current)) couldn't be marked"
                            return false
                        }
                    } else if now?.step != "same" {
                        why = "\(when(typedCount)), the focus moved to \(await focusSaid())"
                        return false
                    }
                    // A new line or a tab in a secret is text, never Enter or Tab (it would send
                    // the form, or move the focus, before the press).
                    if !"\n\r\t".contains(ch), let k = RealInput.stroke(for: ch) {
                        // A key the page didn't take in time stops the typing.
                        guard await RealInput.press(k, in: w) else {
                            why =
                                RealInput.strayed(w)
                                ? "another site's frame took the focus (it got none of it), \(when(typedCount))"
                                : "the page didn't take a key within \(RealInput.stepLimit.components.seconds) s, \(when(typedCount))"
                            return false
                        }
                    } else if !(await RealInput.insert(String(ch), in: w)) {
                        // Out of order otherwise ("Céaf"): the typing stops and is emptied.
                        why = "the page didn't take the keys before a character typed as text, \(when(typedCount))"
                        return false
                    }
                    // And after it: the character went into this field, on the saved site, still
                    // of the kind it was checked for, as WebKit and the input world told it; else
                    // nothing more goes (the page moved the focus while the key was on its way;
                    // security review 2026-11-25).
                    slowestKey = max(slowestKey, ContinuousClock.now - pressed)
                    let went = await RealInput.lastTarget(w)
                    guard went?.ref == "field", went?.host == host, kind != "password" || went?.type == "password"
                    else {
                        // Where it went, in Latchkey's words only (the host check is WebKit's).
                        let place =
                            went.map { t in
                                (t.ref == "field" ? "into the field" : "into another element")
                                    + (t.host == host ? "" : " in a frame of another site")
                                    + (kind == "password" && t.type != "password" ? " that isn't a password field" : "")
                            } ?? "where Latchkey wasn't told"
                        why = "a character went \(place), \(when(typedCount))"
                        return false
                    }
                    typedCount += 1
                }
            }
            return true
        }
        if let covered {
            let data = (try? JSONEncoder().encode(["step": "covered", "is": covered])) ?? Data(unheld.utf8)
            return String(decoding: data, as: UTF8.self)
        }
        guard typed else {
            let data = (try? JSONEncoder().encode(["step": "unheld", "why": why])) ?? Data(unheld.utf8)
            return String(decoding: data, as: UTF8.self)
        }
        let refs = fields.map(\.ref)
        let held = try await bounded(
            PageScripts.fillHeld(refs: refs, value: value, host: host), world: Self.signInWorld)
        let heldText = try SafariBrowser.detail(held, ref: ref)
        if heldText.contains("\"filled\"") || refs.count < 2 { return heldText }
        // Code boxes that didn't take the code key by key: pasted whole into the first.
        return try SafariBrowser.detail(
            try await bounded(PageScripts.fillPaste(refs: refs, value: value, host: host), world: Self.signInWorld),
            ref: ref)
    }

    /// Spec 013 FR-1379: a saved sign-in typed into a field of a frame of the saved
    /// site that the page's reading can't reach (another origin of the same site, like
    /// login.example.com in www.example.com). The frame and every frame between it and the page
    /// must be https on the sign-in's site, as WebKit names their origins (never the page's word);
    /// else nothing is typed (`othersite`). Then as `fillReal`, every step in that frame: the
    /// field is named for the sign-in scripts there (its reference written on it, as on the page:
    /// the frame is the saved site's own), the sign-in scripts check it there with the frame's
    /// scheme and host, each field gets FR-497's verified click, and before every character WebKit
    /// must say that very frame has the focus (the frame's own focus stays on the field when the
    /// page takes it) and the frame's focus must be on the field; after it, the character must
    /// have gone into that field on that host. The frame is emptied with the page (`clearSignIn`).
    private func fillRealInFrame(
        ref: String, kind: String, value: String,
        framesHost: ([(scheme: String, host: String)]) -> (scheme: String, host: String)?
    ) async throws -> String {
        let load = loads
        begin(DialogAnswer())
        defer { end() }
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        guard file == nil, pageScripts, let number = OtherFrames.frameNumber(ref) else {
            throw SafariBrowser.Failure.elementMissing(ref)
        }
        guard let frames = await OtherFrames.tree(of: w) else {
            throw SafariBrowser.Failure.failed(
                "WebKit didn't say which frames the page has in time; nothing was typed.")
        }
        guard let id = frameNumbers.first(where: { $0.value == number })?.key,
            let i = frames.firstIndex(where: { $0.id == id }), i > 0
        else { throw SafariBrowser.Failure.elementMissing(ref) }
        // The frame, every frame around it, and the page itself (security review 2026-11-29: the
        // page may have gone to another site since the call read its address).
        var chain: [(scheme: String, host: String)] = []
        var at: Int? = i
        while let j = at {
            let o = frames[j].info.securityOrigin
            chain.append((o.protocol.lowercased(), o.host.lowercased()))
            at = frames[j].parent
        }
        let pageAddress = w.url?.absoluteString
        let frameHost = frames[i].info.securityOrigin.host.lowercased()
        guard let (scheme, host) = framesHost(chain), Self.secureScheme(scheme) else {
            EventLog.shared.record(
                .browser,
                "A saved sign-in wasn't typed into a frame of \(frameHost): it, or a frame around it, isn't https on the saved site"
            )
            return #"{"step":"othersite"}"#
        }
        let frame = frames[i].info
        struct Plan: Decodable {
            struct Field: Decodable {
                var ref: String
                var count: Int
            }
            var step: String
            var fields: [Field]?
            var follow: Bool?
            var ref: String?
        }
        func signIn(_ code: String) async throws -> String {
            try SafariBrowser.detail(try await inFrame(code, frame, world: Self.signInWorld), ref: ref)
        }
        func run(_ code: String) async throws -> Plan? {
            try? JSONDecoder().decode(Plan.self, from: Data(try await signIn(code).utf8))
        }
        let unheld = #"{"step":"unheld"}"#
        let named = try await inFrame(OtherFrames.nameField(ref), frame)
        guard named == "ok" else {
            if named == "missing" { throw SafariBrowser.Failure.elementMissing(ref) }
            return #"{"step":"unheld","why":"another element of the frame carries the field's reference"}"#
        }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let planText = try await signIn(
            PageScripts.fillPlan(ref: ref, kind: kind, length: value.count, host: host, token: token, scheme: scheme))
        let until = Self.typingEnd()
        guard let plan = try? JSONDecoder().decode(Plan.self, from: Data(planText.utf8)) else { return unheld }
        guard plan.step == "plan", let fields = plan.fields, !fields.isEmpty else { return planText }
        // From here the frame may hold what is typed: emptied with the page (FR-1311).
        signInFrames[id] = host
        let follow = plan.follow == true
        let chars = Array(value)
        var covered: String?
        var why = ""
        var typedCount = 0
        func safe(_ r: String) -> String {
            r.range(of: #"^(f[0-9]{1,4}e[0-9]{1,5}|e[0-9]{1,5}|lkf[a-z0-9]{1,10})$"#, options: .regularExpression)
                != nil
                ? r : "the field"
        }
        func when(_ n: Int) -> String { n == 0 ? "before the first character" : "partway through" }
        func mark(_ r: String) async throws -> String {
            try await inFrame(RealInput.markField(r, token: token), frame, world: RealInput.world)
        }
        let typed: Bool = try await active(keys: true) {
            try await self.keys(for: frame) {
                var from = 0
                for f in fields {
                    let part = chars[min(from, chars.count)..<min(from + f.count, chars.count)]
                    from += f.count
                    // The 20 s cover each field's set-up too (Constitution II).
                    guard ContinuousClock.now < until else {
                        why = "the call's time for typing ran out \(when(typedCount))"
                        return false
                    }
                    // The field in the frames world's own list, for the verified click (FR-497): the
                    // one element with that reference and this fill's token.
                    guard try await self.inFrame(OtherFrames.adopt(f.ref, token: token), frame) == "ok" else {
                        why = "\(safe(f.ref)) couldn't be found alone in \(host)'s frame"
                        return false
                    }
                    let probe = try await self.frameSpot(f.ref, frameOf: ref)
                    // Drawn over: the click would land on something else, which must never get a secret.
                    if let c = probe.at.covered {
                        covered = c
                        return false
                    }
                    guard loads == load else {
                        why = "another call loaded its own address in this page \(when(typedCount))"
                        return false
                    }
                    let t = try await self.clickFrameElement(f.ref, w, frameOf: ref)
                    var current = f.ref
                    let marked = try await mark(current)
                    guard marked == "ok" else {
                        let said =
                            [
                                "several": "another element carries this fill's mark",
                                "notfocused": "it doesn't have the focus",
                            ][
                                marked] ?? "it is gone"
                        why = "after the click on \(safe(current)), it couldn't be marked (\(said))"
                        return false
                    }
                    let first = try await run(
                        PageScripts.fillFocus(ref: current, kind: kind, host: host, follow: false, scheme: scheme))
                    guard first?.step == "same" else {
                        why = "after the click on \(safe(current)), the focus isn't on it"
                        return false
                    }
                    if t.at.filled == true, let back = RealInput.stroke(for: try PageScripts.Key("Backspace")) {
                        _ = NSApp.sendAction(#selector(NSText.selectAll(_:)), to: w, from: nil)
                        await RealInput.press(back, in: w)
                        guard RealInput.arrived(w) else {
                            why = "Backspace, to empty \(safe(current)), didn't reach \(host)'s frame"
                            return false
                        }
                    }
                    for ch in part {
                        guard loads == load else {
                            why = "another call loaded its own address in this page \(when(typedCount))"
                            return false
                        }
                        if Task.isCancelled || ContinuousClock.now > until {
                            why = "the call's time for typing ran out \(when(typedCount))"
                            return false
                        }
                        // The page is still where it was, by WebKit's own address.
                        guard w.url?.absoluteString == pageAddress else {
                            why = "\(when(typedCount)), the page went to another address"
                            return false
                        }
                        // WebKit's own word, in Latchkey's world of this very frame, that it has the
                        // page's focus (the frame's activeElement stays on the field when the page
                        // takes it); asked of the frame, not the frame tree, which a busy Mac answers
                        // late.
                        guard try await self.inFrame(OtherFrames.hasPageFocus, frame, within: .seconds(5)) == "yes"
                        else {
                            why = "\(when(typedCount)), the focus left \(host)'s frame"
                            return false
                        }
                        let now = try await run(
                            PageScripts.fillFocus(
                                ref: current, kind: kind, host: host, follow: follow, token: token, scheme: scheme))
                        if now?.step == "next", let next = now?.ref {
                            current = next
                            guard try await mark(current) == "ok" else {
                                why = "the page's next code box \(safe(current)) couldn't be marked"
                                return false
                            }
                        } else if now?.step != "same" {
                            why = "\(when(typedCount)), the focus moved off the field in \(host)'s frame"
                            return false
                        }
                        if !"\n\r\t".contains(ch), let k = RealInput.stroke(for: ch) {
                            guard await RealInput.press(k, in: w) else {
                                why =
                                    RealInput.strayed(w)
                                    ? "another frame took the focus (it got none of it), \(when(typedCount))"
                                    : "the page didn't take a key within \(RealInput.stepLimit.components.seconds) s, \(when(typedCount))"
                                return false
                            }
                        } else if !(await RealInput.insert(String(ch), in: w)) {
                            why = "the page didn't take the keys before a character typed as text, \(when(typedCount))"
                            return false
                        }
                        let went = await RealInput.lastTarget(w)
                        guard went?.ref == "field", went?.host == host, kind != "password" || went?.type == "password"
                        else {
                            let place =
                                went.map { t in
                                    (t.ref == "field" ? "into the field" : "into another element")
                                        + (t.host == host ? "" : " outside \(host)'s frame")
                                        + (kind == "password" && t.type != "password"
                                            ? " that isn't a password field" : "")
                                } ?? "where Latchkey wasn't told"
                            why = "a character went \(place), \(when(typedCount))"
                            return false
                        }
                        typedCount += 1
                    }
                }
                return true
            }
        }
        if let covered {
            let data = (try? JSONEncoder().encode(["step": "covered", "is": covered])) ?? Data(unheld.utf8)
            return String(decoding: data, as: UTF8.self)
        }
        guard typed else {
            let data = (try? JSONEncoder().encode(["step": "unheld", "why": why])) ?? Data(unheld.utf8)
            return String(decoding: data, as: UTF8.self)
        }
        let refs = fields.map(\.ref)
        let heldText = try await signIn(PageScripts.fillHeld(refs: refs, value: value, host: host, scheme: scheme))
        if heldText.contains("\"filled\"") || refs.count < 2 { return heldText }
        return try await signIn(PageScripts.fillPaste(refs: refs, value: value, host: host, scheme: scheme))
    }

    /// The frames (by WebKit's lasting number) a sign-in typed into this page, with the host it
    /// typed on: emptied with it.
    private var signInFrames: [UInt64: String] = [:]

    /// Only https for a saved sign-in in a release build; tests of the frame path, which have no
    /// https server, give the local server's scheme in a debug build (security review 2026-11-29).
    static func secureScheme(_ scheme: String) -> Bool {
        #if DEBUG
            return scheme == "https:" || scheme == "http:"
        #else
            return scheme == "https:"
        #endif
    }

    /// When a sign-in's typing ends: 18 s from the call's start, however late in the call it began,
    /// so emptying the field and reading the page still fit in the tool's 30 s (Constitution II).
    static func typingEnd() -> ContinuousClock.Instant {
        .now + max(.zero, .seconds(18) - (CallSteps.current?.elapsed ?? .zero))
    }

    /// Empties what logins_fill typed (`PageScripts.clearSignIn`, FR-1311): in every frame of
    /// the page it typed into that is still there on the host it typed on, then in
    /// the page, as `signInScript` answers. Throws when such a frame didn't say it was emptied
    /// (security review 2026-11-29: the answer said "emptied" while the frame held the password);
    /// a frame gone, or now on another host, has no field of the sign-in's left.
    func clearSignIn(_ code: String = PageScripts.clearSignIn) async throws -> (
        detail: String, page: PageScripts.Page, address: String
    ) {
        if !signInFrames.isEmpty {
            guard let w = web, let frames = await OtherFrames.tree(of: w, within: .seconds(4)) else {
                throw SafariBrowser.Failure.failed("WebKit didn't say in time which frames the page has.")
            }
            var unsure = false
            for f in frames.dropFirst() {
                guard let typedOn = signInFrames[f.id] else { continue }
                if f.info.securityOrigin.host.lowercased() != typedOn {
                    signInFrames[f.id] = nil
                    continue
                }
                let said = try? await inFrame(
                    code, f.info, within: .seconds(3), world: Self.signInWorld)
                if said?.hasPrefix("ok") == true { signInFrames[f.id] = nil } else { unsure = true }
            }
            let present = Set(frames.map(\.id))
            signInFrames = signInFrames.filter { present.contains($0.key) }
            if unsure {
                _ = try? await signInScript(code, navigates: false)
                throw SafariBrowser.Failure.failed("A frame the sign-in typed into didn't say it was emptied.")
            }
        }
        return try await signInScript(code, navigates: false)
    }

    /// Whether a reference of another site's frame names a control that is there now (a sign-in's
    /// press, checked before anything is typed).
    func hasFrameControl(_ ref: String) async -> Bool {
        guard let f = try? await otherFrame(ref) else { return false }
        return (try? await inFrame(OtherFrames.exists(ref), f)) == "ok"
    }

    // MARK: the real mouse and keyboard (FR-478 to FR-485)

    /// How long the page counts as focused before Claude's first event of a call (FR-483a): as
    /// long as Firefox's guard against clicks on a window that just came forward.
    static let focusLead: Duration = .seconds(1)

    /// A call types or presses keys in the page (`active`).
    private var typingNow = false

    /// Runs `work` with the page counted as the focused front window (FR-483), and after it, as a
    /// window behind another app's again, whatever happened.
    /// FR-492: the focus lead and the real input are steps of the call; the input may carry out
    /// Claude's action (a click, keys, typing, a pointer move).
    /// `keys`: it types or presses keys. One such action at a time in a page: two would mix their keys,
    /// and one's frame could take the other's (FR-498).
    private func active<T>(keys: Bool = false, _ work: () async throws -> T) async throws -> T {
        try notHeld()
        if keys {
            guard !typingNow else {
                throw SafariBrowser.Failure.failed(
                    "Nothing was done: another call is typing in this page. Wait for its answer first.")
            }
            typingNow = true
        }
        defer { if keys { typingNow = false } }
        let window = holderWindow as? HolderWindow
        let clipboard = NSPasteboard.general.changeCount
        // Focused first, and for at least focusLead before Claude's first event (FR-483a): a
        // person's window has been in front for a while when they click, and a sign-in page
        // refused a click that came a few tens of milliseconds after the focus ("Too soon",
        // problem report 2026-11-27). The window still never becomes key for macOS (HolderWindow).
        let clock = ContinuousClock()
        let focused = clock.now
        window?.active = true
        if let w = web {
            // Key-ups still on their way from an earlier action are taken first, so they don't
            // count for this one (third review 2026-11-25).
            await RealInput.settle(w, within: .seconds(1))
        }
        await pauseMedia()
        let lead = Self.focusLead - (clock.now - focused)
        if lead > .zero { await CallSteps.step("focus lead") { try? await Task.sleep(for: lead) } }
        // After the lead: media a page started when it got the focus is paused again, and this
        // action's keys are counted from here (security review 2026-11-27).
        await pauseMedia()
        if let w = web { RealInput.begin(w) }
        defer {
            // An action that began before another call's hold leaves the page its focus.
            if !buttonHeld { window?.active = false }
            if NSPasteboard.general.changeCount != clipboard {
                inputNote(
                    "The owner's clipboard changed while Latchkey acted in the page (the page may have copied something)."
                )
            }
        }
        defer {
            // No sound from Claude's pages: a real click lets a page start playing (security
            // review 2026-11-25; Constitution IV). Paused before and after every action, also one
            // that failed.
            Task { @MainActor [weak self] in await self?.pauseMedia() }
        }
        return try await CallSteps.step("real mouse and keys", acts: true) { try await work() }
    }

    /// Pauses the page's media, at most 1 s (suspending all media held the page's scripts up
    /// on a busy Mac), and that of the windows it can play in (FR-446b).
    private func pauseMedia() async {
        for b in family.browsers where b !== self { b.web?.pauseAllMediaPlayback(completionHandler: nil) }
        guard let w = web else { return }
        _ = await Deadline.first(within: .seconds(1)) { @MainActor @Sendable in
            await w.pauseAllMediaPlayback()
            return true
        }
    }

    /// A script in one of Latchkey's own worlds, at most `within` (Constitution II): a page busy in
    /// a loop never answers, and a real action must still end (and its window stop counting as
    /// the front one, FR-483).
    /// 10 s, not less: a busy Mac (many pages at once) took over 5 s to answer.
    private func bounded(_ code: String, world: WKContentWorld, within: Duration = .seconds(10)) async throws
        -> String
    {
        let r: Result<String, SafariBrowser.Failure>? = await Deadline.first(within: within) {
            @MainActor @Sendable [weak self] in
            guard let self else { return .failure(.noWindow) }
            do { return .success(try await self.script(code, world: world)) } catch let f as SafariBrowser.Failure {
                return .failure(f)
            } catch { return .failure(.failed("\(error)")) }
        }
        switch r {
        case .success(let text)?: return text
        case .failure(let f)?: throw f
        case nil:
            throw SafariBrowser.Failure.failed(
                "The page didn't answer within \(within.components.seconds) seconds (it may be busy); nothing more was done."
            )
        }
    }

    /// Where the element is, as the input world answers it (scrolled into view first).
    private func spot(_ ref: String) async throws -> RealInput.Spot {
        try pointerOnly(ref)
        let json = try await bounded(RealInput.spot(ref), world: RealInput.world)
        guard let s = try? JSONDecoder().decode(RealInput.Spot.self, from: Data(json.utf8)) else {
            throw SafariBrowser.Failure.failed("The page didn't answer as expected.")
        }
        if s.missing == true { throw SafariBrowser.Failure.elementMissing(ref) }
        return s
    }

    /// FR-484: why a click on the element isn't made (its menu, panel or calendar needs the
    /// screen); nil when it may be.
    static func refused(_ ref: String, _ at: RealInput.Spot) -> String? {
        switch at.refuse {
        case "list"?:
            "\(ref) is a list: choose its option with select (a click would open its menu, which needs the screen)."
        case "colour"?:
            "\(ref) is a colour field: type the colour (like #336699) into it with type; a click would open the colour panel on the owner's screen."
        case "picker"?:
            "A click on \(ref) would reach a list, colour or date field (it is that field's label, or such a field is drawn over it there), whose menu or picker needs the screen: choose with select, or type the value with type."
        case "date"?:
            "\(ref) is a date or time field: type the date into it with type (a click would open its calendar, which needs the screen)."
        default: nil
        }
    }

    /// FR-480a: a field that takes no typing now, in the server's words.
    nonisolated static func turnedOff(_ ref: String) -> String {
        "\(ref) can't be changed now: the page has it turned off. Nothing was done. The page may want something else first, such as an answer to choose."
    }

    static func notShown(_ ref: String, _ at: RealInput.Spot) -> String {
        at.kind == "input:file"
            ? "\(ref) is a file field the page doesn't show: give it files with upload."
            : "\(ref) doesn't show on the page, so a mouse can't reach it: if it is in a closed menu, click the menu first (its name is in the page's list); else read the page again with browser_look."
    }

    /// FR-478, FR-479, FR-484: a real click on the element, after the checks; what was drawn over
    /// it, if anything, goes into the answer.
    @discardableResult
    private func mouseClick(
        _ ref: String, _ w: WKWebView, spot given: RealInput.Spot? = nil, hold: Duration? = nil
    ) async throws -> RealInput.Spot {
        let at: RealInput.Spot
        if let given { at = given } else { at = try await spot(ref) }
        if let why = Self.refused(ref, at) { throw SafariBrowser.Failure.failed(why) }
        if at.hidden == true { throw SafariBrowser.Failure.failed(Self.notShown(ref, at)) }
        guard let x = at.x, let y = at.y else {
            throw SafariBrowser.Failure.failed("The page didn't answer as expected.")
        }
        if let c = at.covered { inputNote("The click on \(ref) landed on what is drawn over it there: \(c).") }
        try touch()
        let p = RealInput.windowPoint(x, y, in: w)
        if let hold {
            try await holdClick(ref, at: p, w, hold)
        } else {
            await RealInput.click(at: p, in: w)
            if let holding { throw holding }  // FR-478b
        }
        return at
    }

    /// A click held, on an element of the page itself or of a frame of its site: right after the
    /// press, Latchkey's own listeners say which document took it. Another site's frame drawn
    /// there gets no more than that press.
    private func holdClick(_ ref: String, at p: NSPoint, _ w: WKWebView, _ hold: Duration) async throws {
        let shown = commits
        func ask(_ code: String) async -> String? {
            try? await bounded(code, world: OtherFrames.world, within: .seconds(2))
        }
        guard await ask(OtherFrames.forgetPress) == "ok" else {
            throw SafariBrowser.Failure.failed(
                "Nothing was clicked: the page didn't answer in time (it may be busy). Try again.")
        }
        // The page could have gone elsewhere during the question.
        try touch()
        guard web === w, commits == shown else {
            throw SafariBrowser.Failure.failed(
                "Nothing was clicked: the page went elsewhere just before. Read it again with browser_look.")
        }
        var took: String?
        await holding(
            hold, in: w,
            landed: {
                took = await ask(OtherFrames.tookPress)
                return took == "page" || took == "frame"
            },
            stays: {
                guard took == "frame" else { return true }
                return await ask(OtherFrames.tookIsThere) == "there"
            }
        ) { await RealInput.click(at: p, in: w, hold: $0) }
        if let holding { throw holding }  // FR-478b
        // A page that closed or went elsewhere on the press is answered as it is now.
        guard web === w, commits == shown, took != "page", took != "frame" else { return }
        EventLog.shared.record(.browser, "A press to be held didn't reach the page (\(took ?? "no answer"))")
        throw SafariBrowser.Failure.failed(
            took == nil
                ? "The button was pressed on \(ref) and let go at once: the page didn't say in time what took the press. Read the page with browser_look."
                : "The button wasn't held: something else took the press on \(ref) (another site's frame drawn over it, or nothing there takes one), so it was let go at once. Read the page with browser_look; a control in such a frame has its own reference (like f1e2)."
        )
    }

    /// The focus into a field as a person puts it there: a click; a date or time field (whose
    /// calendar needs the screen) and a button or link get it as Tab gives it.
    private func focusField(_ ref: String, _ at: RealInput.Spot, _ w: WKWebView) async throws {
        if at.off == "disabled" { throw SafariBrowser.Failure.failed(Self.turnedOff(ref)) }
        func tab() async throws {
            try touch()
            try check(try await bounded(RealInput.focus(ref), world: RealInput.world), ref: ref)
        }
        // A list or picker drawn over the field ("picker") is something over it like any other.
        guard at.field == true, at.refuse == nil || (at.refuse == "picker" && at.covered != nil) else {
            return try await tab()
        }
        // FR-480b: a click would land on what covers the field, and leave the keys without one.
        if let c = at.covered {
            if at.hidden == true { throw SafariBrowser.Failure.failed(Self.notShown(ref, at)) }
            let had = await RealInput.evaluate(w, RealInput.focused) ?? ""
            try await tab()
            // Another field that had the keyboard and still has it: the text would go there.
            let has = await RealInput.evaluate(w, RealInput.focused) ?? ""
            if has == had, !has.hasSuffix(" \(ref)"), has.hasPrefix("input") || has.hasPrefix("textarea") {
                throw SafariBrowser.Failure.failed(
                    "\(ref) didn't take the keyboard: another field kept it. Nothing was typed or pressed. Read the page with browser_look."
                )
            }
            inputNote("\(ref) has something drawn over it (\(c)), so it got the keyboard without a click.")
        } else {
            try await mouseClick(ref, w, spot: at)
        }
        // Nothing has it: the page may have switched the field off meanwhile. Something else having it
        // is the page's own doing (a box that opens a bigger one to type in), and typing goes on there.
        // No answer in time (nil) isn't one.
        guard await RealInput.evaluate(w, RealInput.focused) == "" else { return }
        try await tab()
        if await RealInput.evaluate(w, RealInput.focused) == "" {
            throw SafariBrowser.Failure.failed(
                "\(ref) didn't take the keyboard, and nothing else on the page has it, so nothing was typed or pressed. Read the page with browser_look."
            )
        }
    }

    /// What Latchkey's mouse did that Claude should know, told with the next answer (FR-479); at
    /// most 5, as dialogs.
    private var inputNotes: [String] = []
    private func inputNote(_ s: String) { if inputNotes.count < 5 { inputNotes.append(s) } }
    func takeInputNotes() -> [String] {
        defer { inputNotes = [] }
        return inputNotes
    }

    func scroll(_ ref: String?, direction: String, amount: Int?) async throws
        -> (detail: String, page: PageScripts.Page)
    {
        if let ref, OtherFrames.frameNumber(ref) != nil {
            return try await actInFrame(
                PageScripts.scroll(ref, direction: direction, amount: amount, inFrame: true), ref: ref,
                mayNavigate: false, answer: DialogAnswer())
        }
        return try await act(
            PageScripts.scroll(ref, direction: direction, amount: amount), ref: ref ?? "", mayNavigate: false,
            answer: DialogAnswer(), world: world(for: ref))
    }

    func choose(_ ref: String, options: [String], answer: DialogAnswer = DialogAnswer()) async throws
        -> (detail: String, page: PageScripts.Page)
    {
        if OtherFrames.frameNumber(ref) != nil {
            return try await actInFrame(
                PageScripts.choose(ref, options: options, inFrame: true), ref: ref, mayNavigate: true, answer: answer)
        }
        return try await act(
            PageScripts.choose(ref, options: options), ref: ref, mayNavigate: true, answer: answer,
            world: world(for: ref))
    }

    func attach(_ ref: String, files: [PageScripts.Attachment], answer: DialogAnswer = DialogAnswer()) async throws
        -> (detail: String, page: PageScripts.Page)
    {
        if OtherFrames.frameNumber(ref) != nil {
            return try await actInFrame(
                PageScripts.attach(ref, files: files, inFrame: true), ref: ref, mayNavigate: true, answer: answer)
        }
        return try await act(
            PageScripts.attach(ref, files: files), ref: ref, mayNavigate: true, answer: answer, world: world(for: ref))
    }

    /// FR-498: an action script (choosing, scrolling, files) on a control of another
    /// site's frame, run in that frame in the frames world (`OtherFrames.world`), where the
    /// control is found in the world's own map: the page's scripts can't see or change the script
    /// or what it answers, and nothing is written into the frame's page. The frame is the one
    /// WebKit knows by the lasting number the reference carries. As on the page these are scripts,
    /// not the mouse: no pointer goes over the page, so nothing of the page can be clicked by them.
    private func actInFrame(_ code: String, ref: String, mayNavigate: Bool, answer: DialogAnswer) async throws
        -> (detail: String, page: PageScripts.Page)
    {
        try await turn(nil) { try await actingInFrame(code, ref: ref, mayNavigate: mayNavigate, answer: answer) }
    }

    private func actingInFrame(_ code: String, ref: String, mayNavigate: Bool, answer: DialogAnswer) async throws
        -> (detail: String, page: PageScripts.Page)
    {
        begin(answer)
        defer { end() }
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        // A page that is a file, or one without Latchkey's scripts, has no frames listed: said so
        // here rather than left to the frame lookup (security review 2026-11-29).
        guard file == nil, pageScripts else { throw SafariBrowser.Failure.elementMissing(ref) }
        let before = w.url?.absoluteString
        let frame = try await otherFrame(ref)
        let out: String
        try touch()
        do {
            out = try await CallSteps.step("action script", acts: true) { try await inFrame(code, frame) }
        } catch {
            // The frame's script showed a dialog (its change handler's confirm): WebKit holds the
            // script until it is answered, so the step ran out; the dialog is what to say
            // (security review 2026-11-29: "didn't answer" was wrong, the change had fired).
            if let holding { throw holding }
            throw error
        }
        let detail = try SafariBrowser.detail(out, ref: ref)
        if mayNavigate { await settle(from: before) }
        return (detail, try await page(offset: 0))
    }

    /// The site of the other site's frame a reference is in, as WebKit names it (for the answer
    /// and the activity log: what was chosen or attached went to that site, not the page's).
    func frameSite(_ ref: String) async -> String? {
        guard OtherFrames.frameNumber(ref) != nil, let f = try? await otherFrame(ref) else { return nil }
        return f.securityOrigin.host.lowercased()
    }

    /// The frame a reference of another site's frame is in, as WebKit has it now (by the lasting
    /// number this page gave it); `elementMissing` when that frame is gone.
    private func otherFrame(_ ref: String) async throws -> WKFrameInfo {
        guard let number = OtherFrames.frameNumber(ref), let w = web else {
            throw SafariBrowser.Failure.elementMissing(ref)
        }
        guard let frames = await OtherFrames.tree(of: w) else {
            throw SafariBrowser.Failure.failed("WebKit didn't say which frames the page has in time; nothing was done.")
        }
        guard let id = frameNumbers.first(where: { $0.value == number })?.key,
            let i = frames.firstIndex(where: { $0.id == id }), i > 0
        else { throw SafariBrowser.Failure.elementMissing(ref) }
        return frames[i].info
    }

    /// A file fetched in the page, as in Safari (FR-438). A page that is itself a file (FR-452) has
    /// no page to fetch it: Latchkey fetches its address itself, with Safari's cookies.
    func fetchFile(ref: String?, url: String?, maxBytes: Int, wait: Duration = .seconds(20)) async throws
        -> (address: String, suggested: String, fetched: PageScripts.Fetched)
    {
        try await turn(nil) { try await fetching(ref: ref, url: url, maxBytes: maxBytes, wait: wait) }
    }

    private func fetching(ref: String?, url: String?, maxBytes: Int, wait: Duration) async throws
        -> (address: String, suggested: String, fetched: PageScripts.Fetched)
    {
        try pointerOnly(ref)
        guard web != nil else { throw SafariBrowser.Failure.noWindow }
        if let file, ref == nil, url == nil {
            return (
                file.address, URL(string: file.address)?.lastPathComponent ?? "",
                PageScripts.Fetched(state: "failed", error: "a file, not a page")
            )
        }
        let start = try PageScripts.DownloadStart.decode(
            try SafariBrowser.detail(
                try await CallSteps.step("download script", acts: true) {
                    try await script(
                        PageScripts.startDownload(ref: ref, url: url, limit: maxBytes), world: Self.downloadWorld)
                }, ref: ref ?? ""))
        let deadline = ContinuousClock.now + wait
        while ContinuousClock.now < deadline {
            let f = try PageScripts.Fetched.decode(
                try await script(PageScripts.takeDownload, world: Self.downloadWorld))
            if f.state != "running" { return (start.address, start.suggested, f) }
            try await Task.sleep(for: .milliseconds(100))
        }
        return (start.address, start.suggested, PageScripts.Fetched(state: "failed", error: BrowserDownloads.tooLong))
    }

    /// The world a file is fetched in: the page's own policy (connect-src) keeps its scripts, not
    /// Latchkey's, from fetching a file the page made (github.com, 2026-12-26), and the page can't
    /// change the fetch.
    private static let downloadWorld = RealInput.world

    /// The address of the page, for saving it when the page can't fetch it itself.
    var address: String? { file?.address ?? web?.url?.absoluteString }

    /// What Claude is told of a page that is a file (FR-452).
    static func fileNote(_ page: String, _ file: (address: String, type: String)) -> String {
        "Page \"\(page)\" is a file (\(file.type.isEmpty ? "not a web page" : file.type)), which Latchkey's own browser doesn't show: save it to the Mac's Downloads folder with browser_act action download and page \"\(page)\" (no ref or url), then read it with files_read."
    }

    /// The note for this page when it is a file (FR-452).
    var fileNoteIfAny: String? { file.map { Self.fileNote(name, $0) } }

    /// A picture drawn from a copy of a page (FR-439): the copy is loaded, without its scripts,
    /// in a view of Latchkey's own as big as the page's window, signed in with Safari's cookies
    /// so its pictures load as in the page, scrolled where the page was, and drawn.
    static func draw(_ copy: PageScripts.PictureCopy) async throws -> PreparedImage {
        let width = min(max(copy.width, 320), 2560)
        let height = min(max(copy.height, 240), 1600)
        let b = LockedBrowser(
            size: CGSize(width: width, height: height), pageScripts: false, mayCopy: { SystemScreen().isLocked() })
        defer { b.discard() }
        guard let base = URL(string: copy.url), ["http", "https"].contains(base.scheme?.lowercased() ?? "") else {
            throw SafariBrowser.Failure.failed("Latchkey can't draw this page (\(copy.url.prefix(60))).")
        }
        let w = await b.view()
        try await b.navigate { $0.loadHTMLString(copy.html, baseURL: base) }
        _ = try? await w.evaluateJavaScript("window.scrollTo(\(Int(copy.x)), \(Int(copy.y))); 1")
        try? await Task.sleep(for: .milliseconds(150))
        return try await b.screenshot()
    }

    /// The page as a picture.
    func screenshot() async throws -> PreparedImage {
        guard let w = web else { throw SafariBrowser.Failure.noWindow }
        let image = try await CallSteps.step("WebKit's snapshot") {
            try await w.takeSnapshot(configuration: WKSnapshotConfiguration())
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
            let png = rep.representation(using: .png, properties: [:])
        else { throw SafariBrowser.Failure.failed("The page couldn't be drawn.") }
        return try ImagePrep.prepare(data: png)
    }

    /// The one page, as Safari's tab list shows tabs.
    func tabs() -> (current: Int, tabs: [(Int, String, String)]) {
        guard let w = web else { return (0, []) }
        return (1, [(1, w.title ?? "", w.url?.absoluteString ?? "")])
    }

    private func check(_ answer: String, ref: String, option: String = "") throws {
        switch answer {
        case "ok": return
        case "missing": throw SafariBrowser.Failure.elementMissing(ref)
        case "off": throw SafariBrowser.Failure.failed(Self.turnedOff(ref))
        case "nooption": throw SafariBrowser.Failure.noOption(option)
        default: throw SafariBrowser.Failure.failed("The page answered: \(answer)")
        }
    }
}

/// How a script the AI ran in a page of its own stands when its call is answered (FR-463d).
enum ScriptRun: Sendable {
    case ended(String)
    /// `document`: which of the page's documents it runs in.
    case goesOn(Task<String, any Error>, document: Int)
}
