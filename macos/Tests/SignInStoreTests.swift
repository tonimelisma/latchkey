import Foundation
import Testing

@testable import Latchkey

/// Spec 013: where the copies live (FR-1303, FR-1305, FR-1310).
@Suite struct SignInStoreTests {
    static let a = SavedSignIn(title: "A", site: "a.test", user: "ann", password: "pw-a", otp: nil)
    static let b = SavedSignIn(title: "B", site: "b.test", user: "bob", password: "pw-b", otp: nil)
    static let b2 = SavedSignIn(title: "B2", site: "b.test", user: "bea", password: "pw-b2", otp: nil)

    // Validates: FR-1310
    @Test func startsEmptyAndKeepsAnImportInOneItem() throws {
        let vault = MemoryVault()
        let store = SignInStore(vault: vault)
        #expect(store.load() == .none)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        try store.replace(with: [Self.a, Self.b], at: when)
        #expect(vault.items.keys.sorted() == [SignInStore.account])
        // A new store (a restart) reads the same item back.
        guard case .some(let c) = SignInStore(vault: vault).load() else {
            Issue.record("nothing stored")
            return
        }
        #expect(c.logins == [Self.a, Self.b] && c.imported == when)
    }

    // Validates: FR-1303
    @Test func anImportReplacesEverything() throws {
        let store = SignInStore(vault: MemoryVault())
        try store.replace(with: [Self.a, Self.b], at: Date())
        try store.replace(with: [Self.b2], at: Date())
        #expect(store.load().logins == [Self.b2])
    }

    // Validates: FR-1303
    @Test func aFailedWriteKeepsTheOldCopies() throws {
        let vault = MemoryVault()
        let store = SignInStore(vault: vault)
        try store.replace(with: [Self.a], at: Date())
        vault.failWrites = true
        #expect(throws: (any Error).self) { try store.replace(with: [Self.b], at: Date()) }
        #expect(store.load().logins == [Self.a])
    }

    // Validates: FR-1310
    @Test func anUnreadableItemIsNotAbsent() throws {
        let vault = MemoryVault()
        try SignInStore(vault: vault).replace(with: [Self.a], at: Date())
        vault.unreadable = [SignInStore.account]
        #expect(SignInStore(vault: vault).load() == .unreadable)
    }

    // Validates: FR-1305
    @Test func removeAllDeletesTheItem() throws {
        let vault = MemoryVault()
        let store = SignInStore(vault: vault)
        try store.replace(with: [Self.a], at: Date())
        store.removeAll()
        #expect(vault.items.isEmpty && store.load() == .none)
    }

    /// A Linux server with a browser that was offline learns of the removal from the empty list that stays.
    // Validates: FR-1305, FR-1721
    @Test func aRemovalKeepsOnlyItsTime() throws {
        let vault = MemoryVault()
        let store = SignInStore(vault: vault)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        store.clear(at: when)
        #expect(vault.items.isEmpty && store.update == nil, "a Mac that never held any says nothing")
        try store.replace(with: [Self.a], at: when)
        store.clear(at: when + 60)
        #expect(SignInStore(vault: vault).update == LoginsUpdate(at: when + 60, logins: []))
        #expect(!String(decoding: vault.items[SignInStore.account] ?? Data(), as: UTF8.self).contains("pw-a"))
        try store.replace(with: [Self.a], at: when + 600)
        store.clear(at: when)
        #expect(store.update?.at == when + 601, "later than what it removes, though the clock was set back")
        try store.replace(with: [Self.a], at: when)
        vault.failWrites = true
        store.clear(at: when + 60)
        #expect(vault.items.isEmpty, "removed whatever happens")
        #expect(store.update == LoginsUpdate(at: when + 60, logins: []), "and a server online hears of it")
    }

    @Test func findsTheSignInsOfAPage() throws {
        let store = SignInStore(vault: MemoryVault())
        try store.replace(with: [Self.a, Self.b, Self.b2], at: Date())
        #expect(store.load().logins.filter { SiteMatch.fills(site: $0.site, on: "https://www.b.test/x") }.count == 2)
    }

    // Validates: FR-1375
    @Test func aCodeIsSentOncePerStep() throws {
        let store = SignInStore(vault: MemoryVault())
        #expect(store.mayUseCode(Self.a, step: 100))
        store.usedCode(Self.a, step: 100)
        #expect(!store.mayUseCode(Self.a, step: 100))
        #expect(store.mayUseCode(Self.a, step: 101))
    }
}
