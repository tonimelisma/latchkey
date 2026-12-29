import AppKit
import SwiftUI
import UserNotifications

@main
enum Main {
    static func main() {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            TestHost.main()
        } else if let folder = UpdateWatcher.folder(CommandLine.arguments) {  // the version before an update (FR-072e)
            Task.detached {
                await UpdateWatcher.run(folder)
                exit(0)
            }
            dispatchMain()
        } else {
            LatchkeyApp.main()
        }
    }
}

/// What unit tests run in: `make ci` starts many copies side by side on the developer's own Mac, so this
/// one puts no icon in the menu bar and starts nothing.
struct TestHost: App {
    var body: some Scene {
        Settings { EmptyView() }
    }
}

struct LatchkeyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: delegate.model)
        } label: {
            let icon = delegate.model.icon
            HStack(spacing: 1) {
                Image(systemName: icon.symbol)
                if let mark = icon.mark {  // FR-600; the working dot is spec 002 FR-132
                    Image(systemName: mark).font(.system(size: mark == "circle.fill" ? 5 : 7, weight: .bold))
                }
            }
            .accessibilityLabel(icon.spoken)
        }
        Window("Latchkey Activity", id: "activity") {
            ActivityView(model: delegate.model)
        }
        Settings {
            SettingsView(model: delegate.model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel()
    private let presence = WindowPresence()
    private var terminateSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // FR-078: opened from the disk image or Downloads, the app first offers to move itself into
        // Applications (replacing an older copy there, which it quits); the copy there starts
        // instead, and this one quits, also when the Owner chooses Quit.
        if AppLocation.needsMove(Bundle.main.bundleURL) {
            if !AppLocation.offerMove() {
                NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
            }
            return
        }
        // Alone, as nearly always: start at once, before any link the app was opened with arrives.
        guard SingleCopy.others().isEmpty else {
            Task {
                // Before anything is touched: no connection, no keep-awake, no quit steps (FR-207).
                if await SingleCopy.anotherStays() {
                    AppModel.log.notice("Another copy of Latchkey is running; this one quits")
                    exit(0)
                }
                begin()
            }
            return
        }
        begin()
    }

    private func begin() {
        quitCleanlyOnSIGTERM()
        UNUserNotificationCenter.current().delegate = self
        model.updates.watchChecks { [presence] in presence.checkingForUpdates = $0 }  // FR-616b
        model.start()
    }

    /// A click on "… is off" opens setup at what's missing (FR-626); other notices just bring
    /// the app forward, as before.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let category = response.notification.request.content.categoryIdentifier
        guard category == PermissionLoss.category else { return }
        await MainActor.run { model.showSetup() }
    }

    /// The installer (macos/scripts/install.sh) quits the app with SIGTERM; quit as if from the
    /// menu, so the relay is told and sleep is restored.
    private func quitCleanlyOnSIGTERM() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [model] in
            MainActor.assumeIsolated { model.endedByTheSystem = true }
            EventLog.shared.record(.app, "SIGTERM: quitting")
            // Not from inside this main-queue block: terminate's wait for the shutdown would run
            // nested in it, and the main queue (which the shutdown needs) would never run again.
            NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
        }
        source.resume()
        terminateSignal = source
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(model.open)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: kAEQuitReason) != nil {
            model.endedByTheSystem = true  // a logout, restart or shutdown
        }
        // Names the calls running, which the shutdown records as cut off (FR-666).
        EventLog.shared.record(.app, model.inFlight.quitLine)
        // Quit within 6 s even if a step hangs (Constitution II); the helper restores sleep by
        // itself when the app goes away.
        let done = QuitOnce { sender.reply(toApplicationShouldTerminate: true) }
        Task {
            await model.shutdown()
            EventLog.shared.record(.app, "Quit: the relay was told and sleep restored")
            done.fire()
        }
        Task {
            try? await Task.sleep(for: .seconds(6))
            EventLog.shared.record(.app, "Quit: shutdown took too long; quitting anyway", error: true)
            done.fire()
        }
        return .terminateLater
    }
}

