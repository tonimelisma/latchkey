import AppKit
import ApplicationServices
import ScreenCaptureKit

/// Computer control of one named app without the front or the pointer (spec 006 FR-510, decided
/// 2026-11-02: "Background first"): its front window's buttons and fields through Accessibility,
/// pressed there; keys sent to that app alone (`CGEvent.postToPid`); a picture of just that
/// window, which ScreenCaptureKit takes even while other windows cover it. Checked live
/// 2026-11-02 with Calculator behind other windows: presses and keys worked, the picture was
/// whole, the pointer and the front app never changed. A click sent to an app alone does nothing,
/// so clicks at a point still use the pointer.
struct AppTarget: Sendable, Equatable {
    var name: String
    var pid: pid_t
}

/// One element of an app's window, with the handle to act on it.
struct AppElement: @unchecked Sendable {
    var ref: String
    var role: String
    var label: String
    var value: String?
    var element: AXUIElement?
    /// The reference of the nearest listed element this one is in.
    var parent: String? = nil
}

/// Where an app's keyboard focus is, against the element Claude meant (FR-511).
enum FocusCheck: Sendable, Equatable {
    case inside
    /// The focus is on something else, described ("AXPopUpButton \"Country\""), or nothing.
    case elsewhere(String)
}

/// What a press did, which its answer says (FR-515, FR-517).
enum PressOutcome: Sendable, Equatable {
    /// The element's own press.
    case pressed
    /// The row it is, or is in, was selected.
    case selected
    /// A row of Finder's sidebar was selected and opened (ADR 0202).
    case opened
    /// A row of Finder's sidebar was selected, but its open failed: Accessibility's error code,
    /// or nil when no cell offered an open.
    case notOpened(Int32?)
}

struct AppControl: Sendable {
    var find: @Sendable (String) -> AppTarget?
    var elements: @Sendable (AppTarget) -> AppListing
    /// Presses the element; nil when nothing took it.
    var press: @Sendable (AppElement) -> PressOutcome?
    /// Asks for the keyboard focus; macOS answers yes even when the element can't take it (a
    /// web page's text, a frame's button: FormLab check 2026-11-03), so `focusCheck` decides.
    var focus: @Sendable (AppElement) -> Bool
    var poster: @Sendable (AppTarget) -> any InputPoster
    var picture: @Sendable (AppTarget) async throws -> PreparedImage
    /// Whether the app's keyboard focus is on the element or inside it (FR-511).
    var focusCheck: @Sendable (AppTarget, AppElement) -> FocusCheck = { _, _ in .inside }
    /// What has the app's keyboard focus, described; nil when nothing does.
    var focused: @Sendable (AppTarget) -> String? = { _ in nil }
    /// The element's value now.
    var value: @Sendable (AppElement) -> String? = { $0.value }
    /// The element's own focus flag, which stays right in an app behind others when the app's
    /// focused element reads as nothing (FormLab check 2026-11-03).
    var isFocused: @Sendable (AppElement) -> Bool = { _ in false }
    /// Asks an app to build its accessibility tree: a WebKit app just started lists only its
    /// title bar until asked once (FormLab check 2026-11-03); Chrome and Electron apps build it
    /// only when `AXManualAccessibility` is set.
    var wake: @Sendable (AppTarget) -> Void = { _ in }

