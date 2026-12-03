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

        let nonce = UUID()
        let response = AssistGenerationResponse(requestID: job.requestID, result: .success(source))
        let reply = try #require(AssistCoreAIXPCMessage.encodeCompletion(response, sessionNonce: nonce))
        #expect(AssistCoreAIXPCMessage.decodeCompletion(reply, expectedID: job.requestID, sessionNonce: nonce)?.result == .success(source))
        let oversized = AssistGenerationResponse(requestID: job.requestID, result: .success(source + "a"))
        #expect(AssistCoreAIXPCMessage.encodeCompletion(oversized, sessionNonce: nonce) == nil)
        setBytes(Array((source + "a").utf8), key: "candidate", message: reply)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(reply, expectedID: job.requestID, sessionNonce: nonce) == nil)
    }

    enum InvalidRequest: CaseIterable, Sendable {
        case wrongVersion, wrongType, wrongIDType, wrongTextType, unknownKey, substitutedKey, missingField
        case badModel, badOperation, longInstruction, badUTF8, control, empty
    }

    @Test(arguments: InvalidRequest.allCases)
    func requestRejectsUnknownShapeAndInvalidBytes(_ invalid: InvalidRequest) throws {
        // Build the receiving fixture independently so encoder changes cannot repair the input.
        let message = xpc_dictionary_create(nil, nil, 0)
        setID(UUID(), message: message)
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
        let nonce = UUID()
        let candidate = "\u{FEFF}か\u{3099}\r\n候補"
        let response = AssistGenerationResponse(requestID: id, result: .success(candidate))
        let message = try #require(AssistCoreAIXPCMessage.encodeCompletion(response, sessionNonce: nonce))
        let decoded = try #require(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: id, sessionNonce: nonce))
        #expect(try decoded.result.get().utf8.elementsEqual(candidate.utf8))
        setBytes([0xef, 0xbb, 0xbf, 0xff], key: "candidate", message: message)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: id, sessionNonce: nonce) == nil)
        setBytes(Array(" \t\r\n".utf8), key: "candidate", message: message)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: id, sessionNonce: nonce) == nil)
    }

    @Test func responsePermitsOnlyMatchingIDAndOneFiniteOutcome() throws {
        let id = UUID()
        let nonce = UUID()
        let failure = AssistGenerationResponse(requestID: id, result: .failure(.timedOut))
        let message = try #require(AssistCoreAIXPCMessage.encodeCompletion(failure, sessionNonce: nonce))
        #expect(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: id, sessionNonce: nonce)?.result == .failure(.timedOut))
        #expect(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: UUID(), sessionNonce: nonce) == nil)
        setBytes([0x61], key: "candidate", message: message)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: id, sessionNonce: nonce) == nil)
        xpc_dictionary_set_value(message, "candidate", nil)
        xpc_dictionary_set_uint64(message, "status", 9_999)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: id, sessionNonce: nonce) == nil)
        #expect(AssistCoreAIXPCMessage.decodeRequest(xpc_null_create()) == nil)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(xpc_null_create(), expectedID: id, sessionNonce: nonce) == nil)
    }

    @Test func peerConfirmationRoundTripContainsOnlyProtocolFields() throws {
        let nonce = UUID()
        let probe = AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce)
        let reply = try #require(AssistCoreAIXPCMessage.replyToConfirmationProbe(probe))
        let messages: [(xpc_object_t, UInt64)] = [(probe, 1), (reply, 2)]
        for (message, kind) in messages {
            #expect(xpc_dictionary_get_count(message) == 3)
            #expect(xpc_dictionary_get_uint64(message, "version") == 1)
            #expect(xpc_dictionary_get_uint64(message, "confirmation") == kind)
            let id = try #require(xpc_dictionary_get_uuid(message, "id"))
            #expect(withExtendedLifetime(message) { NSUUID(uuidBytes: id) as UUID } == nonce)
            #expect(xpc_dictionary_get_value(message, "selection") == nil)
            #expect(xpc_dictionary_get_value(message, "instruction") == nil)
        }
        #expect(AssistCoreAIXPCMessage.matchesConfirmationReply(reply, nonce: nonce))
        #expect(!AssistCoreAIXPCMessage.matchesConfirmationReply(reply, nonce: UUID()))
        #expect(!AssistCoreAIXPCMessage.matchesConfirmationReply(probe, nonce: nonce))
        #expect(AssistCoreAIXPCMessage.replyToConfirmationProbe(reply) == nil)
        #expect(AssistCoreAIXPCMessage.decodeRequest(probe) == nil)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(reply, expectedID: nonce, sessionNonce: nonce) == nil)
        let job = makeJob(source: "本文", instruction: "")
        let request = try #require(AssistCoreAIXPCMessage.encodeRequest(job))
        #expect(AssistCoreAIXPCMessage.replyToConfirmationProbe(request) == nil)
        let unavailable = AssistGenerationResponse(requestID: nonce, result: .failure(.unavailable))
        let result = try #require(AssistCoreAIXPCMessage.encodeCompletion(unavailable, sessionNonce: nonce))
        #expect(!AssistCoreAIXPCMessage.matchesConfirmationReply(result, nonce: nonce))
    }

    enum InvalidConfirmation: CaseIterable, Sendable { case notDictionary, version, kind, nonceType, extraField, substitutedField }

    @Test(arguments: InvalidConfirmation.allCases)
    func peerConfirmationRejectsAnythingOutsideTheExactShape(_ invalid: InvalidConfirmation) throws {
        let nonce = UUID()
        // Pin the receive contract independently of the message helpers.
        let probe = confirmationFixture(nonce: nonce, kind: 1)
        let reply = confirmationFixture(nonce: nonce, kind: 2)
        try #require(AssistCoreAIXPCMessage.replyToConfirmationProbe(probe) != nil)
        try #require(AssistCoreAIXPCMessage.matchesConfirmationReply(reply, nonce: nonce))
        #expect(AssistCoreAIXPCMessage.replyToConfirmationProbe(invalidConfirmation(probe, invalid)) == nil)
        #expect(!AssistCoreAIXPCMessage.matchesConfirmationReply(invalidConfirmation(reply, invalid), nonce: nonce))
    }

    private func invalidConfirmation(_ message: xpc_object_t, _ invalid: InvalidConfirmation) -> xpc_object_t {
        switch invalid {
        case .notDictionary: return xpc_null_create()
        case .version: xpc_dictionary_set_uint64(message, "version", 2)
        case .kind: xpc_dictionary_set_int64(message, "confirmation", Int64(xpc_dictionary_get_uint64(message, "confirmation")))
        case .nonceType: setBytes(Array(repeating: 1, count: 16), key: "id", message: message)
        case .extraField: setBytes(Array("本文".utf8), key: "selection", message: message)
        case .substitutedField:
            xpc_dictionary_set_value(message, "confirmation", nil)
            xpc_dictionary_set_uint64(message, "status", 0)
            #expect(xpc_dictionary_get_count(message) == 3)
        }
        return message
    }

    @Test func cancellationAndCompletionAreDistinctAndBoundToTheSameRun() throws {
        let jobID = UUID()
        let nonce = UUID()
        let cancelled = AssistGenerationResponse(requestID: jobID, result: .failure(.cancelled))
        let cancel = AssistCoreAIXPCMessage.encodeCancellation(requestID: jobID, sessionNonce: nonce)
        let finished = try #require(AssistCoreAIXPCMessage.encodeCompletion(cancelled, sessionNonce: nonce))
        #expect(AssistCoreAIXPCMessage.matchesCancellation(cancel, expectedID: jobID, sessionNonce: nonce))
        #expect(AssistCoreAIXPCMessage.decodeCompletion(finished, expectedID: jobID, sessionNonce: nonce)?.result == .failure(.cancelled))
        #expect(!AssistCoreAIXPCMessage.matchesCancellation(cancel, expectedID: UUID(), sessionNonce: nonce))
        #expect(!AssistCoreAIXPCMessage.matchesCancellation(cancel, expectedID: jobID, sessionNonce: UUID()))
        #expect(AssistCoreAIXPCMessage.decodeCompletion(finished, expectedID: jobID, sessionNonce: UUID()) == nil)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(cancel, expectedID: jobID, sessionNonce: nonce) == nil)
        #expect(!AssistCoreAIXPCMessage.matchesCancellation(finished, expectedID: jobID, sessionNonce: nonce))
        #expect(AssistCoreAIXPCMessage.replyToConfirmationProbe(cancel) == nil)
        #expect(AssistCoreAIXPCMessage.decodeRequest(finished) == nil)
        xpc_dictionary_set_string(cancel, "instruction", "余分な値")
        #expect(!AssistCoreAIXPCMessage.matchesCancellation(cancel, expectedID: jobID, sessionNonce: nonce))
    }

    @Test func aResultWithoutTheCompletionMarkerAndExactSessionUUIDDoesNotFinishTheRun() throws {
        let jobID = UUID()
        let nonce = UUID()
        let response = AssistGenerationResponse(requestID: jobID, result: .success("候補"))
        let message = try #require(AssistCoreAIXPCMessage.encodeCompletion(response, sessionNonce: nonce))
        try #require(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: jobID, sessionNonce: nonce) != nil)
        xpc_dictionary_set_uint64(message, "execution", 1)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: jobID, sessionNonce: nonce) == nil)
        xpc_dictionary_set_uint64(message, "execution", 2)
        // Keep the same bytes and change only the transport type.
        let nonceBytes = withUnsafeBytes(of: nonce.uuid) { Array($0) }
        setBytes(nonceBytes, key: "session", message: message)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: jobID, sessionNonce: nonce) == nil)
        xpc_dictionary_set_value(message, "execution", nil)
        xpc_dictionary_set_value(message, "session", nil)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(message, expectedID: jobID, sessionNonce: nonce) == nil)
    }

    private func makeJob(source: String, instruction: String) -> AssistCoreAIJob {
        .init(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: source, instruction: instruction)
    }

    private func confirmationFixture(nonce: UUID, kind: UInt64) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        setID(nonce, message: message)
        xpc_dictionary_set_uint64(message, "version", 1)
        xpc_dictionary_set_uint64(message, "confirmation", kind)
        return message
    }

    private func setID(_ id: UUID, message: xpc_object_t) {
        var bytes = id.uuid
        withUnsafePointer(to: &bytes) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: 16) {
                xpc_dictionary_set_uuid(message, "id", $0)
            }
        }
    }

    private func setBytes(_ bytes: [UInt8], key: String, message: xpc_object_t) {
        bytes.withUnsafeBytes { xpc_dictionary_set_data(message, key, $0.baseAddress, $0.count) }
    }
}
