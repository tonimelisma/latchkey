import Foundation
import Testing

@testable import Latchkey

/// What the app's code and its built bundle promise, read from the source and from the test host
/// (a Debug build of the app, with the same Info.plist and build settings as the installed one).
@Suite struct AppConfigurationTests {
    static let macos = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// Every Swift file of the app, its shared code, and the keep-awake helper.
    static func sources() throws -> [(name: String, text: String)] {
        try ["App", "Shared", "Helper"].flatMap { folder -> [(name: String, text: String)] in
            let root = macos.appending(path: folder)
            let files =
                FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            return try files.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
        }
    }

    static func uses(_ pattern: Regex<Substring>) throws -> [String] {
        try sources().filter { $0.text.contains(pattern) }.map(\.name)
    }

    /// The Mac only dials out: nothing in the app opens a listening socket, and it has no server
    /// entitlement. Its one connection is the WebSocket it opens to the relay.
    // Validates: FR-002
    @Test func theAppNeverListens() throws {
        #expect(try Self.uses(/NWListener|\bbind\(|\blisten\(|CFSocketCreate|NSSocketPort|SocketPort\(|accept\(/) == [])
        let entitlements = try String(
            contentsOf: Self.macos.appending(path: "App/Latchkey.entitlements"), encoding: .utf8)
        #expect(!entitlements.contains("com.apple.security.network.server"))
        #expect(try Self.uses(/webSocketTask\(with:/) == ["RelayConnection.swift"])
    }

    /// Keep-awake holds off system sleep only: no assertion that keeps the display on and no
    /// declared user activity, so the Mac still locks itself when idle.
    // Validates: FR-661
    @Test func nothingKeepsTheMacFromLocking() throws {
        #expect(
            try Self.uses(
                /PreventUserIdleDisplaySleep|NoDisplaySleep|PreventDisplaySleep|IOPMAssertionDeclareUserActivity|UserIsActive|caffeinate/
            ) == [])
        let assertions = try Self.sources().flatMap {
            $0.text.matches(of: /kIOPMAssertionType\w+/).map { String($0.output) }
        }
        #expect(Set(assertions) == ["kIOPMAssertionTypePreventUserIdleSystemSleep"])
    }

    /// The only privileged part, the keep-awake helper, is a launch daemon registered through
    /// SMAppService, which macOS approves in System Settings; nothing asks for an administrator's
    /// password or runs anything as root another way.
    // Validates: FR-073
    @Test func privilegesGoThroughSMAppService() throws {
        #expect(
            try Self.uses(
                /AuthorizationExecuteWithPrivileges|AuthorizationCreate|SMJobBless|with administrator privileges|\bsudo\b|setuid\(/
            ) == [])
        #expect(try Self.uses(/SMAppService\.daemon\(/).contains("KeepAwakeController.swift"))
    }

    /// Apple silicon only, from macOS 26 (the previous major release; 27 is current).
    // Validates: FR-075
    @Test func appleSiliconAndThePreviousMacOS() throws {
        #expect(Bundle.main.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String == "26.0")
        #expect(Bundle.main.executableArchitectures == [NSNumber(value: NSBundleExecutableArchitectureARM64)])
        let project = try String(contentsOf: Self.macos.appending(path: "project.yml"), encoding: .utf8)
        #expect(project.contains("    ARCHS: arm64\n"))
    }

    /// Updates are checked against Latchkey's own EdDSA key (no Developer ID), from the feed CI
    /// publishes with each release.
    // Validates: FR-072
    @Test func updatesAreSignedWithLatchkeysOwnKey() throws {
        let key = try #require(Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)
        #expect(Data(base64Encoded: key)?.count == 32, "an Ed25519 public key")
        #expect(
            Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
                == "https://github.com/tonimelisma/latchkey/releases/latest/download/appcast.xml")
    }

    /// Sparkle looks every hour and downloads a newer release without asking or showing anything.
    // Validates: FR-072a
    @Test func updatesAreLookedForHourlyAndFetchedQuietly() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUEnableAutomaticChecks") as? Bool == true)
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUAutomaticallyUpdate") as? Bool == true)
        #expect(Bundle.main.object(forInfoDictionaryKey: "SUScheduledCheckInterval") as? Int == 3600)
    }
}