    static let live = AppControl(
        find: { name in
            // Never Latchkey itself: its windows set what Claude may do (security review 2026-11-02).
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && $0.processIdentifier != getpid() && !AppControl.isLatchkey($0)
            }
            let wanted = name.lowercased()
            guard
                let app = apps.first(where: { ($0.localizedName ?? "").lowercased() == wanted })
                    ?? apps.first(where: { ($0.localizedName ?? "").lowercased().hasPrefix(wanted) })
            else { return nil }
            return AppTarget(name: app.localizedName ?? name, pid: app.processIdentifier)
        },
        elements: { AppWindowReader.elements(of: $0.pid) },
        press: { e in
            guard let el = e.element else { return nil }
            // A row of a list or sidebar, or a cell or text in one, is selected as a click would
            // (decided 2026-11-23: "press selects the row"): SwiftUI's sidebar rows take no press,
            // and pressing their text did nothing (Otos, 2026-11-20). No pointer moves.
            // Only for a row, a cell, or text: a button or checkbox in a row is pressed (review).
            // A row of Finder's sidebar is then opened too: Finder opens a folder only on a click
            // (decided 2026-11-29, ADR 0202).
            if AppWindowReader.selectsRow(role: e.role), let row = AppWindowReader.row(around: el),
                AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
            {
                return AppWindowReader.openIfFindersSidebar(row)
            }
            if AXUIElementPerformAction(el, kAXPressAction as CFString) == .success { return .pressed }
            // Anything else in a row that takes no press: the row.
            guard let row = AppWindowReader.row(around: el),
                AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
            else { return nil }
            return AppWindowReader.openIfFindersSidebar(row)
        },
        focus: { e in
            guard let el = e.element else { return false }
            return AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
        },
        poster: { PidPoster(pid: $0.pid) },
        picture: { try await AppWindowReader.picture(of: $0.pid) },
        focusCheck: { t, e in
            guard let el = e.element else { return .elsewhere("nothing") }
            let app = AXUIElementCreateApplication(t.pid)
            guard let f = AppWindowReader.focusedElement(app) else {
                // An app behind others often names no focused element; the flags still say.
                return AppWindowReader.focusFlag(in: el) ? .inside : .elsewhere("nothing")
            }
            var current: AXUIElement? = f
            for _ in 0..<40 {
                guard let c = current else { break }
                if CFEqual(c, el) { return .inside }
                current = AppWindowReader.parent(c)
            }
            return .elsewhere(AppWindowReader.describe(f))
        },
        focused: { t in
            AppWindowReader.focusedElement(AXUIElementCreateApplication(t.pid)).map(AppWindowReader.describe)
        },
        value: { e in e.element.flatMap { AppWindowReader.string($0, kAXValueAttribute) } },
        isFocused: { e in e.element.map { AppWindowReader.string($0, kAXFocusedAttribute) == "1" } ?? false },
        wake: { t in
            let app = AXUIElementCreateApplication(t.pid)
            AXUIElementSetMessagingTimeout(app, 3)
            _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        })

    /// Any copy of Latchkey (installed, test build, helper), by its bundle ID or bundle path.
    static func isLatchkey(_ app: NSRunningApplication) -> Bool {
        let id = app.bundleIdentifier ?? ""
        // The release ID is the start of the development one and of both helpers'.
        if id == Bundle.main.bundleIdentifier || id.hasPrefix(AppIdentity.release.bundleID) { return true }
        return app.bundleURL?.lastPathComponent.lowercased().hasPrefix("latchkey") == true
    }

    /// Whether an app name Claude gave means Latchkey ("Latchkey", "Latchkey Dev", "Latchkey.app").
    static func namesLatchkey(_ name: String) -> Bool {
        name.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("latchkey")
    }

    /// The last listing of each app's window, so a reference stays the element Claude saw.
    static let refs = Locked<[pid_t: AppListing]>([:])
}

/// Key and text events to one process only; mouse events can't go this way.
struct PidPoster: InputPoster {
    var pid: pid_t

    func post(_ e: InputEvent) {
        let src = CGEventSource(stateID: .privateState)
        switch e {
        case .key(let code, let down, let flags):
            let event = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.postToPid(pid)
        case .text(let s):
            // One character per key, as a keyboard types: an app that reads one key per event
            // (Calculator) took only the first of a 16-character chunk (regression run 2026-11-16).
            for (i, character) in s.enumerated() {
                let units = Array(String(character).utf16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                    event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    event?.postToPid(pid)
                }
                usleep(i % 16 == 15 ? 15_000 : 2_000)
            }
        default:
            break
        }
    }
}

enum AppWindowReader {
    /// Listed at most, and looked at at most, per look (FR-512).
    static let maxElements = 2000
    static let maxVisited = 20_000
    static let maxDepth = 40

