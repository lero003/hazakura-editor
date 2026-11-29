import Foundation
import HazakuraNextCore

/// One remembered book for the normal development app, separate from drafts and first-generation settings.
/// The caller must own the normal app's single-instance lease before enabling the production store.
/// Compare-and-replace is serialized within this process, not an interprocess file lock.
@MainActor
struct BookCompositionStore {
    enum Failure: Error, Equatable {
        case corruptRecord, unsupportedVersion, changed
    }

    private static let developmentDomain = "dev.hazakura.editor.next.dev.book-composition"
    private static let key = "composition"
    private let domain: String
    private let defaults: UserDefaults

    static func development() -> Self? { Self(suiteName: developmentDomain) }

    init?(suiteName: String) {
        guard let defaults = UserDefaults(suiteName: suiteName) else { return nil }
        self.defaults = defaults
        domain = suiteName
    }

    func load() throws -> BookComposition? {
        // Use only this persistent domain, not arguments, registered defaults or other suites.
        guard let raw = defaults.persistentDomain(forName: domain)?[Self.key] else { return nil }
        guard let bytes = raw as? Data else { throw Failure.corruptRecord }
        do {
            return try BookComposition(decoding: bytes)
        } catch BookComposition.DecodeError.unsupportedVersion {
            throw Failure.unsupportedVersion
        } catch {
            throw Failure.corruptRecord
        }
    }

    /// A missing expectation permits creating the first record, never overwriting an existing one.
    /// Success submits the value to system preferences; it is not a forced disk flush.
    func save(_ composition: BookComposition, replacing expected: BookComposition?) throws {
        let current = try load()
        guard current == expected else { throw Failure.changed }
        if current != composition {
            defaults.set(composition.encoded(), forKey: Self.key)
        }
    }
}
