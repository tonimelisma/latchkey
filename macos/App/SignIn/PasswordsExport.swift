import AppKit
import ApplicationServices

/// The one-touch export (spec 013 FR-1301, FR-1306): when the Owner clicks Export,
/// Latchkey opens Passwords and works its export through Accessibility (Passwords can't be
/// scripted); the Owner only approves with Touch ID or the Mac's password. The file is saved in
/// Latchkey's import folder, where `SignInImport` takes it in. Only while the Mac is unlocked,
/// and only after the Owner's click. English menu and button titles (a Mac set to English).
@MainActor
enum PasswordsExport {
    static let bundleID = "com.apple.Passwords"
    static let app = URL(fileURLWithPath: "/System/Applications/Passwords.app")

    enum Outcome: Equatable {
        case saved
        /// Accessibility isn't allowed: the Owner exports by hand into the folder.
        case byHand
        case stopped(String)
    }

    static var running = false

    /// Runs the export; how it ended. `approve`: how long the Owner has for Touch ID.
    /// `progress`: told each step, in words for the Owner.
    static func run(
        into folder: URL = SignInImport.folder, approve: Duration = .seconds(120),
        progress: @escaping (String) -> Void = { _ in }
    ) async -> Outcome {
        guard !running else { return .stopped("an export is already running") }
        running = true
        defer { running = false }
        // Accessibility covers both reading Passwords' dialogs and the two key presses.
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { return .byHand }
        guard !SystemScreen().isLocked() else { return .stopped("the Mac is locked") }
        try? SignInImport.prepare(folder)
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true  // the Owner clicked Export: Passwords comes forward for them (FR-1301)
        guard let opened = try? await NSWorkspace.shared.openApplication(at: app, configuration: config) else {
            return .stopped("Passwords didn't open")
        }
        let ax = AXUIElementCreateApplication(opened.processIdentifier)
        // A busy Passwords answers late; no single look may hold the export up for long.
        AXUIElementSetMessagingTimeout(ax, 1)
        let file = "Passwords-\(UUID().uuidString.prefix(8)).csv"
        let outcome = await steps(ax, app: opened, file: file, folder: folder, approve: approve, progress: progress)
        // Passwords closes again when Latchkey opened it; after a stop it stays, as it is (FR-1306).
        if outcome == .saved, !wasRunning { opened.terminate() }
        EventLog.shared.record(.app, "Passwords export: \(outcome)", error: outcome != .saved)
        if case .stopped = outcome {
            // The Owner may still press Save in a panel left open, wherever it points: a file of
            // Latchkey's name that turns up within 10 minutes is wiped (FR-1307).
            Task {
                switch await sweep(file) {
                case .none: return
                case .deleted:
                    EventLog.shared.record(.app, "Passwords export: a file saved after the stop was found and deleted")
                    SignInWatcher.shared.post(
                        title: "Exported File Deleted",
                        body: "The export stopped, but its file was still saved. The file was deleted.")
                case .left(let url):
                    EventLog.shared.record(
                        .app, "Passwords export: a file saved after the stop couldn't be deleted", error: true)
                    SignInWatcher.shared.post(title: "Exported File Not Deleted", body: left(url))
                }
            }
        }
        return outcome
    }