/// Runs its action once, whichever caller comes first (quit finished, or the deadline).
@MainActor
final class QuitOnce {
    private var action: (() -> Void)?
    init(_ action: @escaping () -> Void) { self.action = action }
    func fire() {
        action?()
        action = nil
    }
}

/// Shows Latchkey in the Dock and in Cmd-Tab while one of its windows is open, and goes back to
/// menu bar only when the last one closes (the usual pattern for menu bar apps; FR-079).
///
/// A check for updates the Owner started counts as an open window until it ends (FR-616b): Sparkle
/// closes its progress window before it opens the next one, and an app that leaves the Dock in
/// between is no longer the active app, so the next window opens behind the others.
@MainActor
final class WindowPresence {
    private var observers: [NSObjectProtocol] = []
    private let standIn: (any WindowFront)?
    /// Read when needed: at `init` the app may not exist yet, and asking for it would make one too early.
    private var app: any WindowFront { standIn ?? NSApp }
    /// The Owner's check for updates is running, from their click until Sparkle is done with it.
    var checkingForUpdates = false {
        didSet { if checkingForUpdates != oldValue { update(closing: nil) } }
    }

    init(app: (any WindowFront)? = nil, center nc: NotificationCenter = .default) {
        standIn = app
        for name in [
            NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification,
        ] {
            observers.append(
                nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let closing = name == NSWindow.willCloseNotification ? note.object as? NSWindow : nil
                    let key = name == NSWindow.didBecomeKeyNotification ? note.object as? NSWindow : nil
                    MainActor.assumeIsolated {
                        // With "Show All Activity chosen", tells a window slow to open from one that
                        // opened behind another app's (FR-616a).
                        if key?.title == "Latchkey Activity" {
                            Diagnostics.activity.notice("Activity window in front (app active: \(NSApp.isActive))")
                        }
                        self?.update(closing: closing)
                    }
                })
        }
    }

    private func update(closing: NSWindow?) {
        let open = checkingForUpdates || app.ordinaryWindows.contains { $0 !== closing }
        guard app.isRegular != open else { return }
        // Tells, for a window that opened behind another app's, whether Latchkey left the Dock before it.
        Diagnostics.activity.notice(
            "In the Dock: \(open) (checking for updates: \(self.checkingForUpdates), app active: \(NSApp.isActive))")
        if open {
            app.becomeRegular()
            app.activate()
        } else {
            app.becomeMenuBarOnly()
        }
    }
}

/// What showing a window needs of the app.
@MainActor
protocol WindowFront {
    /// The app's windows on screen, without panels and menus.
    var ordinaryWindows: [NSWindow] { get }
    /// In the Dock and Cmd-Tab (FR-079).
    var isRegular: Bool { get }
    func becomeRegular()
    func becomeMenuBarOnly()
    func activate()
}

extension WindowFront {
    /// Opens a window the Owner chose in the menu, in front of the app they are in (FR-616a).
    /// Regular first: macOS refuses to activate an app that lives only in the menu bar, and the
    /// window then opens behind the active app's, in neither the Dock nor Cmd-Tab. It can refuse a
    /// regular app too, so the new window is also ordered front whether or not the app is active.
    func showInFront(_ open: () -> Void) {
        let before = ordinaryWindows
        becomeRegular()
        activate()
        open()
        for window in ordinaryWindows where !before.contains(window) { window.orderFrontRegardless() }
    }
}

extension NSApplication: WindowFront {
    var ordinaryWindows: [NSWindow] {
        windows.filter { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
    }

    var isRegular: Bool { activationPolicy() == .regular }
    func becomeRegular() { setActivationPolicy(.regular) }
    func becomeMenuBarOnly() { setActivationPolicy(.accessory) }
}
