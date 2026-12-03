import Foundation
import XPC

/// Wire values only. This codec neither opens nor authenticates an XPC connection.
package enum AssistCoreAIXPCMessage {
    private static let version: UInt64 = 1
    static let instructionLimit = 2_048
    private static let textLimit = AssistProposalTarget.selectionAndCandidateByteLimit

    private enum Status: UInt64 {
        case success = 0, unavailable = 1, interrupted = 2, timedOut = 3, cancelled = 4
    }

    private enum Confirmation: UInt64 { case probe = 1, reply = 2 }
    private enum Execution: UInt64 {
        case cancel = 1, finished = 2, inspectPack = 3, packObservation = 4
        case acquirePack = 5, removePack = 6, acquisitionResult = 7, removalResult = 8
    }

    package enum ManagedMutation: Sendable, Equatable {
        case acquire, remove
    }

    /// These outcomes do not authorize a model load or confirm that OS work stopped.
    package enum ManagedMutationOutcome: UInt64, Sendable {
        case unsupported = 1, unconfigured = 2, busy = 3, cancelledBeforeStart = 4
        case expectedVersionReported = 5, notLocallyConfirmed = 6, versionMismatch = 7
        case noLongerReported = 8, outcomeUnconfirmed = 9

        fileprivate func applies(to action: ManagedMutation) -> Bool {
            switch self {
            case .expectedVersionReported: action == .acquire
            case .notLocallyConfirmed, .versionMismatch, .noLongerReported: action == .remove
            case .unsupported, .unconfigured, .busy, .cancelledBeforeStart, .outcomeUnconfirmed: true
            }
        }
    }

    /// An offline observation, not proof of verified assets or permission to load.
    package enum ManagedStatus: UInt64, Sendable {
        case unsupported = 1, unconfigured, busy, notLocallyReported, expectedVersionReported
        case versionMismatch, staleOrObsolete, indeterminate, cancelled
    }

    /// Use a fresh nonce for each new connection. The probe carries no document text.
    package static func makeConfirmationProbe(nonce: UUID) -> xpc_object_t {
        confirmation(.probe, nonce: nonce)
    }

    package static func replyToConfirmationProbe(_ message: xpc_object_t) -> xpc_object_t? {
        guard let nonce = confirmationProbeNonce(message) else { return nil }
        return confirmation(.reply, nonce: nonce)
    }

    static func confirmationProbeNonce(_ message: xpc_object_t) -> UUID? {
        readConfirmation(.probe, in: message)
    }

    /// Correlates the reply only. Peer identity must be enforced by XPC on the same session.
    package static func matchesConfirmationReply(_ message: xpc_object_t, nonce: UUID) -> Bool {
        readConfirmation(.reply, in: message) == nonce
    }

    private static func confirmation(_ kind: Confirmation, nonce: UUID) -> xpc_object_t {
        let message = envelope(id: nonce)
        xpc_dictionary_set_uint64(message, "confirmation", kind.rawValue)
        return message
    }

    private static func readConfirmation(_ kind: Confirmation, in message: xpc_object_t) -> UUID? {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, xpc_dictionary_get_count(message) == 3,
              number("confirmation", in: message) == kind.rawValue else { return nil }
        return readEnvelope(message)
    }

    package static func acceptsRequestText(_ job: AssistCoreAIJob) -> Bool {
        !job.selectedSource.isEmpty && isWireText(job.selectedSource.utf8, limit: textLimit)
            && isWireText(job.instruction.utf8, limit: instructionLimit)
    }

    package static func encodeRequest(_ job: AssistCoreAIJob) -> xpc_object_t? {
        guard acceptsRequestText(job) else { return nil }
        let message = envelope(id: job.requestID)
        switch job.model {
        case .gemma4E4BProviderV2: xpc_dictionary_set_uint64(message, "model", 1)
        }
        switch job.operation {
        case .rewrite: xpc_dictionary_set_uint64(message, "operation", 1)
        }
        setText(job.selectedSource, key: "selection", in: message)
        setText(job.instruction, key: "instruction", in: message)
        return message
    }

    package static func decodeRequest(_ message: xpc_object_t) -> AssistCoreAIJob? {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, xpc_dictionary_get_count(message) == 6,
              let id = readEnvelope(message), number("model", in: message) == 1,
              number("operation", in: message) == 1,
              let selection = readText("selection", in: message, limit: textLimit), !selection.isEmpty,
              let instruction = readText("instruction", in: message, limit: instructionLimit) else { return nil }
        return .init(requestID: id, model: .gemma4E4BProviderV2, operation: .rewrite,
                     selectedSource: selection, instruction: instruction)
    }

    /// A stop request, not an acknowledgement. Carries no manuscript or candidate.
    package static func encodeCancellation(requestID: UUID, sessionNonce: UUID) -> xpc_object_t {
        execution(.cancel, requestID: requestID, sessionNonce: sessionNonce)
    }

    package static func matchesCancellation(
        _ message: xpc_object_t, expectedID: UUID, sessionNonce: UUID
    ) -> Bool {
        matchesExecution(.cancel, in: message, expectedID: expectedID, sessionNonce: sessionNonce)
            && xpc_dictionary_get_count(message) == 4
    }

    /// The execution owner may send this only after the work has ended or was never started.
    /// IDs correlate the message; the transport must enforce peer identity on the same session.
    package static func encodeCompletion(
        _ response: AssistGenerationResponse, sessionNonce: UUID
    ) -> xpc_object_t? {
        let message = execution(.finished, requestID: response.requestID, sessionNonce: sessionNonce)
        let status: Status
        switch response.result {
        case .success(let candidate):
            guard isCompletionCandidate(candidate) else { return nil }
            setText(candidate, key: "candidate", in: message)
            status = .success
        case .failure(.unavailable): status = .unavailable
        case .failure(.interrupted): status = .interrupted
        case .failure(.timedOut): status = .timedOut
        case .failure(.cancelled): status = .cancelled
        case .failure(.systemUnavailable), .failure(.systemContextLimit): return nil
        }
        xpc_dictionary_set_uint64(message, "status", status.rawValue)
        return message
    }

    package static func decodeCompletion(
        _ message: xpc_object_t, expectedID: UUID, sessionNonce: UUID
    ) -> AssistGenerationResponse? {
        guard matchesExecution(.finished, in: message, expectedID: expectedID, sessionNonce: sessionNonce),
              let value = number("status", in: message), let status = Status(rawValue: value),
              xpc_dictionary_get_count(message) == (status == .success ? 6 : 5) else { return nil }
        let result: Result<String, AssistGenerationResponse.Failure>
        switch status {
        case .success:
            guard let candidate = readText("candidate", in: message, limit: textLimit),
                  !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            result = .success(candidate)
        case .unavailable: result = .failure(.unavailable)
        case .interrupted: result = .failure(.interrupted)
        case .timedOut: result = .failure(.timedOut)
        case .cancelled: result = .failure(.cancelled)
        }
        return .init(requestID: expectedID, result: result)
    }

    package static func encodeManagedStatusRequest(requestID: UUID, sessionNonce: UUID) -> xpc_object_t {
        execution(.inspectPack, requestID: requestID, sessionNonce: sessionNonce)
    }

    static func decodeManagedStatusRequest(_ message: xpc_object_t, sessionNonce: UUID) -> UUID? {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, xpc_dictionary_get_count(message) == 4,
              number("execution", in: message) == Execution.inspectPack.rawValue,
              readUUID("session", in: message) == sessionNonce else { return nil }
        return readEnvelope(message)
    }

    static func encodeManagedStatusReply(_ status: ManagedStatus, requestID: UUID, sessionNonce: UUID) -> xpc_object_t {
        let message = execution(.packObservation, requestID: requestID, sessionNonce: sessionNonce)
        xpc_dictionary_set_uint64(message, "packStatus", status.rawValue)
        return message
    }

    package static func decodeManagedStatusReply(
        _ message: xpc_object_t, expectedID: UUID, sessionNonce: UUID
    ) -> ManagedStatus? {
        guard matchesExecution(.packObservation, in: message, expectedID: expectedID, sessionNonce: sessionNonce),
              xpc_dictionary_get_count(message) == 5, let value = number("packStatus", in: message) else { return nil }
        return ManagedStatus(rawValue: value)
    }

    package static func encodeManagedMutationRequest(
        _ action: ManagedMutation, requestID: UUID, sessionNonce: UUID
    ) -> xpc_object_t {
        execution(action == .acquire ? .acquirePack : .removePack, requestID: requestID, sessionNonce: sessionNonce)
    }

    static func decodeManagedMutationRequest(
        _ message: xpc_object_t, sessionNonce: UUID
    ) -> (action: ManagedMutation, id: UUID)? {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, xpc_dictionary_get_count(message) == 4,
              readUUID("session", in: message) == sessionNonce, let id = readEnvelope(message) else { return nil }
        switch number("execution", in: message) {
        case Execution.acquirePack.rawValue: return (.acquire, id)
        case Execution.removePack.rawValue: return (.remove, id)
        default: return nil
        }
    }

    static func encodeManagedMutationReply(
        _ outcome: ManagedMutationOutcome, action: ManagedMutation, requestID: UUID, sessionNonce: UUID
    ) -> xpc_object_t? {
        guard outcome.applies(to: action) else { return nil }
        let message = execution(action == .acquire ? .acquisitionResult : .removalResult,
                                requestID: requestID, sessionNonce: sessionNonce)
        xpc_dictionary_set_uint64(message, "packOutcome", outcome.rawValue)
        return message
    }

    package static func decodeManagedMutationReply(
        _ message: xpc_object_t, action: ManagedMutation, expectedID: UUID, sessionNonce: UUID
    ) -> ManagedMutationOutcome? {
        let kind: Execution = action == .acquire ? .acquisitionResult : .removalResult
        guard matchesExecution(kind, in: message, expectedID: expectedID, sessionNonce: sessionNonce),
              xpc_dictionary_get_count(message) == 5, let value = number("packOutcome", in: message),
              let outcome = ManagedMutationOutcome(rawValue: value), outcome.applies(to: action) else { return nil }
        return outcome
    }

    private static func execution(_ kind: Execution, requestID: UUID, sessionNonce: UUID) -> xpc_object_t {
        let message = envelope(id: requestID)
        xpc_dictionary_set_uint64(message, "execution", kind.rawValue)
        setUUID(sessionNonce, key: "session", in: message)
        return message
    }

    private static func matchesExecution(
        _ kind: Execution, in message: xpc_object_t, expectedID: UUID, sessionNonce: UUID
    ) -> Bool {
        xpc_get_type(message) == XPC_TYPE_DICTIONARY
            && readEnvelope(message) == expectedID
            && number("execution", in: message) == kind.rawValue
            && readUUID("session", in: message) == sessionNonce
    }

    private static func envelope(id: UUID) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, "version", version)
        setUUID(id, key: "id", in: message)
        return message
    }

    private static func readEnvelope(_ message: xpc_object_t) -> UUID? {
        guard number("version", in: message) == version else { return nil }
        return readUUID("id", in: message)
    }

    private static func setUUID(_ id: UUID, key: String, in message: xpc_object_t) {
        var bytes = id.uuid
        withUnsafePointer(to: &bytes) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: 16) {
                xpc_dictionary_set_uuid(message, key, $0)
            }
        }
    }

    private static func readUUID(_ key: String, in message: xpc_object_t) -> UUID? {
        guard let bytes = xpc_dictionary_get_uuid(message, key) else { return nil }
        return withExtendedLifetime(message) { NSUUID(uuidBytes: bytes) as UUID }
    }

    private static func number(_ key: String, in message: xpc_object_t) -> UInt64? {
        guard let field = xpc_dictionary_get_value(message, key), xpc_get_type(field) == XPC_TYPE_UINT64 else { return nil }
        return xpc_uint64_get_value(field)
    }

    private static func setText(_ text: String, key: String, in message: xpc_object_t) {
        Data(text.utf8).withUnsafeBytes { xpc_dictionary_set_data(message, key, $0.baseAddress, $0.count) }
    }

    private static func readText(_ key: String, in message: xpc_object_t, limit: Int) -> String? {
        guard let field = xpc_dictionary_get_value(message, key), xpc_get_type(field) == XPC_TYPE_DATA else { return nil }
        let length = xpc_data_get_length(field)
        // The OS has already received the object. Reject before copying or decoding text in Swift.
        guard length <= limit else { return nil }
        if length == 0 { return "" }
        guard let pointer = xpc_data_get_bytes_ptr(field) else { return nil }
        return withExtendedLifetime(field) {
            let bytes = UnsafeRawBufferPointer(start: pointer, count: length)
            guard isWireText(bytes, limit: limit) else { return nil }
            // These are text bytes, not a file encoding header. Preserve a leading U+FEFF.
            return String(validating: bytes, as: UTF8.self)
        }
    }

    package static func isCompletionCandidate(_ candidate: String) -> Bool {
        isWireText(candidate.utf8, limit: textLimit)
            && !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isWireText(_ bytes: some Collection<UInt8>, limit: Int) -> Bool {
        let prefix = bytes.prefix(limit + 1)
        return prefix.count <= limit && !prefix.contains { ($0 < 32 && $0 != 9 && $0 != 10 && $0 != 13) || $0 == 127 }
    }
}
