import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

@MainActor
struct CoreAIModelManagementTests {
    private actor Calls {
        var actions: [AssistCoreAIXPCMessage.ManagedMutation] = []
        var reads = 0

        func inspect(_ status: AssistCoreAIXPCMessage.ManagedStatus) -> AssistCoreAIXPCMessage.ManagedStatus {
            reads += 1
            return status
        }

        func mutate(_ action: AssistCoreAIXPCMessage.ManagedMutation) -> AssistCoreAIXPCMessage.ManagedMutationOutcome {
            actions.append(action)
            return action == .acquire ? .expectedVersionReported : .noLongerReported
        }
    }

    @Test func openingAndObservingDoNotAcquireUntilExplicitlyRequested() async throws {
        let calls = Calls()
        let management = CoreAIModelManagement(access: .init(
            inspect: { _ in await calls.inspect(.notLocallyReported) },
            mutate: { action, _ in await calls.mutate(action) }
        ))
        #expect(await calls.reads == 0)
        #expect(management.acquire() == nil)
        let inspection = try #require(management.inspect())
        #expect(management.inspect() == nil)
        await inspection.value
        #expect(await calls.actions.isEmpty)
        #expect(management.observation == .notLocallyReported)
        let acquisition = try #require(management.acquire())
        #expect(management.acquire() == nil)
        await acquisition.value
        #expect(await calls.actions == [.acquire])
        #expect(await calls.reads == 1)
        #expect(management.observation == nil)
        #expect(management.result == .mutation(action: .acquire, outcome: .expectedVersionReported))
        #expect(management.removalOffer == nil)
    }

    @Test func deletionRequiresTheCurrentObservationAndOnlyConsumesItOnce() async throws {
        let calls = Calls()
        let management = CoreAIModelManagement(access: .init(
            inspect: { _ in await calls.inspect(.expectedVersionReported) },
            mutate: { action, _ in await calls.mutate(action) }
        ))
        let firstRead = try #require(management.inspect())
        await firstRead.value
        let oldOffer = try #require(management.removalOffer)
        let secondRead = try #require(management.inspect())
        await secondRead.value
        let newOffer = try #require(management.removalOffer)
        #expect(oldOffer != newOffer)
        #expect(management.remove(offer: oldOffer) == nil)
        let removal = try #require(management.remove(offer: newOffer))
        #expect(management.remove(offer: newOffer) == nil)
        await removal.value
        #expect(await calls.actions == [.remove])
        #expect(management.result == .mutation(action: .remove, outcome: .noLongerReported))
        #expect(management.observation == nil)
    }

    @Test(.timeLimit(.minutes(1))) func stoppingWaitIgnoresLateMutationAndAllowsOnlyExplicitRecheck() async throws {
        let (started, signalStarted) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (finish, signalFinish) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let calls = Calls()
        let management = CoreAIModelManagement(access: .init(
            inspect: { _ in
                let read = await calls.reads
                return await calls.inspect(read == 0 ? .notLocallyReported : .busy)
            }, mutate: { action, _ in
                _ = await calls.mutate(action)
                signalStarted.yield(())
                await Task.detached { for await _ in finish { break } }.value
                return .expectedVersionReported
            }
        ))
        defer { signalFinish.finish(); signalStarted.finish() }
        let read = try #require(management.inspect())
        await read.value
        let work = try #require(management.acquire())
        var events = started.makeAsyncIterator()
        await events.next()
        management.stopWaiting()
        #expect(management.result == .mutation(action: .acquire, outcome: .outcomeUnconfirmed))
        #expect(management.acquire() == nil)
        let recheck = try #require(management.inspect())
        await recheck.value
        #expect(management.observation == .busy)
        signalFinish.yield(())
        await work.value
        #expect(management.result == .mutation(action: .acquire, outcome: .outcomeUnconfirmed))
        #expect(await calls.actions == [.acquire])
        #expect(await calls.reads == 2)
    }
}