    /// The app's front window: its main or focused one, else its first.
    static func window(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 3)
        for attribute in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            var w: AnyObject?
            if AXUIElementCopyAttributeValue(app, attribute as CFString, &w) == .success, let w,
                CFGetTypeID(w) == AXUIElementGetTypeID()
            {
                return (w as! AXUIElement)
            }
        }
        var list: AnyObject?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success else { return nil }
        return (list as? [AXUIElement])?.first
    }

    static func elements(of pid: pid_t) -> AppListing {
        guard let w = window(of: pid) else { return AppListing(items: []) }
        var walk = Walk()
        walk.visit(w, depth: 0, parent: nil)
        return AppListing(items: walk.out, cut: walk.cut)
    }

    static func focusedElement(_ app: AXUIElement) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(app, 3)
        var f: AnyObject?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &f) == .success, let f,
            CFGetTypeID(f) == AXUIElementGetTypeID()
        else { return nil }
        return (f as! AXUIElement)
    }

    static func parent(_ e: AXUIElement) -> AXUIElement? {
        var p: AnyObject?
        guard AXUIElementCopyAttributeValue(e, kAXParentAttribute as CFString, &p) == .success, let p,
            CFGetTypeID(p) == AXUIElementGetTypeID()
        else { return nil }
        return (p as! AXUIElement)
    }

    /// The element or one inside it (a combobox's own text field) has its focus flag set.
    static func focusFlag(in e: AXUIElement) -> Bool {
        var queue = [(e, 0)]
        var looked = 0
        while !queue.isEmpty, looked < 200 {
            let (current, depth) = queue.removeFirst()
            looked += 1
            if string(current, kAXFocusedAttribute) == "1" { return true }
            guard depth < 4 else { continue }
            var children: AnyObject?
            if AXUIElementCopyAttributeValue(current, kAXChildrenAttribute as CFString, &children) == .success,
                let list = children as? [AXUIElement]
            {
                queue += list.map { ($0, depth + 1) }
            }
        }
        return false
    }

    /// `AXPopUpButton "Country"`, with its value when it has one.
    static func describe(_ e: AXUIElement) -> String {
        let role = string(e, kAXRoleAttribute) ?? "an element"
        var text = "\(role) \"\(label(e))\""
        if let v = string(e, kAXValueAttribute), !v.isEmpty { text += " (value: \(v.prefix(80)))" }
        return text
    }

    private static let acting: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXComboBox", "AXLink", "AXSlider", "AXSearchField", "AXCell", "AXRow", "AXTab",
    ]

    private static func label(_ e: AXUIElement) -> String {
        label(
            title: string(e, kAXTitleAttribute), description: string(e, kAXDescriptionAttribute),
            help: string(e, kAXHelpAttribute), subrole: string(e, kAXSubroleAttribute),
            roleDescription: { string(e, kAXRoleDescriptionAttribute) })
    }

    /// An element's name: its title, description, or help, the first not empty. A window's
    /// close, minimize, and zoom buttons have no title: their kind names them ("close button";
    /// 2026-11-20, the close button had to be guessed).
    static func label(
        title: String?, description: String?, help: String?, subrole: String?, roleDescription: () -> String?
    ) -> String {
        if let l = [title, description, help].lazy.compactMap({ $0 }).first(where: { !$0.isEmpty }) { return l }
        if let subrole, windowButtons.contains(subrole) { return roleDescription() ?? "" }
        return ""
    }

    /// Whether a press on an element of this role selects the row it is in, as a click would
    /// (decided 2026-11-23: "press selects the row"; SwiftUI's sidebar rows take no press). Only a
    /// row, a cell, or text: a button or checkbox in a row is pressed (review).
    static func selectsRow(role: String) -> Bool { ["AXRow", "AXCell", "AXStaticText"].contains(role) }

    /// Whether a row just selected is opened too: a row of Finder's sidebar, which Finder opens
    /// only on a click (decided 2026-11-29, ADR 0202). `rowAncestry` is the roles from the row's
    /// parent up to its window. Finder's sidebar is an outline in a scroll area in the window's
    /// own split group; its list view is an outline one split group further in, whose rows are
    /// files and are only selected. Told by place, not by the outline's description ("sidebar"),
    /// which Finder translates.
    static func opensAfterSelecting(app bundleID: String?, rowAncestry: [String]) -> Bool {
        bundleID == "com.apple.finder" && rowAncestry == ["AXOutline", "AXScrollArea", "AXSplitGroup", "AXWindow"]
    }

    /// After `row` was selected: opens it with `AXOpen` on its cell when it is a row of Finder's
    /// sidebar (FR-517), else leaves it selected.
    static func openIfFindersSidebar(_ row: AXUIElement) -> PressOutcome {
        var pid: pid_t = 0
        let app = AXUIElementGetPid(row, &pid) == .success ? NSRunningApplication(processIdentifier: pid) : nil
        var ancestry: [String] = []
        var current = parent(row)
        while let c = current, ancestry.count < 8 {
            let role = string(c, kAXRoleAttribute) ?? ""
            ancestry.append(role)
            if role == "AXWindow" { break }
            current = parent(c)
        }
        guard opensAfterSelecting(app: app?.bundleIdentifier, rowAncestry: ancestry) else { return .selected }
        var children: AnyObject?
        let cells =
            AXUIElementCopyAttributeValue(row, kAXChildrenAttribute as CFString, &children) == .success
            ? (children as? [AXUIElement]) ?? [] : []
        let open = "AXOpen" as CFString
        for c in [row] + cells {
            var names: CFArray?
            guard AXUIElementCopyActionNames(c, &names) == .success,
                ((names as? [String]) ?? []).contains(open as String)
            else { continue }
            return openOutcome(AXUIElementPerformAction(c, open))
        }
        return .notOpened(nil)
    }

    /// What Finder's answer to `AXOpen` means. Finder opens the folder but answers "attribute
    /// unsupported" (-25205): seen in the sandbox Mac (macOS 26) on 2026-11-29, where the window
    /// showed the folder after it, and stayed on the old one without the `AXOpen`. Any other error
    /// is a failure, said with its code.
    static func openOutcome(_ result: AXError) -> PressOutcome {
        result == .success || result == .attributeUnsupported ? .opened : .notOpened(result.rawValue)
    }

    private static let windowButtons: Set<String> = [
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton",
    ]

    /// The row `e` is, or is in (a cell, or text in a cell), within three levels; nil when none,
    /// or when it can't be selected.
    static func row(around e: AXUIElement) -> AXUIElement? {
        var current: AXUIElement? = e
        for _ in 0..<4 {
            guard let c = current else { return nil }
            if string(c, kAXRoleAttribute) == "AXRow" {
                var settable: DarwinBoolean = false
                let ok = AXUIElementIsAttributeSettable(c, kAXSelectedAttribute as CFString, &settable) == .success
                return ok && settable.boolValue ? c : nil
            }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(c, kAXParentAttribute as CFString, &parent) == .success,
                let p = parent, CFGetTypeID(p) == AXUIElementGetTypeID()
            else { return nil }
            current = (p as! AXUIElement)
        }
        return nil
    }

    /// Each element once: a table's cells are its rows' children and its columns' too, and its
    /// header's (FormLab check 2026-11-03), which filled the old 300 places with copies.
    private struct Walk {
        var out: [AppElement] = []
        var seen: [Int: [AXUIElement]] = [:]
        var visited = 0
        var cut = false

        mutating func visit(_ e: AXUIElement, depth: Int, parent: String?) {
            guard out.count < maxElements, visited < maxVisited, depth < maxDepth else {
                cut = true
                return
            }
            let hash = Int(bitPattern: UInt(CFHash(e)))
            if seen[hash]?.contains(where: { CFEqual($0, e) }) == true { return }
            seen[hash, default: []].append(e)
            visited += 1
            let role = string(e, kAXRoleAttribute) ?? ""
            let label = AppWindowReader.label(e)
            let value = string(e, kAXValueAttribute)
            var here = parent
            if acting.contains(role) || !label.isEmpty || !(value ?? "").isEmpty {
                let ref = "e\(out.count + 1)"
                out.append(
                    AppElement(
                        ref: ref, role: role, label: label, value: value.map { String($0.prefix(200)) }, element: e,
                        parent: parent))
                here = ref
            }
            var children: AnyObject?
            if AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &children) == .success,
                let list = children as? [AXUIElement]
            {
                for c in list { visit(c, depth: depth + 1, parent: here) }
            }
        }
    }

    static func string(_ e: AXUIElement, _ attribute: String) -> String? {
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(e, attribute as CFString, &v) == .success else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    /// A picture of the app's front window alone, covered or not.
    static func picture(of pid: pid_t) async throws -> PreparedImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let mine = content.windows.filter {
            $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 40 && $0.frame.height > 40
        }
        // Front to back, as the window server lists them.
        let order =
            ((CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? [])
            .compactMap { $0[kCGWindowNumber as String] as? Int }
        guard
            let window = order.lazy.compactMap({ id in mine.first { Int($0.windowID) == id } }).first ?? mine.first
        else {
            throw ComputerCapability.Failure(
                message: "That app has no window on screen (it may be minimized, hidden, or on another desktop).")
        }
        return try await ScreenCapture.window(window)
    }
}
