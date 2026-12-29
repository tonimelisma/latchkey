import Foundation
import Testing

@testable import Latchkey

/// Spec 013: a file saved in Latchkey's import folder is taken in and deleted (FR-1301, FR-1303).
@Suite struct SignInImportTests {
    static func folder() throws -> URL {
        let f = FileManager.default.temporaryDirectory.appending(path: "signin-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    static func write(_ text: String, in folder: URL, age: TimeInterval = 5) throws -> URL {
        let url = folder.appending(path: "Passwords.csv")
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    static func check(_ folder: URL, _ store: SignInStore) -> [SignInImport.Taken] {
        var stuck: Set<String> = []
        return SignInImport.check(folder: folder, store: store, stuck: &stuck)
    }

    // Validates: FR-1301
    @Test func takesInAnExportAndDeletesIt() throws {
        let f = try Self.folder()
        let store = SignInStore(vault: MemoryVault())
        let file = try Self.write(SignInDataTests.csv, in: f)
        let outcomes = Self.check(f, store)
        #expect(outcomes == [.init(outcome: .imported(count: 3, codes: 1), deleted: true)])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.load().logins.count == 3)
    }

    // Validates: FR-1301, FR-1303
    @Test func aFileThatIsntAnExportIsDeletedAndKeepsTheOldCopies() throws {
        let f = try Self.folder()
        let store = SignInStore(vault: MemoryVault())
        try store.replace(with: [SignInStoreTests.a], at: Date())
        let file = try Self.write("not,a\nfile,at all\n", in: f)
        #expect(Self.check(f, store) == [.init(outcome: .notAnExport, deleted: true)])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.load().logins == [SignInStoreTests.a])
    }

    @Test func aFileStillBeingWrittenWaits() throws {
        let f = try Self.folder()
        let store = SignInStore(vault: MemoryVault())
        let file = try Self.write(SignInDataTests.csv, in: f, age: 0)
        #expect(Self.check(f, store).isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func otherFilesAreLeftAlone() throws {
        let f = try Self.folder()
        let other = f.appending(path: "notes.txt")
        try Data("x".utf8).write(to: other)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: other.path)
        #expect(Self.check(f, SignInStore(vault: MemoryVault())).isEmpty)
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    // Validates: FR-1301
    @Test func theFolderIsPrivateAndLeftOutOfBackups() throws {
        let f = try Self.folder().appending(path: "Sign-in Import")
        try SignInImport.prepare(f)
        let attrs = try FileManager.default.attributesOfItem(atPath: f.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect(try f.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    /// Security review (2026-11-21): Claude's command line and file tools can't read the folder
    /// while an export waits there.
    @Test func claudesToolsCantReadTheFolder() throws {
        let own = OwnFiles.standard
        let release = AppIdentity.release.supportDirectory.appending(path: "Sign-in Import/Passwords-x.csv")
        #expect(own.secret(release) && own.secret(SignInImport.folder))
        #expect(!own.secret(AppIdentity.release.supportDirectory.appending(path: "Feedback/a.txt")))
        let home = FileManager.default.temporaryDirectory
        let profile = Fence.profile(scratch: home, folder: home, declared: [], home: home, own: own)
        #expect(profile.contains("(deny file-read* (subpath"))
        #expect(profile.contains("Sign-in Import"))
    }

    // Validates: FR-1301
    @Test func whatTheOwnerIsTold() {
        let many = SignInImport.Taken(outcome: .imported(count: 2500, codes: 1), deleted: true)
        #expect(many.title == "Passwords Imported")
        #expect(many.told == "\(2500.formatted()) passwords are ready to use. The exported file was deleted.")
        let one = SignInImport.Taken(outcome: .imported(count: 1, codes: 0), deleted: true)
        #expect(one.told.hasPrefix("1 password is ready"))
        let wrong = SignInImport.Taken(outcome: .notAnExport, deleted: true)
        #expect(wrong.title == "Passwords Not Imported" && wrong.told.contains("wasn’t an export"))
    }

    /// The Owner is told the file was deleted only when it is gone, and a file that stays is taken
    /// in once, not twice a second.
    // Validates: FR-1301
    @Test func aFileThatStaysIsNeverCalledDeleted() throws {
        let f = try Self.folder()
        let store = SignInStore(vault: MemoryVault())
        let file = try Self.write(SignInDataTests.csv, in: f)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
            try? FileManager.default.removeItem(at: f)
        }
        var stuck: Set<String> = []
        let first = SignInImport.check(folder: f, store: store, stuck: &stuck)
        #expect(first == [.init(outcome: .imported(count: 3, codes: 1), deleted: false)])
        #expect(first.first?.told.contains("couldn’t be deleted") == true)
        #expect(first.first?.told.contains("was deleted") == false)
        try store.replace(with: [SignInStoreTests.a], at: Date())
        #expect(SignInImport.check(folder: f, store: store, stuck: &stuck).isEmpty)
        #expect(stuck.count == 1 && store.load().logins == [SignInStoreTests.a], "never over newer passwords")

        // Deleted as soon as it can be, without being taken in.
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        #expect(SignInImport.check(folder: f, store: store, stuck: &stuck).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path) && stuck.isEmpty)
        #expect(store.load().logins == [SignInStoreTests.a])
    }

    // Validates: FR-1301
    @Test func aNewExportUnderAStuckFilesNameIsTakenIn() throws {
        let f = try Self.folder()
        let store = SignInStore(vault: MemoryVault())
        let file = try Self.write(SignInDataTests.csv, in: f)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        var stuck: Set<String> = []
        _ = SignInImport.check(folder: f, store: store, stuck: &stuck)
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        try FileManager.default.removeItem(at: file)
        _ = try Self.write(SignInDataTests.csv, in: f, age: 3)
        #expect(SignInImport.check(folder: f, store: store, stuck: &stuck).map(\.deleted) == [true])
        #expect(stuck.isEmpty && !FileManager.default.fileExists(atPath: file.path))
    }

    // Validates: FR-1308
    @Test func theMenuSaysHowOldThePasswordsAre() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let late = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 22, minute: 30)))
        let age = { (later: TimeInterval) in
            SignInImport.age(count: 2500, imported: late, now: late + later, calendar: calendar)
        }
        let count = 2500.formatted()
        #expect(age(60) == "\(count) Passwords, Imported Today at \(late.formatted(date: .omitted, time: .shortened))")
        #expect(age(2 * 3600) == "\(count) Passwords, Imported Yesterday", "a new day, not 24 hours")
        #expect(age(4 * 86400) == "\(count) Passwords, Imported 4 Days Ago")
        #expect(SignInImport.age(count: 1, imported: late, now: late, calendar: calendar).hasPrefix("1 Password, "))
    }

