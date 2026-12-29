import Foundation

/// Latchkey's import folder (spec 013 FR-1301, FR-1303): a `.csv` saved there, by the
/// one-touch export or by the Owner, is read once it stops changing, replaces every copy when the
/// whole file reads, and is overwritten and deleted at once either way.
enum SignInImport {
    enum Outcome: Equatable, Sendable {
        case imported(count: Int, codes: Int)
        case notAnExport
        case failed(String)
    }

    /// A file that was taken in: how it ended, and whether the file is gone, as checked.
    struct Taken: Equatable, Sendable {
        let outcome: Outcome
        let deleted: Bool

        /// The notification's title.
        var title: String {
            if case .imported = outcome { "Passwords Imported" } else { "Passwords Not Imported" }
        }

        /// The notification's text, also shown in Settings and setup.
        var told: String {
            let file =
                deleted
                ? "The exported file was deleted."
                : "The exported file couldn’t be deleted. It’s in the folder \(SignInImport.folder.path)."
            return switch outcome {
            case .imported(let count, _):
                "\(count.formatted()) \(count == 1 ? "password is" : "passwords are") ready to use. \(file)"
            case .notAnExport:
                "The file wasn’t an export from Passwords. The passwords from before were kept. \(file)"
            case .failed(let why):
                "The new passwords couldn’t be saved: \(why). The ones from before were kept. \(file)"
            }
        }
    }

    /// The menu's line: how many passwords Latchkey holds and how old they are (FR-1308).
    static func age(count: Int, imported: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let when = day(imported, now: now, calendar: calendar)
        return "\(count.formatted()) \(count == 1 ? "Password" : "Passwords"), Imported \(when)"
    }

    /// The menu's line while the latest import is one that failed (FR-1309).
    static func failure(at failed: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        "Password Import Failed \(day(failed, now: now, calendar: calendar))"
    }

    private static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        let days =
            calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
            ).day ?? 0
        return switch days {
        case ...0: "Today at \(date.formatted(date: .omitted, time: .shortened))"
        case 1: "Yesterday"
        default: "\(days) Days Ago"
        }
    }

    private static let failedKey = "signInImportFailed"

    /// When the latest import failed; nil once one worked (FR-1309).
    static func failed(_ defaults: UserDefaults = .standard) -> Date? {
        defaults.object(forKey: failedKey) as? Date
    }

    /// Keeps how the latest import ended, also over a restart (FR-1309).
    static func remember(_ outcome: Outcome, at now: Date = Date(), _ defaults: UserDefaults = .standard) {
        if case .imported = outcome { forgetFailure(defaults) } else { defaults.set(now, forKey: failedKey) }
    }

    static func forgetFailure(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: failedKey)
    }

    static var folder: URL {
        AppIdentity.current.supportDirectory.appending(path: "Sign-in Import", directoryHint: .isDirectory)
    }

    /// Makes the folder: only the Owner's account can open it, and Time Machine leaves it out.
    static func prepare(_ folder: URL = folder) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        var url = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    /// Takes in every `.csv` in the folder that hasn't changed for half a second; how each ended.
    /// `stuck`: the files taken in before that couldn't be deleted (`identity`). Deleting them is
    /// tried again, and they are never taken in again.
    static func check(
        folder: URL = folder, store: SignInStore = .shared, now: Date = Date(), stuck: inout Set<String>,
        taken: (String) -> Void = { _ in }
    ) -> [Taken] {
        let fm = FileManager.default
        guard
            let names = try? fm.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
        else { return [] }
        var out: [Taken] = []
        var still: Set<String> = []
        defer { stuck = still }
        for url in names where url.pathExtension.lowercased() == "csv" {
            if let id = identity(url), stuck.contains(id) {
                if !wipe(url), let id = identity(url) { still.insert(id) }
                continue
            }
            let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let changed, now.timeIntervalSince(changed) >= 0.5 else { continue }
            let outcome = take(url, store: store, now: now)
            let one = Taken(outcome: outcome, deleted: wipe(url))
            if !one.deleted, let id = identity(url) { still.insert(id) }
            out.append(one)
            taken(url.lastPathComponent)
        }
        return out
    }

    /// Tells a file from another one saved under its name later: its name, number and date.
    private static func identity(_ url: URL) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
            let number = a[.systemFileNumber] as? NSNumber, let changed = a[.modificationDate] as? Date
        else { return nil }
        return "\(url.lastPathComponent) \(number) \(changed.timeIntervalSince1970)"
    }

    private static func take(_ url: URL, store: SignInStore, now: Date) -> Outcome {
        guard let data = try? Data(contentsOf: url) else { return .failed("the file couldn't be read") }
        let logins: [SavedSignIn]
        do { logins = try PasswordsCSV.parse(data) } catch { return .notAnExport }
        do { try store.replace(with: logins, at: now) } catch {
            return .failed("the Keychain refused it: \(error.localizedDescription)")
        }
        return .imported(count: logins.count, codes: logins.filter { $0.otp != nil }.count)
    }

    /// Overwrites the file with zeros, then deletes it; whether it is gone.
    static func wipe(_ url: URL) -> Bool {
        if let h = try? FileHandle(forWritingTo: url) {
            let size = (try? h.seekToEnd()) ?? 0
            try? h.seek(toOffset: 0)
            try? h.write(contentsOf: Data(count: Int(size)))
            try? h.synchronize()
            try? h.close()
        }
        try? FileManager.default.removeItem(at: url)
        return !FileManager.default.fileExists(atPath: url.path)
    }
}
