import Foundation
import HazakuraNextCore
import Testing

struct AssistCoreAIWorkerFrameTests {
    private let requestID = UUID(uuid: (
        0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0x4d, 0xef,
        0x82, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xf0
    ))
    private let envelope = Data([
        0x01, // version
        0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0x4d, 0xef,
        0x82, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xf0,
    ])

    @Test func workerRequestMatchesExactWireBytesAndRestoresFixedJob() throws {
        let source = "\u{FEFF}か\u{3099}\r\n\t"
        let instruction = "\u{FEFF}e\u{0301}\t\r\n"
        let expected = envelope + Data([0x00, 0x0c]) + Data(source.utf8) + Data(instruction.utf8)
        let encoded = try #require(AssistCoreAIWorkerFrame.encodeRequest(job(source, instruction: instruction)))
        #expect(encoded == expected)

        let decoded = try #require(AssistCoreAIWorkerFrame.decodeRequest(expected))
        #expect(decoded.requestID == requestID)
        #expect(decoded.model == .gemma4E4BProviderV2)
        #expect(decoded.operation == .rewrite)
        #expect(Data(decoded.selectedSource.utf8) == Data(source.utf8))
        #expect(Data(decoded.instruction.utf8) == Data(instruction.utf8))
    }

    @Test func workerRequestAllowsEmptyInstructionAtEOF() throws {
        let expected = envelope + Data([0x00, 0x01, 0x61])
        let encoded = try #require(AssistCoreAIWorkerFrame.encodeRequest(job("a")))
        #expect(encoded == expected)
        let decoded = try #require(AssistCoreAIWorkerFrame.decodeRequest(expected))
        #expect(decoded.selectedSource == "a")
        #expect(decoded.instruction.isEmpty)
    }

    @Test func workerRequestEnforcesSeparateUTF8ByteLimits() throws {
        let source = String(repeating: "あ", count: 5_461) + "s" // 16 KiB
        let instruction = String(repeating: "あ", count: 682) + "in" // 2 KiB
        let expected = envelope + Data([0x40, 0x00]) + Data(source.utf8) + Data(instruction.utf8)
        let encoded = try #require(AssistCoreAIWorkerFrame.encodeRequest(job(source, instruction: instruction)))
        #expect(encoded == expected)
        let decoded = try #require(AssistCoreAIWorkerFrame.decodeRequest(expected))
        #expect(Data(decoded.selectedSource.utf8) == Data(source.utf8))
        #expect(Data(decoded.instruction.utf8) == Data(instruction.utf8))

        let longSource = source + "x"
        let longInstruction = instruction + "x"
        #expect(AssistCoreAIWorkerFrame.encodeRequest(job(longSource)) == nil)
        #expect(AssistCoreAIWorkerFrame.encodeRequest(job("a", instruction: longInstruction)) == nil)
        // Each bad frame is still smaller than the maximum combined request size.
        let longSourceFrame = envelope + Data([0x40, 0x01]) + Data(longSource.utf8)
        let longInstructionFrame = envelope + Data([0x00, 0x01, 0x61]) + Data(longInstruction.utf8)
        #expect(AssistCoreAIWorkerFrame.decodeRequest(longSourceFrame) == nil)
        #expect(AssistCoreAIWorkerFrame.decodeRequest(longInstructionFrame) == nil)
    }

    @Test func workerRequestRejectsMalformedHeadersAndText() {
        var wrongVersion = envelope
        wrongVersion[0] = 0x02
        wrongVersion.append(contentsOf: [0x00, 0x01, 0x61])
        let badFrames: [(String, Data)] = [
            ("empty frame", Data()),
            ("truncated UUID", Data(envelope.dropLast())),
            ("truncated length", envelope + Data([0x00])),
            ("missing selection bytes", envelope + Data([0x00, 0x02, 0x61])),
            ("zero selection length", envelope + Data([0x00, 0x00, 0x61])),
            ("unsupported version", wrongVersion),
            ("selection ends mid-scalar", envelope + Data([0x00, 0x02, 0xe3, 0x81, 0x82])),
            ("invalid instruction after BOM", envelope + Data([0x00, 0x01, 0x61, 0xef, 0xbb, 0xbf, 0xff])),
        ]
        for (name, frame) in badFrames {
            #expect(AssistCoreAIWorkerFrame.decodeRequest(frame) == nil, "\(name)")
        }
        #expect(AssistCoreAIWorkerFrame.encodeRequest(job("", instruction: "指示")) == nil)
    }

