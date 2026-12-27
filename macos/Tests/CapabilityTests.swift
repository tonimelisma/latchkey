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

    /// For every capability of the app, Off offers none of its tools and Read only none that
    /// changes anything; Notes, Messages, and Files have all three levels.
    // Validates: FR-120, SC-103, SC-203, FR-209
    @MainActor @Test func theLevelsExcludeTheirToolsFromTheList() {
        let all = AppModel.makeCapabilities()
        for c in all {
            for level in c.levels {
                var levels = CapabilityRegistry.defaultLevels
                levels[c.id] = level
                let names = Set((c.readTools + c.writeTools).map(\.tool.name))
                let offered = CapabilityRegistry(capabilities: all, levels: levels).tools.filter {
                    names.contains($0.name)
                }
                switch level {
                case .off: #expect(offered.isEmpty, "\(c.id) off")
                case .readOnly:
                    let readNames = c.readTools.map(\.tool.name)
                    #expect(offered.map(\.name) == readNames, "\(c.id) read only")
                    #expect(offered.allSatisfy { $0.annotations?.readOnlyHint == true }, "\(c.id) read only")
                case .readWrite: #expect(offered.map(\.name) == c.entries(at: .readWrite).map(\.tool.name), "\(c.id)")
                }
            }
        }
        for id in [CapabilityRegistry.notes, CapabilityRegistry.messages, CapabilityRegistry.files] {
            #expect(all.first { $0.id == id }?.levels == [.off, .readOnly, .readWrite], "\(id)")
        }
    }

    /// Every tool the app can offer keeps the rules the relay holds it to.
    // Validates: FR-637a
    @MainActor @Test(arguments: [AccessLevel.readOnly, .readWrite])
    func everyToolTheAppCanOfferKeepsTheRelaysRules(_ level: AccessLevel) throws {
        let tools = AppModel.makeCapabilities().flatMap { $0.allowed(at: level) }.map(\.tool)
        try AgentMessage.validate(tools: tools)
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

    // Validates: FR-121, FR-209
    @Test func everythingStartsFullyOn() {
        // Spec 002 FR-121, specs 003–006 (decided 2026-10-22).
        #expect(Set(CapabilityRegistry.defaultLevels.keys) == Set(CapabilityRegistry.all))
        #expect(CapabilityRegistry.defaultLevels.values.allSatisfy { $0 == .readWrite })
    }

    /// A change's activity is its notification; a change that failed posts none, and what a call
    /// also did (iCloud's copies deleted) is told even when the call failed.
    // Validates: FR-743, FR-130, FR-208
    @Test func onlyChangesThatWorkedAreNotified() {
        var done = ToolResult.text("Done.")
        done.activity = "Your AI added “Dentist” to Home"
        #expect(Notifier.bodies(for: done) == ["Your AI added “Dentist” to Home"])
        #expect(Notifier.bodies(for: .text("Read.")).isEmpty, "a read changes nothing")
        var failed = ToolResult.text("No", isError: true)
        failed.activity = "Your AI changed X"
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