    private static func steps(
        _ ax: AXUIElement, app: NSRunningApplication, file: String, folder: URL, approve: Duration,
        progress: (String) -> Void
    ) async -> Outcome {
        progress("Approve with Touch ID in Passwords…")
        // 1. The menu item is enabled once Passwords is unlocked (the Owner's Touch ID).
        guard
            let item = await waitFor(
                approve,
                {
                    menuItem(ax, menu: "File", prefix: "Export All Passwords").flatMap { enabled($0) ? $0 : nil }
                })
        else { return .stopped("Passwords wasn't unlocked within \(approve.components.seconds / 60) minutes") }
        progress("Exporting from Passwords…")
        AXUIElementPerformAction(item, kAXPressAction as CFString)
        // 2. The confirmation: Export Passwords.
        guard let export = await waitFor(.seconds(10), { button(ax, prefix: "Export") }) else {
            return .stopped("Passwords' export confirmation didn't show")
        }
        AXUIElementPerformAction(export, kAXPressAction as CFString)
        // 3. The save panel (macOS may ask for the Owner's approval first).
        guard let name = await waitFor(approve, { saveName(ax) }) else {
            return .stopped("Passwords' save panel didn't show")
        }
        progress("Saving into Latchkey’s folder…")
        AXUIElementSetAttributeValue(name, kAXValueAttribute as CFString, file as CFString)
        // Go to Latchkey's folder: Command-Shift-G opens a field of its own (a new element, told
        // apart with CFEqual: Accessibility hands out a new reference on every look), the
        // folder's path, Return. Anything unexpected cancels the panel: nothing is saved.
        let before = fields(ax)
        guard await press(app, 5, flags: [.maskCommand, .maskShift]) else {  // G
            return await cancel(ax, "another app came to the front")
        }
        guard
            let goTo = await waitFor(
                .seconds(5),
                {
                    fields(ax).first { f in !CFEqual(f, name) && !before.contains { CFEqual($0, f) } }
                })
        else { return await cancel(ax, "the save panel's Go to Folder didn't open") }
        AXUIElementSetAttributeValue(goTo, kAXValueAttribute as CFString, folder.path as CFString)
        try? await Task.sleep(for: .milliseconds(400))
        guard (value(goTo, kAXValueAttribute) as? String) == folder.path else {
            return await cancel(ax, "the save panel's Go to Folder didn't take Latchkey's folder")
        }
        guard await press(app, 36) else { return await cancel(ax, "another app came to the front") }  // Return
        // The Go to field closes and the name is still Latchkey's, or nothing is saved.
        guard
            await waitFor(
                .seconds(5),
                { () -> Bool? in
                    fields(ax).contains { CFEqual($0, goTo) } ? nil : true
                }) == true,
            let named = saveName(ax), (value(named, kAXValueAttribute) as? String) == file
        else { return await cancel(ax, "the save panel didn't go to Latchkey's folder") }
        guard let save = await waitFor(.seconds(5), { button(ax, prefix: "Save") }) else {
            return await cancel(ax, "the save panel's Save button wasn't found")
        }
        AXUIElementPerformAction(save, kAXPressAction as CFString)
        progress("Taking in your sign-ins…")
        let target = folder.appending(path: file)
        let landed = await waitFor(.seconds(15)) { () -> Bool? in
            // Taken in (and deleted) by the import already, or still there to take.
            FileManager.default.fileExists(atPath: target.path) || SignInWatcher.shared.lastTaken == file ? true : nil
        }
        if landed == true {
            // The import takes it within a second and tells the Owner how many it holds.
            _ = await waitFor(.seconds(10)) { SignInWatcher.shared.lastTaken == file ? true : nil }
            return .saved
        }
        // Saved somewhere else after all: find the file by its name and wipe it.
        let why = "the file didn't arrive in Latchkey's folder"
        switch wipeStray(file) {
        case .none: return .stopped(why)
        case .deleted: return .stopped("\(why) (it was saved elsewhere and is now deleted)")
        case .left(let url): return .stopped("\(why). \(left(url))")
        }
    }

    /// Presses the panel's Cancel, so nothing is saved, and checks the panel closed; the reason,
    /// with what the Owner must do when it didn't.
    private static func cancel(_ ax: AXUIElement, _ why: String) async -> Outcome {
        if let c = button(ax, prefix: "Cancel") { AXUIElementPerformAction(c, kAXPressAction as CFString) }
        let closed = await waitFor(.seconds(3)) { saveName(ax) == nil ? true : nil } == true
        return .stopped(closed ? why : "\(why), and its save panel is still open: close it with Cancel, not Save")
    }

    /// What became of an export saved outside Latchkey's folder.
    enum Stray: Equatable {
        case none
        case deleted
        case left(URL)
    }

    private nonisolated static func left(_ url: URL) -> String {
        "A file with your passwords couldn’t be deleted. It’s at \(url.path)."
    }

    /// Wipes a file of the export's name wherever a save panel may put it, looking every
    /// `every` for `limit`, and trying again while it stays.
    nonisolated static func sweep(
        _ name: String, home: URL = .homeDirectory, every: Duration = .seconds(3), for limit: Duration = .seconds(600)
    ) async -> Stray {
        let deadline = ContinuousClock.now + limit
        var last = Stray.none
        while ContinuousClock.now < deadline {
            switch wipeStray(name, home: home) {
            case .deleted: return .deleted
            case .left(let url): last = .left(url)
            case .none: if last != .none { return .deleted }  // gone since
            }
            try? await Task.sleep(for: every)
        }
        return last
    }

