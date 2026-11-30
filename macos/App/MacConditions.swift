import AppKit
import CoreGraphics
import Foundation

/// The Mac's state when an app didn't answer Latchkey (FR-494): what macOS's own log showed for
/// the reports of 2026-11-29 (lid closed, no display on, unlocked, memory pressure, Safari running
/// for a day), which Latchkey's log didn't say. Only Latchkey's own words and numbers: no window
/// title, address, or name.
struct MacConditions: Equatable, Sendable {
    /// nil on a Mac without a lid.
    var lidClosed: Bool?
    var activeDisplays: Int
    /// Connected displays, asleep ones included.
    var onlineDisplays: Int
    var locked: Bool
    /// kern.memorystatus_vm_pressure_level: 1 normal, 2 warning, 4 critical; nil if unreadable.
    var memoryPressure: Int?
    /// The app's process, and how long it has run; nil when it isn't running.
    var appPID: Int32?
    var appRunning: Duration?

    /// "lid closed; 0 of 1 displays on; unlocked; memory pressure warning; the app is process
    /// 26033, running 1 day 2 hours".
    var line: String {
        let lid = lidClosed.map { $0 ? "lid closed" : "lid open" } ?? "no lid"
        let pressure =
            switch memoryPressure {
            case 1: "memory pressure normal"
            case 2: "memory pressure warning"
            case 4: "memory pressure critical"
            case let n?: "memory pressure level \(n)"
            case nil: "memory pressure unknown"
            }
        let app =
            appPID.map { pid in
                "the app is process \(pid)" + (appRunning.map { ", running \(Self.words($0))" } ?? "")
            } ?? "the app isn't running"
        return
            "\(lid); \(activeDisplays) of \(onlineDisplays) displays on; \(locked ? "locked" : "unlocked"); \(pressure); \(app)"
    }

    /// "1 day 2 hours", "3 hours 5 minutes", "4 minutes", "20 seconds".
    static func words(_ d: Duration) -> String {
        let s = Int(d.components.seconds)
        func n(_ v: Int, _ unit: String) -> String { "\(v) \(unit)\(v == 1 ? "" : "s")" }
        let (days, hours, minutes) = (s / 86_400, s % 86_400 / 3_600, s % 3_600 / 60)
        if days > 0 { return n(days, "day") + (hours > 0 ? " " + n(hours, "hour") : "") }
        if hours > 0 { return n(hours, "hour") + (minutes > 0 ? " " + n(minutes, "minute") : "") }
        if minutes > 0 { return n(minutes, "minute") }
        return n(s, "second")
    }

    /// Read now, for the app with `bundleID`. Every call here is safe off the main thread.
    static func now(app bundleID: String?) -> MacConditions {
        let screen = SystemScreen()
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let pressure =
            sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? Int(level) : nil
        let running = bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
        return MacConditions(
            lidClosed: PowerReader.lidClosed(), activeDisplays: screen.displays().count,
            onlineDisplays: screen.connectedCount(), locked: screen.isLocked(), memoryPressure: pressure,
            appPID: running?.processIdentifier,
            appRunning: running?.launchDate.map { .seconds(Int(Date().timeIntervalSince($0))) })
    }
}