    @Test func workerFramesRejectForbiddenControlsInEveryTextField() {
        for byte: UInt8 in [0x00, 0x0b, 0x1f, 0x7f] {
            let text = String(decoding: [0x61, byte], as: UTF8.self)
            #expect(AssistCoreAIWorkerFrame.encodeRequest(job(text)) == nil, "selection byte \(byte)")
            #expect(AssistCoreAIWorkerFrame.encodeRequest(job("a", instruction: text)) == nil, "instruction byte \(byte)")
            #expect(AssistCoreAIWorkerFrame.encodeResponse(success(text)) == nil, "candidate byte \(byte)")

            let selection = envelope + Data([0x00, 0x02, 0x61, byte])
            let instruction = envelope + Data([0x00, 0x01, 0x61, 0x61, byte])
            let candidate = envelope + Data([0x00, 0x61, byte])
            #expect(AssistCoreAIWorkerFrame.decodeRequest(selection) == nil, "selection byte \(byte)")
            #expect(AssistCoreAIWorkerFrame.decodeRequest(instruction) == nil, "instruction byte \(byte)")
            #expect(decodeResponse(candidate) == nil, "candidate byte \(byte)")
        }
    }

    @Test func workerSuccessMatchesExactWireBytesAndPreservesCandidate() throws {
        let candidate = "\u{FEFF}は\u{3099}\t\r\n候補"
        let expected = envelope + Data([0x00]) + Data(candidate.utf8)
        let encoded = try #require(AssistCoreAIWorkerFrame.encodeResponse(success(candidate)))
        #expect(encoded == expected)
        let decoded = try #require(decodeResponse(expected))
        #expect(decoded.requestID == requestID)
        let text = try decoded.result.get()
        #expect(Data(text.utf8) == Data(candidate.utf8))
    }

    @Test func workerFailureStatusesHaveExactBytesAndNoPayload() throws {
        let statuses: [(UInt8, AssistGenerationResponse.Failure)] = [
            (0x01, .unavailable), (0x02, .interrupted), (0x03, .timedOut), (0x04, .cancelled),
        ]
        for (status, failure) in statuses {
            let expected = envelope + Data([status])
            let response = AssistGenerationResponse(requestID: requestID, result: .failure(failure))
            let encoded = try #require(AssistCoreAIWorkerFrame.encodeResponse(response))
            #expect(encoded == expected)
            let decoded = try #require(decodeResponse(expected))
            #expect(decoded.requestID == requestID)
            #expect(decoded.result == .failure(failure))
            #expect(decodeResponse(expected + Data([0x61])) == nil, "failure status \(status) with payload")
        }
    }

    @Test func workerCandidateEnforcesUTF8ByteLimit() throws {
        let candidate = String(repeating: "あ", count: 5_461) + "c" // 16 KiB
        let expected = envelope + Data([0x00]) + Data(candidate.utf8)
        let encoded = try #require(AssistCoreAIWorkerFrame.encodeResponse(success(candidate)))
        #expect(encoded == expected)
        let decoded = try #require(decodeResponse(expected))
        let text = try decoded.result.get()
        #expect(Data(text.utf8) == Data(candidate.utf8))
        #expect(AssistCoreAIWorkerFrame.encodeResponse(success(candidate + "x")) == nil)
        #expect(decodeResponse(expected + Data([0x78])) == nil)
    }

    @Test func workerResponseRejectsMalformedHeadersAndCandidates() {
        let blankCandidate = "\u{3000}\t\r\n"
        var wrongVersion = envelope
        wrongVersion[0] = 0x02
        wrongVersion.append(contentsOf: [0x00, 0x61])
        let badFrames: [(String, Data)] = [
            ("truncated UUID", Data(envelope.dropLast())),
            ("missing status", envelope),
            ("unsupported version", wrongVersion),
            ("unsupported status", envelope + Data([0x05])),
            ("empty candidate", envelope + Data([0x00])),
            ("blank candidate", envelope + Data([0x00]) + Data(blankCandidate.utf8)),
            ("invalid candidate after BOM", envelope + Data([0x00, 0xef, 0xbb, 0xbf, 0xff])),
        ]
        for (name, frame) in badFrames {
            #expect(decodeResponse(frame) == nil, "\(name)")
        }
        #expect(AssistCoreAIWorkerFrame.encodeResponse(success("")) == nil)
        #expect(AssistCoreAIWorkerFrame.encodeResponse(success(blankCandidate)) == nil)
    }

    @Test func workerResponseRejectsWrongRequestIDForSuccessAndFailure() {
        var wrongID = envelope
        wrongID[16] ^= 0x01
        #expect(decodeResponse(wrongID + Data([0x00, 0x61])) == nil)
        #expect(decodeResponse(wrongID + Data([0x03])) == nil)
    }

    private func job(_ source: String, instruction: String = "") -> AssistCoreAIJob {
        .init(requestID: requestID, model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: source, instruction: instruction)
    }

    private func success(_ candidate: String) -> AssistGenerationResponse {
        .init(requestID: requestID, result: .success(candidate))
    }

    private func decodeResponse(_ frame: Data) -> AssistGenerationResponse? {
        AssistCoreAIWorkerFrame.decodeResponse(frame, expectedRequestID: requestID)
    }
}
