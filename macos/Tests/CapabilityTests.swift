import Foundation
import Testing

@testable import Latchkey

@Suite struct CapabilityTests {
    static let readTool = Tool.make("demo_read", title: "Read", description: "Reads.", readOnly: true)
    static let writeTool = Tool.make(
        "demo_write", title: "Write", description: "Writes.", readOnly: false, destructive: true)

    static func registry(_ level: AccessLevel) -> CapabilityRegistry {
        let cap = Capability(
            id: "demo", title: "Demo", summary: "",
            readTools: [ToolEntry(tool: readTool, handler: { _ in .text("read") })],
            writeTools: [ToolEntry(tool: writeTool, handler: { _ in .text("wrote") })])
        return CapabilityRegistry(capabilities: [cap], levels: ["demo": level])
    }

    // Validates: FR-060
    @Test func levelsDecideWhichToolsExist() {
        #expect(Self.registry(.off).tools.isEmpty, "Constitution III")
        #expect(Self.registry(.readOnly).tools.map(\.name) == ["demo_read"])
        #expect(Self.registry(.readWrite).tools.map(\.name) == ["demo_read", "demo_write"])
    }

    // Validates: FR-060
    @Test func toolsOutsideTheLevelCannotBeCalled() async {
        let result = await Self.registry(.readOnly).call(tool: "demo_write", arguments: .object([:]))
        #expect(result.isError)
        let ok = await Self.registry(.readWrite).call(tool: "demo_write", arguments: .object([:]))
        #expect(!ok.isError)
    }

    @Test func everyToolDeclaresBothHints() {
        // Claude requires readOnlyHint and destructiveHint on every tool.
        for tool in [Self.readTool, Self.writeTool] {
            #expect(tool.annotations?.readOnlyHint != nil)
            #expect(tool.annotations?.destructiveHint != nil)
        }
    }

    @MainActor @Test func everyCapabilityIsRegistered() {
        #expect(AppModel.makeCapabilities().map(\.id) == CapabilityRegistry.all)
    }

    @Test func everythingStartsFullyOn() {
        // Spec 002 FR-121, specs 003–006 (decided 2026-10-22).
        #expect(Set(CapabilityRegistry.defaultLevels.keys) == Set(CapabilityRegistry.all))
        #expect(CapabilityRegistry.defaultLevels.values.allSatisfy { $0 == .readWrite })
    }

    /// A change's activity is its notification; a change that failed posts none, and what a call
    /// also did (iCloud's copies deleted) is told even when the call failed.
    // Validates: FR-743
    @Test func onlyChangesThatWorkedAreNotified() {
        var done = ToolResult.text("Done.")
        done.activity = "Claude added “Dentist” to Home"
        #expect(Notifier.bodies(for: done) == ["Claude added “Dentist” to Home"])
        #expect(Notifier.bodies(for: .text("Read.")).isEmpty, "a read changes nothing")
        var failed = ToolResult.text("No", isError: true)
        failed.activity = "Claude changed X"
        #expect(Notifier.bodies(for: failed).isEmpty, "a change that failed isn't notified")
        failed.alsoDone = "Also deleted iCloud's leftover copies"
        #expect(Notifier.bodies(for: failed) == ["Also deleted iCloud's leftover copies"])
    }

    @Test func activityTitles() {
        let e = Activity(
            at: Date(), tool: "notes_create", arguments: "{}", result: "{}", isError: true, durationMS: 3)
        #expect(ActivityFormat.title(e).hasSuffix("Notes: create (failed)"))
        #expect(ActivityFormat.clip(String(repeating: "x", count: 200)).count == 80)
    }
}

// The requirements this file's tests cite (docs/requirements/; script/process-check).
// Validates: FR-121