    /// A Focus can hide the notification of a failure, so the menu says it until an import works.
    // Validates: FR-1309
    @Test func theMenuSaysThatTheLatestImportFailedUntilOneWorks() throws {
        let suite = "signin-import-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let f = try Self.folder()
        defer { try? FileManager.default.removeItem(at: f) }
        let store = SignInStore(vault: MemoryVault())
        let at = Date(timeIntervalSince1970: 1_772_000_000)
        #expect(SignInImport.failed(defaults) == nil)

        _ = try Self.write("not an export", in: f)
        for one in Self.check(f, store) { SignInImport.remember(one.outcome, at: at, defaults) }
        #expect(SignInImport.failed(defaults) == at)
        SignInImport.remember(.failed("the Keychain refused it"), at: at + 60, defaults)
        #expect(SignInImport.failed(defaults) == at + 60, "the latest one")
        SignInImport.forgetFailure(defaults)
        #expect(SignInImport.failed(defaults) == nil, "every copy removed")
        SignInImport.remember(.notAnExport, at: at + 90, defaults)

        _ = try Self.write(SignInDataTests.csv, in: f)
        for one in Self.check(f, store) { SignInImport.remember(one.outcome, at: at + 120, defaults) }
        #expect(SignInImport.failed(defaults) == nil)
    }

    // Validates: FR-1309
    @Test func theMenuSaysWhenTheImportFailed() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let late = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 22, minute: 30)))
        let line = { (later: TimeInterval) in
            SignInImport.failure(at: late, now: late + later, calendar: calendar)
        }
        #expect(line(60) == "Password Import Failed Today at \(late.formatted(date: .omitted, time: .shortened))")
        #expect(line(2 * 3600) == "Password Import Failed Yesterday")
        #expect(line(4 * 86400) == "Password Import Failed 4 Days Ago")
    }
}
