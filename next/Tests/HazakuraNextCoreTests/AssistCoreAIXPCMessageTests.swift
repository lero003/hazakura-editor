import Foundation
@testable import HazakuraNextCore
import Testing
import XPC

struct AssistCoreAIXPCMessageTests {
    @Test func requestRoundTripsExactUTF8AndEmptyInstruction() throws {
        let job = makeJob(source: "\u{FEFF}か\u{3099}\r\n本文", instruction: "")
        let encoded = try #require(AssistCoreAIXPCMessage.encodeRequest(job))
        #expect(xpc_dictionary_get_count(encoded) == 6)
        let decoded = try #require(AssistCoreAIXPCMessage.decodeRequest(encoded))
        #expect(decoded.requestID == job.requestID)
        #expect(decoded.model == job.model)
        #expect(decoded.operation == .rewrite)
        #expect(decoded.selectedSource.utf8.elementsEqual(job.selectedSource.utf8))
        #expect(decoded.instruction == "")
    }

    @Test func bothDirectionsEnforceByteLimits() throws {
        let source = String(repeating: "あ", count: 5_461) + "\n"
        let instruction = String(repeating: "あ", count: 682) + "ab"
        let job = makeJob(source: source, instruction: instruction)
        let message = try #require(AssistCoreAIXPCMessage.encodeRequest(job))
        #expect(AssistCoreAIXPCMessage.decodeRequest(message)?.instruction == instruction)
        #expect(AssistCoreAIXPCMessage.encodeRequest(makeJob(source: source + "a", instruction: instruction)) == nil)
        #expect(AssistCoreAIXPCMessage.encodeRequest(makeJob(source: source, instruction: instruction + "a")) == nil)
        setBytes(Array((source + "a").utf8), key: "selection", message: message)
        #expect(AssistCoreAIXPCMessage.decodeRequest(message) == nil)

        let reply = try #require(AssistCoreAIXPCMessage.encodeResponse(.init(requestID: job.requestID, result: .success(source))))
        #expect(AssistCoreAIXPCMessage.decodeResponse(reply, expectedID: job.requestID)?.result == .success(source))
        #expect(AssistCoreAIXPCMessage.encodeResponse(.init(requestID: job.requestID, result: .success(source + "a"))) == nil)
        setBytes(Array((source + "a").utf8), key: "candidate", message: reply)
        #expect(AssistCoreAIXPCMessage.decodeResponse(reply, expectedID: job.requestID) == nil)
    }

    enum InvalidRequest: CaseIterable, Sendable {
        case wrongVersion, wrongType, wrongIDType, wrongTextType, unknownKey, substitutedKey, missingField
        case badModel, badOperation, longInstruction, badUTF8, control, empty
    }

    @Test(arguments: InvalidRequest.allCases)
    func requestRejectsUnknownShapeAndInvalidBytes(_ invalid: InvalidRequest) throws {
        // Build the receiving fixture independently so encoder changes cannot repair the input.
        let message = xpc_dictionary_create(nil, nil, 0)
        var id = UUID().uuid
        withUnsafePointer(to: &id) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: 16) {
                xpc_dictionary_set_uuid(message, "id", $0)
            }
        }
        xpc_dictionary_set_uint64(message, "version", 1)
        xpc_dictionary_set_uint64(message, "model", 1)
        xpc_dictionary_set_uint64(message, "operation", 1)
        setBytes(Array("選択".utf8), key: "selection", message: message)
        setBytes(Array("指示".utf8), key: "instruction", message: message)
        try #require(AssistCoreAIXPCMessage.decodeRequest(message) != nil)
        switch invalid {
        case .wrongVersion: xpc_dictionary_set_uint64(message, "version", 2)
        case .wrongType: xpc_dictionary_set_int64(message, "version", 1)
        case .wrongIDType: setBytes(Array(repeating: 1, count: 16), key: "id", message: message)
        case .wrongTextType: xpc_dictionary_set_string(message, "selection", "選択")
        case .unknownKey: xpc_dictionary_set_string(message, "path", "/synthetic")
        case .substitutedKey:
            xpc_dictionary_set_value(message, "instruction", nil)
            xpc_dictionary_set_string(message, "path", "/synthetic")
            #expect(xpc_dictionary_get_count(message) == 6)
        case .missingField: xpc_dictionary_set_value(message, "instruction", nil)
        case .badModel: xpc_dictionary_set_uint64(message, "model", 2)
        case .badOperation: xpc_dictionary_set_uint64(message, "operation", 2)
        case .longInstruction:
            setBytes(Array(String(repeating: "あ", count: 683).utf8), key: "instruction", message: message)
        case .badUTF8: setBytes([0xc0, 0xaf], key: "instruction", message: message)
        case .control: setBytes([0x61, 0x00], key: "selection", message: message)
        case .empty: setBytes([], key: "selection", message: message)
        }
        #expect(AssistCoreAIXPCMessage.decodeRequest(message) == nil)
    }

    @Test func responsePreservesLeadingBOMAsTextAndDoesNotRepairMalformedText() throws {
        let id = UUID()
        let candidate = "\u{FEFF}か\u{3099}\r\n候補"
        let message = try #require(AssistCoreAIXPCMessage.encodeResponse(.init(requestID: id, result: .success(candidate))))
        let decoded = try #require(AssistCoreAIXPCMessage.decodeResponse(message, expectedID: id))
        #expect(try decoded.result.get().utf8.elementsEqual(candidate.utf8))
        setBytes([0xef, 0xbb, 0xbf, 0xff], key: "candidate", message: message)
        #expect(AssistCoreAIXPCMessage.decodeResponse(message, expectedID: id) == nil)
        setBytes(Array(" \t\r\n".utf8), key: "candidate", message: message)
        #expect(AssistCoreAIXPCMessage.decodeResponse(message, expectedID: id) == nil)
    }

    @Test func responsePermitsOnlyMatchingIDAndOneFiniteOutcome() throws {
        let id = UUID()
        let failure = AssistGenerationResponse(requestID: id, result: .failure(.timedOut))
        let message = try #require(AssistCoreAIXPCMessage.encodeResponse(failure))
        #expect(AssistCoreAIXPCMessage.decodeResponse(message, expectedID: id)?.result == .failure(.timedOut))
        #expect(AssistCoreAIXPCMessage.decodeResponse(message, expectedID: UUID()) == nil)
        setBytes([0x61], key: "candidate", message: message)
        #expect(AssistCoreAIXPCMessage.decodeResponse(message, expectedID: id) == nil)
        xpc_dictionary_set_value(message, "candidate", nil)
        xpc_dictionary_set_uint64(message, "status", 9_999)
        #expect(AssistCoreAIXPCMessage.decodeResponse(message, expectedID: id) == nil)
        #expect(AssistCoreAIXPCMessage.decodeRequest(xpc_null_create()) == nil)
        #expect(AssistCoreAIXPCMessage.decodeResponse(xpc_null_create(), expectedID: id) == nil)
    }

    private func makeJob(source: String, instruction: String) -> AssistCoreAIJob {
        .init(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: source, instruction: instruction)
    }

    private func setBytes(_ bytes: [UInt8], key: String, message: xpc_object_t) {
        bytes.withUnsafeBytes { xpc_dictionary_set_data(message, key, $0.baseAddress, $0.count) }
    }
}
