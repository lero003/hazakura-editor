import Foundation
import XPC

/// Wire values only. This codec neither opens nor authenticates an XPC connection.
package enum AssistCoreAIXPCMessage {
    private static let version: UInt64 = 1
    private static let instructionLimit = 2_048
    private static let textLimit = AssistProposalTarget.selectionAndCandidateByteLimit

    private enum Status: UInt64 {
        case success = 0, unavailable = 1, interrupted = 2, timedOut = 3, cancelled = 4
    }

    private enum Confirmation: UInt64 { case probe = 1, reply = 2 }

    /// Use a fresh nonce for each new connection. The probe carries no document text.
    package static func makeConfirmationProbe(nonce: UUID) -> xpc_object_t {
        confirmation(.probe, nonce: nonce)
    }

    package static func replyToConfirmationProbe(_ message: xpc_object_t) -> xpc_object_t? {
        guard let nonce = readConfirmation(.probe, in: message) else { return nil }
        return confirmation(.reply, nonce: nonce)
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

    package static func encodeRequest(_ job: AssistCoreAIJob) -> xpc_object_t? {
        guard !job.selectedSource.isEmpty, isWireText(job.selectedSource.utf8, limit: textLimit),
              isWireText(job.instruction.utf8, limit: instructionLimit) else { return nil }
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

    package static func encodeResponse(_ response: AssistGenerationResponse) -> xpc_object_t? {
        let message = envelope(id: response.requestID)
        let status: Status
        switch response.result {
        case .success(let candidate):
            guard isWireText(candidate.utf8, limit: textLimit),
                  !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            setText(candidate, key: "candidate", in: message)
            status = .success
        case .failure(.unavailable): status = .unavailable
        case .failure(.interrupted): status = .interrupted
        case .failure(.timedOut): status = .timedOut
        case .failure(.cancelled): status = .cancelled
        }
        xpc_dictionary_set_uint64(message, "status", status.rawValue)
        return message
    }

    package static func decodeResponse(_ message: xpc_object_t, expectedID: UUID) -> AssistGenerationResponse? {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, readEnvelope(message) == expectedID,
              let value = number("status", in: message), let status = Status(rawValue: value),
              xpc_dictionary_get_count(message) == (status == .success ? 4 : 3) else { return nil }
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

    private static func envelope(id: UUID) -> xpc_object_t {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_uint64(message, "version", version)
        var bytes = id.uuid
        withUnsafePointer(to: &bytes) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: 16) {
                xpc_dictionary_set_uuid(message, "id", $0)
            }
        }
        return message
    }

    private static func readEnvelope(_ message: xpc_object_t) -> UUID? {
        guard number("version", in: message) == version,
              let bytes = xpc_dictionary_get_uuid(message, "id") else { return nil }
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

    private static func isWireText(_ bytes: some Collection<UInt8>, limit: Int) -> Bool {
        let prefix = bytes.prefix(limit + 1)
        return prefix.count <= limit && !prefix.contains { ($0 < 32 && $0 != 9 && $0 != 10 && $0 != 13) || $0 == 127 }
    }
}
