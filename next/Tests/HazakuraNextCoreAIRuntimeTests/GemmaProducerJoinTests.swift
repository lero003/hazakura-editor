import Testing
@testable import CoreAIKit

@Suite struct GemmaProducerJoinTests {
    enum Exit: CaseIterable, Sendable {
        case stopToken, eof, streamFailure, cancelledDuringConsumption, cancelledDuringJoin
    }

    private enum StreamFailure: Error { case failed }
    private enum Event: Equatable { case joining, joined, returned }
    private enum Outcome: Equatable { case stopped, noStop, failed, cancelled, unexpected }

    @Test(.timeLimit(.minutes(1)), arguments: Exit.allCases)
    func responseWaitsForTheProducerAndPreservesTheExit(_ exit: Exit) async {
        let (events, signal) = AsyncStream<Event>.makeStream()
        let (release, open) = AsyncStream<Void>.makeStream()
        // This producer is deliberately independent of the consumer's cancellation.
        let producer = Task.detached {
            for await _ in release { break }
        }
        let consumer = Task {
            let outcome: Outcome
            do {
                let stopped = try await KitGemmaExecutor.consumeAndJoinGeneration {
                    switch exit {
                    case .stopToken, .cancelledDuringJoin: return true
                    case .eof: return false
                    case .streamFailure: throw StreamFailure.failed
                    case .cancelledDuringConsumption:
                        withUnsafeCurrentTask { $0?.cancel() }
                        throw CancellationError()
                    }
                } stopAndWait: {
                    signal.yield(.joining)
                    await producer.value
                    signal.yield(.joined)
                }
                outcome = stopped ? .stopped : .noStop
            } catch is CancellationError {
                outcome = .cancelled
            } catch is StreamFailure {
                outcome = .failed
            } catch {
                outcome = .unexpected
            }
            signal.yield(.returned)
            signal.finish()
            return outcome
        }

        var iterator = events.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first == .joining)
        if exit == .cancelledDuringJoin { consumer.cancel() }
        open.yield(())
        open.finish()
        let second = await iterator.next()
        let third = await iterator.next()
        let end = await iterator.next()
        #expect(second == .joined)
        #expect(third == .returned)
        #expect(end == nil)
        let expected: Outcome = switch exit {
        case .stopToken: .stopped
        case .eof: .noStop
        case .streamFailure: .failed
        case .cancelledDuringConsumption, .cancelledDuringJoin: .cancelled
        }
        #expect(await consumer.value == expected)
        await producer.value
    }
}
