import Contacts
import Foundation
import Testing

@testable import Latchkey

/// What Calendar, Reminders, Contacts, and Location & Maps share (spec 007 "Common"): their
/// levels, their macOS permissions, and what the Owner is told about each change. Everything in
/// memory; the Owner's real calendars, reminders, contacts, and location are never touched.
@MainActor @Suite struct PersonalDataTests {
    static let pim = [
        CapabilityRegistry.calendar, CapabilityRegistry.reminders, CapabilityRegistry.contacts,
        CapabilityRegistry.location,
    ]

    func capability(_ id: String) throws -> Capability {
        try #require(AppModel.makeCapabilities().first { $0.id == id })
    }

    // Validates: FR-741
    @Test func levelsAndStartingFullyOn() throws {
        for id in [CapabilityRegistry.calendar, CapabilityRegistry.reminders, CapabilityRegistry.contacts] {
            let c = try capability(id)
            #expect(c.levels == [.off, .readOnly, .readWrite], "\(id)")
            #expect(c.levels.map(c.title(for:)) == ["Off", "Read Only", "Read & Write"], "\(id)")
        }
        let location = try capability(CapabilityRegistry.location)
        #expect(location.levels.map(location.title(for:)) == ["Off", "On"])
        for id in Self.pim { #expect(CapabilityRegistry.defaultLevels[id] == .readWrite, "\(id) starts fully on") }
    }

    /// Read only offers no tool that changes anything; Location & Maps Off offers neither tool.
    // Validates: SC-703
    @Test func readOnlyHasNoChangingToolAndOffHasNone() throws {
        for id in [CapabilityRegistry.calendar, CapabilityRegistry.reminders, CapabilityRegistry.contacts] {
            let read = try capability(id).entries(at: .readOnly).map(\.tool)
            #expect(!read.isEmpty && read.allSatisfy { $0.annotations?.readOnlyHint == true }, "\(id)")
            #expect(!read.contains { $0.name.hasSuffix("_change") }, "\(id)")
            #expect(try capability(id).entries(at: .readWrite).contains { $0.tool.name.hasSuffix("_change") })
        }
        let location = try capability(CapabilityRegistry.location)
        #expect(location.entries(at: .off).isEmpty)
        #expect(location.entries(at: .readWrite).map(\.tool.name) == ["location_read", "maps_find"])
        let registry = CapabilityRegistry(
            capabilities: AppModel.makeCapabilities(),
            levels: [CapabilityRegistry.location: .off, CapabilityRegistry.calendar: .readOnly])
        #expect(registry.tools.map(\.name) == ["calendar_find"])
    }

    /// The four permissions are in setup and in the Permissions tab (with Control Contacts, for
    /// cards with a note); what the tools say without them is in MissingPermissionAnswerTests.
    // Validates: FR-742, FR-722a
    @Test func permissionsAreAskedInSetup() {
        let facts = ApprovalFacts(
            helper: true, fullDiskAccess: true, notes: .allowed, messages: .allowed, safari: .allowed,
            contacts: .denied, safariJavaScript: true, screenRecording: true, accessibility: true)
        let approvals = Approval.list(facts)
        for id in ["calendars", "reminders", "contacts", "contactsApp", "location"] {
            #expect(approvals.contains { $0.id == id }, "\(id) is in the Permissions tab")
        }
        #expect(approvals.first { $0.id == "calendars" }?.state == .missing)
        let steps = AppModel().setupSteps.map(\.0)
        for step in ["contacts", "calendars", "reminders", "location", "app control"] {
            #expect(steps.contains(step), "\(step) is a setup step")
        }
    }

    /// Every change Claude makes names what it changed, and that name is its notification
    /// (CapabilityTests.onlyChangesThatWorkedAreNotified). Every call, change or not, goes into
    /// the activity log (ActivityLogTests).
    // Validates: FR-743
    @Test func everyChangeIsNamedForItsNotification() async throws {
        let events = FakeEvents()
        let contacts = FakeContacts()
        let zone: CalendarCapability.Zone = { .current }
        let entries =
            CalendarCapability.writeTools(backend: events, zone: zone)
            + RemindersCapability.writeTools(backend: events, zone: zone)
            + ContactsCapability.writeTools(
                backend: contacts, memory: ContactsMemory(settle: .zero), app: FakeContactsApp().app)
        func call(_ tool: String, _ args: [String: JSONValue]) async throws -> ToolResult {
            try await #require(entries.first { $0.tool.name == tool }).handler(.object(args))
        }
        events.stored.append(
            EventInfo(
                identifier: "I1", title: "Board meeting", start: Date(timeIntervalSince1970: 1_793_140_200),
                end: Date(timeIntervalSince1970: 1_793_143_800), allDay: false, calendar: "Home", calendarID: "C-HOME",
                attendees: [Attendee(name: "Sam", email: "sam@example.com", status: "not answered", isOwner: true)],
                organizer: "Sarah", ownEvent: false, canRespond: true))
        let invitation = events.stored[0].id
        let s = JSONValue.string
        let changes: [(String, [String: JSONValue], String)] = [
            (
                "calendar_change", ["action": s("create"), "title": s("Dentist"), "start": s("2026-10-27T15:00")],
                "Dentist"
            ),
            ("calendar_change", ["action": s("respond"), "id": s(invitation), "answer": s("accept")], "Board meeting"),
            ("reminders_change", ["action": s("create"), "title": s("Buy milk")], "Buy milk"),
            ("reminders_change", ["action": s("update"), "id": s("R1"), "title": s("Oat milk")], "Oat milk"),
            ("reminders_change", ["action": s("complete"), "id": s("R1")], "Oat milk"),
            ("reminders_change", ["action": s("uncomplete"), "id": s("R1")], "Oat milk"),
            ("reminders_change", ["action": s("delete"), "id": s("R1")], "Oat milk"),
            ("reminders_change", ["action": s("create_list"), "title": s("Packing")], "Packing"),
            (
                "reminders_change", ["action": s("delete_list"), "list": s("Packing"), "reminder_count": .number(0)],
                "Packing"
            ),
            ("contacts_change", ["action": s("create"), "given_name": s("Ann"), "family_name": s("Lee")], "Ann Lee"),
            ("contacts_change", ["action": s("update"), "id": s("P1"), "phones": .array([s("555 1")])], "Sarah Smith"),
            ("contacts_change", ["action": s("create_group"), "name": s("Book club")], "Book club"),
            ("contacts_change", ["action": s("add_to_group"), "group": s("Book club"), "id": s("P2")], "Book club"),
            (
                "contacts_change", ["action": s("remove_from_group"), "group": s("Book club"), "id": s("P2")],
                "Book club"
            ),
            (
                "contacts_change", ["action": s("rename_group"), "group": s("Book club"), "name": s("Readers")],
                "Readers"
            ),
            ("contacts_change", ["action": s("delete_group"), "group": s("Readers")], "Readers"),
            ("contacts_change", ["action": s("delete"), "id": s("P2")], "Sarah Jones"),
        ]
        for (tool, args, subject) in changes {
            let r = try await call(tool, args)
            #expect(!r.isError, "\(tool) \(args): \(resultText(r))")
            let activity = try #require(r.activity, "\(tool) \(args) names no change")
            #expect(activity.contains(subject), "\(activity)")
            #expect(Notifier.bodies(for: r) == [activity])
        }
        let moved = try await call(
            "calendar_change", ["action": s("update"), "id": s(events.stored[1].id), "title": s("Dentist (moved)")])
        #expect(moved.activity == "Claude changed “Dentist (moved)” in Home")
        let deleted = try await call("calendar_change", ["action": s("delete"), "id": s(events.stored[1].id)])
        #expect(deleted.activity?.contains("Dentist (moved)") == true)
    }

    /// Turning Contacts off removes only the Contacts tools; Messages, which shows names from
    /// Contacts whenever macOS allows it, keeps every tool.
    // Validates: FR-745
    @Test func theContactsSwitchControlsOnlyTheContactsTools() {
        let all = AppModel.makeCapabilities()
        var on = CapabilityRegistry.defaultLevels
        var off = on
        off[CapabilityRegistry.contacts] = .off
        on[CapabilityRegistry.contacts] = .readWrite
        let withContacts = CapabilityRegistry(capabilities: all, levels: on).tools.map(\.name)
        let without = CapabilityRegistry(capabilities: all, levels: off).tools.map(\.name)
        #expect(withContacts.filter { !$0.hasPrefix("contacts_") } == without)
        #expect(without.contains("messages_send") && without.contains("messages_read"))
        #expect(!without.contains { $0.hasPrefix("contacts_") })
    }
}

/// A tool without its permission says at once what to turn on. It measures time, so it runs
/// alone (scripts/timing-suites.txt) and off the main actor: beside the whole unit suite on the
/// Mac runner, in a main-actor suite that had just made an AppModel, one answer took 8 s
/// (2026-11-29).
@Suite struct MissingPermissionAnswerTests {
    // Validates: FR-742, SC-704
    @Test func withoutAPermissionToolsSayWhatToTurnOnAtOnce() async throws {
        let events = FakeEvents()
        events.access = false
        let contacts = FakeContacts()
        contacts.access = false
        let places = FakePlaces()
        places.access = .denied
        let zone: CalendarCapability.Zone = { .current }
        let tools =
            CalendarCapability.readTools(backend: events, zone: zone)
            + CalendarCapability.writeTools(backend: events, zone: zone)
            + RemindersCapability.readTools(backend: events, zone: zone)
            + RemindersCapability.writeTools(backend: events, zone: zone)
            + ContactsCapability.readTools(backend: contacts, memory: ContactsMemory(settle: .zero))
            + ContactsCapability.writeTools(
                backend: contacts, memory: ContactsMemory(settle: .zero), app: FakeContactsApp().app)
            + LocationCapability.tools(backend: places, zone: zone).filter { $0.tool.name == "location_read" }
        let named = [
            "calendar_find": "Calendars", "calendar_change": "Calendars", "reminders_find": "Reminders",
            "reminders_change": "Reminders", "contacts_find": "Contacts", "contacts_change": "Contacts",
            "location_read": "Location",
        ]
        #expect(Set(tools.map(\.tool.name)) == Set(named.keys))
        for entry in tools {
            let started = ContinuousClock.now
            let r = await entry.handler(.object(["action": .string("create"), "title": .string("X")]))
            let took = ContinuousClock.now - started
            let said = resultText(r)
            #expect(r.isError && said.contains("Settings → Permissions"), "\(entry.tool.name): \(said)")
            #expect(said.contains(named[entry.tool.name]!), "\(entry.tool.name) names the permission: \(said)")
            #expect(took < .seconds(2), "\(entry.tool.name) took \(took)")
        }
        #expect(events.lastDraft == nil && events.lastReminderDraft == nil && contacts.lastDraft == nil)
    }
}
