import Foundation
import Testing

@testable import Latchkey

/// Setup opens only for steps macOS has said are not done; "not known yet" never opens it
/// (spec 001 FR-621; 2026-10-27 the window opened over a finished setup).
@Suite struct SetupDecisionTests {
    @Test func unknownIsNeverMissing() {
        let launching: [(String, SetupStep)] = [("connect", .done), ("location", .unknown)]
        #expect(SetupDecision.missing(launching).isEmpty)
        #expect(!SetupDecision.settled(launching))
        #expect(SetupDecision.unknown(launching) == ["location"])

        let settled: [(String, SetupStep)] = [("connect", .done), ("location", .missing), ("calendars", .done)]
        #expect(SetupDecision.missing(settled) == ["location"])
        #expect(SetupDecision.settled(settled))
    }

    /// Location's permission comes from Core Location's callback, so a launch reads "unknown",
    /// shown as Checking… and never as Not Allowed.
    @Test func locationNotKnownYetShowsAsChecking() {
        var facts = ApprovalFacts(
            helper: true, fullDiskAccess: true, notes: .allowed, messages: .allowed, safari: .allowed,
            contacts: .authorized, safariJavaScript: true, screenRecording: true, accessibility: true)
        facts.location = .unknown
        #expect(Approval.list(facts).first { $0.id == "location" }?.state == .checking)
        facts.location = .notAsked
        #expect(Approval.list(facts).first { $0.id == "location" }?.state == .missing)
    }

    @Test func coreLocationStatesMapToAccess() {
        #expect(AppleMapsBackend.access(.authorizedAlways, servicesOn: true) == .allowed)
        #expect(AppleMapsBackend.access(.notDetermined, servicesOn: true) == .notAsked)
        #expect(AppleMapsBackend.access(.denied, servicesOn: true) == .denied)
        #expect(AppleMapsBackend.access(.authorizedAlways, servicesOn: false) == .servicesOff)
    }

    /// Spec 013 FR-1302: the sign-ins step may be skipped; no setup step is about sign-ins, so
    /// Latchkey holding none never counts as missing setup or opens the window again.
    // Validates: FR-1302
    @MainActor @Test func signInsAreNeverMissingSetup() {
        let model = AppModel()
        model.showEverythingAllowed()
        #expect(!model.setupSteps.contains { $0.0.localizedCaseInsensitiveContains("sign") }, "\(model.setupSteps)")
        #expect(!model.missingSetup.contains { $0.localizedCaseInsensitiveContains("sign") })
    }
}

// The requirements this file's tests cite (docs/requirements/; script/process-check).
// Validates: FR-621