    /// Looks for an export by its unique name where a save panel may have put it (the home
    /// folder, Desktop, Documents, Downloads, iCloud Drive, two levels down; the cloud folders of
    /// OneDrive, Dropbox, Google Drive and the like, three) and wipes it.
    nonisolated static func wipeStray(_ name: String, home: URL = .homeDirectory) -> Stray {
        let places = [
            ("", 2), ("Desktop", 2), ("Documents", 2), ("Downloads", 2),
            ("Library/Mobile Documents/com~apple~CloudDocs", 2), ("Library/CloudStorage", 3),
        ]
        var found = Stray.none
        for (place, depth) in places {
            let root = place.isEmpty ? home : home.appending(path: place)
            guard
                let walk = FileManager.default.enumerator(
                    at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { continue }
            while let url = walk.nextObject() as? URL {
                if walk.level > depth { walk.skipDescendants() }
                if url.lastPathComponent == name {
                    if !SignInImport.wipe(url) {
                        found = .left(url)
                    } else if found == .none {
                        found = .deleted
                    }
                }
            }
        }
        return found
    }

    // MARK: Accessibility

    private static func waitFor<T>(_ limit: Duration, _ look: () -> T?) async -> T? {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if let found = look() { return found }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    private static func value(_ e: AXUIElement, _ attribute: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success ? v : nil
    }

    private static func children(_ e: AXUIElement) -> [AXUIElement] {
        (value(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    private static func title(_ e: AXUIElement) -> String { (value(e, kAXTitleAttribute) as? String) ?? "" }
    private static func role(_ e: AXUIElement) -> String { (value(e, kAXRoleAttribute) as? String) ?? "" }
    private static func enabled(_ e: AXUIElement) -> Bool { (value(e, kAXEnabledAttribute) as? Bool) ?? false }

    private static func menuItem(_ ax: AXUIElement, menu: String, prefix: String) -> AXUIElement? {
        guard let bar = value(ax, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        for top in children(bar as! AXUIElement) where title(top) == menu {
            for list in children(top) {
                if let hit = children(list).first(where: { title($0).hasPrefix(prefix) }) { return hit }
            }
        }
        return nil
    }

    /// Every element of the app's dialogs, breadth first, at most 2,000: the sheets on its windows
    /// and any window that isn't a standard one. Never a main window's own content: with
    /// many passwords one look takes over a minute.
    private static func everything(_ ax: AXUIElement) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var queue: [AXUIElement] = []
        for window in (value(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? [] {
            if (value(window, kAXSubroleAttribute) as? String) == kAXStandardWindowSubrole {
                queue.append(contentsOf: children(window).filter { role($0) == kAXSheetRole })
            } else {
                queue.append(window)
            }
        }
        while !queue.isEmpty, out.count < 2000 {
            let e = queue.removeFirst()
            out.append(e)
            queue.append(contentsOf: children(e))
        }
        return out
    }

    private static func button(_ ax: AXUIElement, prefix: String) -> AXUIElement? {
        everything(ax).first { role($0) == kAXButtonRole && title($0).hasPrefix(prefix) && enabled($0) }
    }

    private static func fields(_ ax: AXUIElement) -> [AXUIElement] {
        everything(ax).filter { [kAXTextFieldRole, kAXComboBoxRole].contains(role($0)) }
    }

    /// The save panel's name field ("Save As").
    private static func saveName(_ ax: AXUIElement) -> AXUIElement? {
        let all = everything(ax)
        guard all.contains(where: { role($0) == kAXButtonRole && title($0) == "Save" }) else { return nil }
        return all.first {
            role($0) == kAXTextFieldRole && (value($0, kAXIdentifierAttribute) as? String) == "saveAsNameTextField"
        }
            ?? all.first { role($0) == kAXTextFieldRole }
    }

    /// A key press as the keyboard makes it, only while Passwords is in front (brought back once
    /// if it isn't); false when it can't be. The save panel runs in a process of its own, which
    /// takes no key sent to Passwords alone (tried 2026-11-21: Go to Folder never opened).
    private static func press(_ app: NSRunningApplication, _ code: CGKeyCode, flags: CGEventFlags = []) async -> Bool {
        let front = { NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier }
        if !front() {
            app.activate()
            try? await Task.sleep(for: .milliseconds(500))
            guard front() else { return false }
        }
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
        return true
    }
}
