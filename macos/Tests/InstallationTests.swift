import AuthenticationServices
import Foundation
import Testing

@testable import Latchkey

@Suite struct InstallationTests {
    @Test func offersToMoveOnlyOutsideApplications() {
        let release = AppIdentity.release
        #expect(!AppLocation.needsMove(URL(fileURLWithPath: "/Applications/Latchkey.app"), identity: release))
        #expect(!AppLocation.needsMove(URL(fileURLWithPath: "/Users/t/Applications/Latchkey.app"), identity: release))
        #expect(AppLocation.needsMove(URL(fileURLWithPath: "/Users/t/Downloads/Latchkey.app"), identity: release))
        #expect(
            AppLocation.needsMove(URL(fileURLWithPath: "/Volumes/Latchkey/Latchkey.app"), identity: release),
            "the disk image")
        #expect(
            !AppLocation.needsMove(
                URL(fileURLWithPath: "/x/build/DerivedData/Build/Products/Debug/Latchkey.app"), identity: release))
    }

    /// Regression (2026-11-26, spec 016 FR-1607): a development build ("Latchkey Dev", also named
    /// Latchkey.app) started from Downloads or a scratch folder offered to move itself into
    /// Applications, and accepting removed the installed /Applications/Latchkey.app.
    @Test func aDevelopmentBuildNeverOffersToMoveOrReplacesTheInstalledApp() throws {
        // This test host is a development build: the default identity is its own.
        #expect(!AppLocation.needsMove(URL(fileURLWithPath: "/Users/t/Downloads/Latchkey.app")))
        #expect(!AppLocation.needsMove(URL(fileURLWithPath: "/tmp/scratch/Latchkey.app")))
        #expect(
            !AppLocation.needsMove(URL(fileURLWithPath: "/Users/t/Downloads/Latchkey.app"), identity: .development))

        let own = AppIdentity.release.bundleID
        #expect(AppLocation.mayReplace(existing: nil, own: own), "nothing there")
        #expect(AppLocation.mayReplace(existing: .some(own), own: own), "an older copy of the same app")
        #expect(!AppLocation.mayReplace(existing: .some(AppIdentity.development.bundleID), own: own))
        #expect(!AppLocation.mayReplace(existing: .some(own), own: AppIdentity.development.bundleID))
        #expect(!AppLocation.mayReplace(existing: .some(nil), own: own), "a folder without a bundle ID")

        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let app = base.appending(path: "Latchkey.app")
        #expect(AppLocation.bundleID(at: app) == nil)
        try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
        #expect(AppLocation.bundleID(at: app) == .some(nil))
        let plist: NSDictionary = ["CFBundleIdentifier": own]
        try plist.write(to: app.appending(path: "Contents/Info.plist"))
        #expect(AppLocation.bundleID(at: app) == .some(own))
    }

    @Test func recognizesTheTrash() {
        #expect(TrashWatcher.isInTrash("/Users/t/.Trash/Latchkey.app"))
        #expect(TrashWatcher.isInTrash("/Volumes/USB/.Trashes/501/Latchkey.app"))
        #expect(!TrashWatcher.isInTrash("/Applications/Latchkey.app"))
        #expect(!TrashWatcher.isInTrash("/Applications/Old Latchkey.app"))
    }

    @Test func noticesAMoveToTheTrash() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let bundle = base.appending(path: "Apps/Latchkey.app")
        let trash = base.appending(path: ".Trash")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let fired = Locked(false)
        let watcher = try #require(TrashWatcher(bundle: bundle) { fired.mutate { $0 = true } })
        try FileManager.default.moveItem(at: bundle, to: trash.appending(path: "Latchkey.app"))
        // Up to 15 s: macOS reports file moves later while other suites run (2026-10-29; 5 s was
        // too short once the WebKit suites of 2026-11-15 ran beside it).
        for _ in 0..<750 where !fired.value { try await Task.sleep(for: .milliseconds(20)) }
        #expect(fired.value)
        _ = watcher
    }

    @Test func ignoresAnOrdinaryMove() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let bundle = base.appending(path: "A/Latchkey.app")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: base.appending(path: "B"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let fired = Locked(false)
        let watcher = try #require(TrashWatcher(bundle: bundle) { fired.mutate { $0 = true } })
        try FileManager.default.moveItem(at: bundle, to: base.appending(path: "B/Latchkey.app"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(!fired.value)
        _ = watcher
    }

    // Validates: FR-026a, FR-077
    @Test func removesLocalData() throws {
        let support = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("log".utf8).write(to: support.appending(path: "trace.store"))
        // One fixed name: an emptied domain still leaves its file in Preferences, and a new name
        // per run piled up 60 of them.
        let suite = "net.melisma.latchkey.tests.uninstall"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(true, forKey: "keepAwakeEnabled")

        let cache = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)

        // Never real storage, even though the test app has its own identity (AppIdentity).
        var forgot = false
        var forgotTraceKey = false
        LocalData(
            supportDirectory: support, defaultsDomain: suite, defaults: defaults, forgetIdentity: { forgot = true },
            forgetTraceKey: { forgotTraceKey = true }, systemFolders: [cache]
        ).remove()
        #expect(forgot)
        #expect(forgotTraceKey, "the activity log's key goes too (FR-077, FR-026a)")
        #expect(!FileManager.default.fileExists(atPath: support.path))
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(UserDefaults(suiteName: suite)?.object(forKey: "keepAwakeEnabled") == nil)
    }

    @Test func readsTheKernelSleepFlag() {
        #expect(PowerReader.sleepDisabled() != nil, "IOPMrootDomain SleepDisabled is readable without privileges")
    }
}

