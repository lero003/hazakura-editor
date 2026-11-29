import Foundation
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIManagedDescriptorTests {
    @Test func lockedDescriptorMatches() throws {
        #expect(AssistCoreAIManagedDescriptor.matchesLockedIdentity(try descriptor()))
    }

    @Test(arguments: ["schemaVersion", "modelId", "catalogVersion", "runtimeKind", "contextTokens", "layout"])
    func differentVersionModelRuntimeContextOrLayoutDoesNotMatch(key: String) throws {
        #expect(!AssistCoreAIManagedDescriptor.matchesLockedIdentity(try descriptor(replacing: key)))
    }

    @Test func missingOrMistypedFieldsDoNotMatch() throws {
        #expect(!AssistCoreAIManagedDescriptor.matchesLockedIdentity(try descriptor(replacing: "missing")))
        #expect(!AssistCoreAIManagedDescriptor.matchesLockedIdentity(try descriptor(replacing: "type")))
    }

    @Test func descriptorHasABoundedUTF8JSONInput() throws {
        #expect(!AssistCoreAIManagedDescriptor.matchesLockedIdentity(Data("{".utf8)))
        #expect(!AssistCoreAIManagedDescriptor.matchesLockedIdentity(Data([0xFF])))
        let valid = try descriptor()
        let source = try #require(String(data: valid, encoding: .utf8))
        let utf16 = try #require(source.data(using: .utf16LittleEndian))
        #expect(!AssistCoreAIManagedDescriptor.matchesLockedIdentity(utf16))
        var atLimit = valid
        atLimit.append(Data(repeating: 32, count: 16_384 - valid.count))
        #expect(AssistCoreAIManagedDescriptor.matchesLockedIdentity(atLimit))
        atLimit.append(32)
        #expect(!AssistCoreAIManagedDescriptor.matchesLockedIdentity(atLimit))
    }

    private func descriptor(replacing key: String? = nil) throws -> Data {
        var fields: [String: Any] = [
            "schemaVersion": 1,
            "modelId": "apple:core-ai:gemma-4-e4b-it-int4-provider-v2",
            "catalogVersion": "2026.09.22.1",
            "runtimeKind": "coreai-kit-gemma4-ple-provider",
            "contextTokens": 4096,
            "layout": ["decoder": "decoder", "tables": "tables"],
            "licensing": ["reviewStatus": "manual-review-required"],
            "releaseEligible": false,
        ]
        if let key {
            switch key {
            case "schemaVersion": fields[key] = 2
            case "modelId": fields[key] = "apple:core-ai:gemma-4-12b-it-int8-v1"
            case "catalogVersion": fields[key] = "2026.09.22.2"
            case "runtimeKind": fields[key] = "coreai-kit-gemma4-ple"
            case "contextTokens": fields[key] = 8192
            case "layout": fields[key] = ["decoder": "../decoder", "tables": "tables"]
            case "missing": fields["modelId"] = nil
            case "type": fields["contextTokens"] = "4096"
            default: preconditionFailure("Unknown fixture field")
            }
        }
        return try JSONSerialization.data(withJSONObject: fields)
    }
}
