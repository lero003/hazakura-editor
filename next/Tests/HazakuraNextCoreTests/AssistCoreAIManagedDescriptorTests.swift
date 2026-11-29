import Foundation
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIManagedDescriptorTests {
    @Test func pinnedDescriptorMatches() throws {
        #expect(AssistCoreAIManagedDescriptor.matchesPinnedBytes(try fixture()))
    }

    @Test func reformattedButEquivalentJSONDoesNotMatch() throws {
        let pinned = try fixture()
        let equivalent = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: pinned))
        try #require(pinned != equivalent)
        #expect(!AssistCoreAIManagedDescriptor.matchesPinnedBytes(equivalent))
    }

    @Test func conflictingModelDeclarationDoesNotMatch() throws {
        let pinned = try fixture()
        let duplicate = Data(#"{"modelId":"other-model","#.utf8) + pinned.dropFirst()
        #expect(!AssistCoreAIManagedDescriptor.matchesPinnedBytes(duplicate))
    }

    @Test func sameLengthChangeDoesNotMatch() throws {
        var pinned = try fixture()
        let field = try #require(pinned.range(of: Data("manual-review-required".utf8)))
        pinned[field.lowerBound] = 77
        #expect(!AssistCoreAIManagedDescriptor.matchesPinnedBytes(pinned))
    }

    @Test func shortenedOrExtendedDescriptorDoesNotMatch() throws {
        let pinned = try fixture()
        #expect(!AssistCoreAIManagedDescriptor.matchesPinnedBytes(pinned.dropLast()))
        #expect(!AssistCoreAIManagedDescriptor.matchesPinnedBytes(pinned + Data([10])))
    }

    private func fixture() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "Gemma4E4BV2Descriptor", withExtension: "json"))
        return try Data(contentsOf: url)
    }
}
