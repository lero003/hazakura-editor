import BackgroundAssets
import Foundation
import Synchronization
import XPC

/// Internal entry point for the signed inference service. Not installed by the
/// development probe or editor. The dedicated service must be the sole reaper.
package enum AssistCoreAIXPCServiceListener {
    package static let hostID = "dev.hazakura.editor.next.dev"
    package static let serviceID = "dev.hazakura.editor.next.core-ai.service.dev"

    /// The service supplies distribution configuration and a stable private parent.
    /// Neither is accepted from the peer, and this does not acquire model assets.
    @available(macOS 27.2, *)
    package static func makeManagedListener(
        using configuredManager: AssetPackManager, expectedVersion: Int, privateStageParent: URL
    ) throws -> XPCListener {
        guard expectedVersion > 0 else { throw AssistCoreAIManagedPack.VerificationError.unconfiguredVersion }
        let owner = AssistCoreAIServiceExecution.makeManagedOwner(
            using: configuredManager, expectedVersion: expectedVersion, privateStageParent: privateStageParent
        )
        return try makeListener(owner: owner)
    }

    /// For a service bootstrapped from verified distribution configuration only.
    /// The service does not own an asset manager or a user registration. Its
    /// peers may submit only the fixed read-only descriptor set for generation.
    @available(macOS 27.2, *)
    package static func makeHostManagedTransferListener(privateStageParent: URL) throws -> XPCListener {
        let owner = AssistCoreAIServiceExecution.makeHostManagedTransferOwner(privateStageParent: privateStageParent)
        let connections = Connections(externalTransferPins: AssistCoreAIManagedPayload.pinnedFiles,
                                      requestPolicy: .hostManagedTransferOnly)
        return try makeListener(owner: owner, connections: connections)
    }

    private static func makeListener(owner: AssistCoreAIXPCExecutionOwner,
                                     connections: Connections = Connections()) throws -> XPCListener {
        let host = XPCPeerRequirement.isFromSameTeam(andMatchesSigningIdentifier: AssistCoreAISignedConfiguration.Lane.running.host)
        return try XPCListener(service: AssistCoreAISignedConfiguration.Lane.running.service, requirement: host) { incoming in
            connections.accept(incoming, owner: owner) { inactiveSession in
                // The listener's requirement is not inherited by accepted sessions.
                inactiveSession.setPeerRequirement(host)
            }
        }
    }

    final class Connections: Sendable {
        private enum Entry {
            case reserved, accepted(XPCSession)
        }

        private static let capacity = 4
        private let entries = Mutex<[UUID: Entry]>([:])
        private let externalTransferPins: [AssistCoreAIManagedPayload.FilePin]?
        private let requestPolicy: AssistCoreAIXPCServiceSession.RequestPolicy

        init(externalTransferPins: [AssistCoreAIManagedPayload.FilePin]? = nil,
             requestPolicy: AssistCoreAIXPCServiceSession.RequestPolicy = .defaultRequests) {
            self.externalTransferPins = externalTransferPins
            self.requestPolicy = requestPolicy
        }

        func accept(
            _ incoming: XPCListener.IncomingSessionRequest, owner: AssistCoreAIXPCExecutionOwner,
            configure: (XPCSession) -> Void
        ) -> XPCListener.IncomingSessionRequest.Decision {
            let id = UUID()
            guard entries.withLock({ entries in
                guard entries.count < Self.capacity else { return false }
                entries[id] = .reserved
                return true
            }) else { return incoming.reject(reason: "Too many Core AI sessions") }

            return incoming.accept { inactiveSession in
                configure(inactiveSession)
                entries.withLock { $0[id] = .accepted(inactiveSession) }
                let handler = AssistCoreAIXPCServiceSession(owner: owner, externalTransferPins: externalTransferPins,
                                                             requestPolicy: requestPolicy, sendManagedStatus: {
                    [weak inactiveSession] status, id, nonce in
                    let message = AssistCoreAIXPCMessage.encodeManagedStatusReply(status, requestID: id,
                                                                                 sessionNonce: nonce)
                    try? inactiveSession?.send(message: XPCDictionary(message))
                }, sendManagedMutation: { [weak inactiveSession] action, outcome, id, nonce in
                    guard let inactiveSession, let message = AssistCoreAIXPCMessage.encodeManagedMutationReply(
                        outcome, action: action, requestID: id, sessionNonce: nonce
                    ) else { return }
                    try? inactiveSession.send(message: XPCDictionary(message))
                }) { [weak inactiveSession] response, nonce in
                    guard let inactiveSession,
                          let message = AssistCoreAIXPCMessage.encodeCompletion(response, sessionNonce: nonce)
                    else { return }
                    // A transport failure isn't a completion on another session.
                    try? inactiveSession.send(message: XPCDictionary(message))
                }
                return Peer(handler: handler, sendConfirmation: { [weak inactiveSession] reply in
                    try? inactiveSession?.send(message: reply)
                }, didCancel: { [weak self] draining in
                    // A cancelled peer with pending work still counts toward the
                    // limit. Otherwise rapid disconnects could queue extra jobs.
                    if let draining {
                        Task { [weak self] in
                            await draining.value
                            self?.remove(id)
                        }
                    } else {
                        self?.remove(id)
                    }
                })
            }
        }

        private func remove(_ id: UUID) {
            // Release the retained session outside the lock.
            let removed = entries.withLock { $0.removeValue(forKey: id) }
            withExtendedLifetime(removed) {}
        }

        deinit {
            let sessions = entries.withLock { entries in
                let sessions = entries.values.compactMap { entry -> XPCSession? in
                    if case .accepted(let session) = entry { return session }
                    return nil
                }
                entries.removeAll()
                return sessions
            }
            for session in sessions { session.cancel(reason: "Core AI listener ended") }
        }
    }

    private struct Peer: XPCPeerHandler {
        let handler: AssistCoreAIXPCServiceSession
        let sendConfirmation: @Sendable (XPCDictionary) -> Void
        let didCancel: @Sendable (Task<Void, Never>?) -> Void

        func handleIncomingRequest(_ input: XPCDictionary) -> XPCDictionary? {
            if let reply = handler.handleIncomingRequest(input) { sendConfirmation(reply) }
            return nil
        }

        func handleCancellation(error: XPCRichError) {
            didCancel(handler.disconnect())
        }
    }
}
