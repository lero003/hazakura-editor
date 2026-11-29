import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct BookCompositionStoreTests {
    @Test func explicitlySavesOneCompositionAndRequiresItsCurrentValueToReplaceIt() throws {
        let domain = testDomain()
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(BookCompositionStore(suiteName: domain))
        let first = try composition(1, 2)
        let second = try composition(2, 1)

        #expect(try store.load() == nil)
        #expect(defaults.persistentDomain(forName: domain) == nil)
        try store.save(first, replacing: nil)
        let reopened = try #require(BookCompositionStore(suiteName: domain))
        #expect(try reopened.load() == first)
        #expect(throws: BookCompositionStore.Failure.changed) { try reopened.save(second, replacing: nil) }
        #expect(try store.load() == first)
        try reopened.save(second, replacing: first)
        #expect(throws: BookCompositionStore.Failure.changed) { try store.save(first, replacing: first) }
        #expect(try store.load() == second)
        #expect(defaults.persistentDomain(forName: domain)?["composition"] as? Data == second.encoded())
    }

    @Test func readsOnlyItsPersistentDomainAndLeavesOtherKeysAlone() throws {
        let domain = testDomain()
        let otherDomain = testDomain()
        let defaults = try #require(UserDefaults(suiteName: domain))
        let other = try #require(UserDefaults(suiteName: otherDomain))
        defer {
            defaults.removePersistentDomain(forName: domain)
            other.removePersistentDomain(forName: otherDomain)
        }
        let own = try composition(1, 2)
        let unrelated = try composition(3, 4).encoded()
        defaults.setPersistentDomain(["unrelated": "retain"], forName: domain)
        other.setPersistentDomain(["composition": unrelated], forName: otherDomain)
        defaults.addSuite(named: otherDomain)
        defer { defaults.removeSuite(named: otherDomain) }
        let store = try #require(BookCompositionStore(suiteName: domain))
        #expect(try store.load() == nil)
        try store.save(own, replacing: nil)
        #expect(defaults.persistentDomain(forName: domain)?["unrelated"] as? String == "retain")
        #expect(other.persistentDomain(forName: otherDomain)?["composition"] as? Data == unrelated)
    }

    enum BadRecord: CaseIterable, Sendable { case wrongType, malformed, futureVersion }

    @Test(arguments: BadRecord.allCases)
    func doesNotOverwriteAnyUnreadableRecord(_ record: BadRecord) throws {
        let domain = testDomain()
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(BookCompositionStore(suiteName: domain))
        let original: NSObject
        let error: BookCompositionStore.Failure
        switch record {
        case .wrongType: (original, error) = ("keep" as NSString, .corruptRecord)
        case .malformed: (original, error) = (Data([1, 2, 3]) as NSData, .corruptRecord)
        case .futureVersion: (original, error) = (Data([2, 8, 9]) as NSData, .unsupportedVersion)
        }
        defaults.setPersistentDomain(["composition": original], forName: domain)
        #expect(throws: error) { try store.load() }
        let replacement = try composition(1, 2)
        #expect(throws: error) { try store.save(replacement, replacing: nil) }
        #expect((defaults.persistentDomain(forName: domain)?["composition"] as? NSObject) == original)
    }

    private func composition(_ first: UInt8, _ second: UInt8) throws -> BookComposition {
        try BookComposition(decoding: Data([1]) + Data(repeating: first, count: 32) + Data(repeating: second, count: 32))
    }

    private func testDomain() -> String { "dev.hazakura.editor.next.test.book-composition.\(UUID())" }
}