// Validates: FR-050
@Suite struct PairingLinkTests {
    @Test func parsesCodeAndRelay() throws {
        let link = try #require(
            PairingFlow.parse(URL(string: "latchkey://paired?code=abc&relay=https%3A%2F%2Frelay.example.com")!))
        #expect(link.code == "abc")
        #expect(link.relay == URL(string: "https://relay.example.com"))
    }

    @Test func rejectsOtherLinks() {
        #expect(PairingFlow.parse(URL(string: "latchkey://paired")!) == nil, "no code")
        #expect(PairingFlow.parse(URL(string: "latchkey://other?code=abc")!) == nil)
        #expect(PairingFlow.parse(URL(string: "https://paired?code=abc")!) == nil)
    }

    @Test func refusesAPlainHTTPRelay() throws {
        let link = try #require(
            PairingFlow.parse(URL(string: "latchkey://paired?code=a&relay=http%3A%2F%2Fevil.example")!))
        #expect(link.relay == nil, "only https, or http on localhost")
    }

    @Test func replacementIsNotAnUninstall() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = dir.appending(path: "Latchkey.app/Contents")
        try FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
        #expect(!AppLocation.replaced(at: dir.appending(path: "Latchkey.app").path), "no bundle there")
        try FileManager.default.removeItem(at: dir.appending(path: "Latchkey.app"))
        try FileManager.default.copyItem(at: Bundle.main.bundleURL, to: dir.appending(path: "Latchkey.app"))
        #expect(AppLocation.replaced(at: dir.appending(path: "Latchkey.app").path), "a Latchkey took its place")
    }
}

@Suite struct PairingCallbackThreadTests {
    /// macOS calls the sign-in window's completion handler on a background thread. If the
    /// handler carried main-actor isolation, this call would trap (as 0.1.0 and 0.1.1 did).
    // Validates: FR-050
    @Test func completionHandlerRunsOffTheMainThread() async {
        let got = Locked<String?>(nil)
        let handler = PairingFlow.completionHandler { result in
            got.mutate { $0 = (try? result.get())?.absoluteString ?? "error" }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                handler(URL(string: "latchkey://paired?code=x"), nil)
                handler(nil, ASWebAuthenticationSessionError(.canceledLogin))
                done.resume()
            }
        }
        #expect(got.value == "error", "the second call (cancelled) is delivered too")
    }
}

// The requirements this file's tests cite (docs/requirements/; script/process-check).
// Validates: FR-1607
