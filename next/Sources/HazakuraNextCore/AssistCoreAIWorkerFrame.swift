import Foundation

/// One frame per inherited pipe, delimited by EOF. No paths, diagnostics or
/// commands cross this boundary. A response is not evidence of process exit.
package enum AssistCoreAIWorkerFrame {
    private static let version: UInt8 = 1
    private static let envelopeSize = 17 // Version byte and 16 UUID bytes.
    private static let requestHeaderSize = envelopeSize + 2
    private static let responseHeaderSize = envelopeSize + 1
    private static let textLimit = AssistProposalTarget.selectionAndCandidateByteLimit
    private static let instructionLimit = AssistCoreAIXPCMessage.instructionLimit

    package static let maximumRequestBytes = requestHeaderSize + textLimit + instructionLimit
    package static let maximumResponseBytes = responseHeaderSize + textLimit

    package static func encodeRequest(_ job: AssistCoreAIJob) -> Data? {
        guard case .gemma4E4BProviderV2 = job.model, case .rewrite = job.operation,
              AssistCoreAIXPCMessage.acceptsRequestText(job) else { return nil }
        var frame = envelope(job.requestID)
        let length = job.selectedSource.utf8.count
        frame.append(UInt8(length >> 8))
        frame.append(UInt8(truncatingIfNeeded: length))
        frame.append(contentsOf: job.selectedSource.utf8)
        frame.append(contentsOf: job.instruction.utf8)
        return frame
    }

    package static func decodeRequest(_ frame: Data) -> AssistCoreAIJob? {
        guard (requestHeaderSize...maximumRequestBytes).contains(frame.count),
              let id = decodeEnvelope(frame) else { return nil }
        let size = frame.dropFirst(envelopeSize).prefix(2)
        let length = Int(size[size.startIndex]) << 8 | Int(size[size.index(after: size.startIndex)])
        let bytes = frame.dropFirst(requestHeaderSize)
        guard (1...textLimit).contains(length), length <= bytes.count,
              bytes.count - length <= instructionLimit,
              let source = String(validating: bytes.prefix(length), as: UTF8.self),
              let instruction = String(validating: bytes.dropFirst(length), as: UTF8.self) else { return nil }
        let job = AssistCoreAIJob(requestID: id, model: .gemma4E4BProviderV2, operation: .rewrite,
                                  selectedSource: source, instruction: instruction)
        return AssistCoreAIXPCMessage.acceptsRequestText(job) ? job : nil
    }

    package static func encodeResponse(_ response: AssistGenerationResponse) -> Data? {
        var frame = envelope(response.requestID)
        switch response.result {
        case .success(let candidate):
            guard AssistCoreAIXPCMessage.isCompletionCandidate(candidate) else { return nil }
            frame.append(0)
            frame.append(contentsOf: candidate.utf8)
        case .failure(.unavailable): frame.append(1)
        case .failure(.interrupted): frame.append(2)
        case .failure(.timedOut): frame.append(3)
        case .failure(.cancelled): frame.append(4)
        case .failure(.systemUnavailable), .failure(.systemContextLimit): return nil
        }
        return frame
    }

    package static func decodeResponse(_ frame: Data, expectedRequestID: UUID) -> AssistGenerationResponse? {
        guard (responseHeaderSize...maximumResponseBytes).contains(frame.count),
              decodeEnvelope(frame) == expectedRequestID else { return nil }
        let payload = frame.dropFirst(envelopeSize)
        guard let status = payload.first else { return nil }
        let bytes = payload.dropFirst()
        if status == 0 {
            guard let candidate = String(validating: bytes, as: UTF8.self),
                  AssistCoreAIXPCMessage.isCompletionCandidate(candidate) else { return nil }
            return .init(requestID: expectedRequestID, result: .success(candidate))
        }
        guard bytes.isEmpty else { return nil }
        let failure: AssistGenerationResponse.Failure
        switch status {
        case 1: failure = .unavailable
        case 2: failure = .interrupted
        case 3: failure = .timedOut
        case 4: failure = .cancelled
        default: return nil
        }
        return .init(requestID: expectedRequestID, result: .failure(failure))
    }

    private static func envelope(_ id: UUID) -> Data {
        var frame = Data([version])
        withUnsafeBytes(of: id.uuid) { frame.append(contentsOf: $0) }
        return frame
    }

    // Call only after the caller has checked its minimum frame size.
    private static func decodeEnvelope(_ frame: Data) -> UUID? {
        guard frame.first == version else { return nil }
        let id = Array(frame.dropFirst().prefix(16))
        return UUID(uuid: (id[0], id[1], id[2], id[3], id[4], id[5], id[6], id[7],
                           id[8], id[9], id[10], id[11], id[12], id[13], id[14], id[15]))
    }
}
