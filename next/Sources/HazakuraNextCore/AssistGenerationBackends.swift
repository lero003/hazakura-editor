import Foundation

/// Value boundary for a selected Core AI model. No editor, file or model-storage authority.
package struct AssistCoreAIJob: Sendable {
    package enum Model: String, Sendable {
        case gemma4E4BProviderV2 = "apple:core-ai:gemma-4-e4b-it-int4-provider-v2"
    }

    package let requestID: UUID
    package let model: Model
    package let operation: AssistGenerationRequest.Operation
    package let selectedSource: String
    package let instruction: String

    package init(requestID: UUID, model: Model, operation: AssistGenerationRequest.Operation,
                 selectedSource: String, instruction: String) {
        self.requestID = requestID
        self.model = model
        self.operation = operation
        self.selectedSource = selectedSource
        self.instruction = instruction
    }
}

/// Dispatches an explicit backend choice within the caller's shared generation slot.
/// Returning from an endpoint must mean execution has ended or was never started.
/// Connection loss alone is not sufficient.
package struct AssistGenerationBackends: Sendable {
    // A throw, like a return, must mean the execution has ended or was never submitted.
    package typealias CoreAI = @Sendable (AssistCoreAIJob, ContinuousClock.Instant, @escaping AssistGenerationCoordinator.TransportLossReporter) async throws -> AssistGenerationResponse?

    private let system: AssistGenerationCoordinator.Backend
    private let coreAI: CoreAI?
    package var hasCoreAI: Bool { coreAI != nil }

    package init(system: @escaping AssistGenerationCoordinator.Backend, coreAI: CoreAI? = nil) {
        self.system = system
        self.coreAI = coreAI
    }

    package func generate(
        _ request: AssistGenerationRequest, deadline: ContinuousClock.Instant,
        reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter
    ) async -> AssistGenerationResponse? {
        func fail(_ reason: AssistGenerationResponse.Failure) -> AssistGenerationResponse {
            .init(requestID: request.requestID, result: .failure(reason))
        }
        guard !Task.isCancelled else { return fail(.cancelled) }
        switch request.backend {
        case .syntheticFixture:
            return fail(.unavailable)
        case .systemDefault:
            return await system(request)
        case .coreAI(let model):
            guard let coreAI else { return fail(.unavailable) }
            let job = AssistCoreAIJob(requestID: request.requestID, model: model, operation: request.operation,
                                      selectedSource: request.selectedSource, instruction: request.instruction)
            let reply: AssistGenerationResponse?
            do {
                reply = try await coreAI(job, deadline, reportTransportLoss)
            } catch {
                if Task.isCancelled || error is CancellationError { return fail(.cancelled) }
                switch error as? AssistCoreAIXPCProbe.Failure {
                case .deadlineElapsed: return fail(.timedOut)
                case .unavailable: return fail(.unavailable)
                default: return fail(.interrupted)
                }
            }
            guard !Task.isCancelled else { return fail(.cancelled) }
            guard let reply, reply.requestID == request.requestID else { return fail(.interrupted) }
            if case .success(let candidate) = reply.result {
                let limit = AssistProposalTarget.selectionAndCandidateByteLimit
                guard candidate.utf8.prefix(limit + 1).count <= limit,
                      !candidate.utf8.contains(where: { ($0 < 32 && $0 != 9 && $0 != 10 && $0 != 13) || $0 == 127 }),
                      !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return fail(.interrupted)
                }
            }
            return reply
        }
    }
}
