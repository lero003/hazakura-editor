import Foundation
import Testing
@testable import HazakuraNext
@testable import HazakuraNextCore

@MainActor
struct CoreAIExternalModelManagementTests {
    private typealias Record = AssistCoreAIExternalRegistrationStore.Record

    private enum Event: Equatable, Sendable {
        case load, register(URL), revalidate(Data), unregister(UUID)
    }

    private actor Calls {
        private(set) var events: [Event] = []

        func record(_ event: Event) { events.append(event) }

        func load(_ initial: Record, then replacement: Record) -> Record {
            let record = events.contains(.load) ? replacement : initial
            events.append(.load)
            return record
        }
    }

    private static func makeRecord() throws -> Record {
        Record(id: UUID(), registration: try .init(bookmark: Data([1, 2, 3])))
    }

    @Test func registrationRequiresAnExplicitInspectionThatFindsNoRecord() async throws {
        let calls = Calls()
        let record = try Self.makeRecord()
        let folder = URL.temporaryDirectory.appending(path: "synthetic-model", directoryHint: .isDirectory)
        let management = CoreAIExternalModelManagement(access: .init(load: {
            await calls.record(.load)
            return nil
        }, register: { url in
            await calls.record(.register(url))
            return record
        }, revalidate: { registration in
            await calls.record(.revalidate(registration.bookmark))
        }, unregister: { id in
            await calls.record(.unregister(id))
        }))

        #expect(management.status == .unchecked)
        #expect(management.removalOffer == nil)
        #expect(management.isBusy == false)
        #expect(management.canRegister == false)
        #expect(management.register(folder) == nil)
        #expect(await calls.events.isEmpty)

        let inspection = try #require(management.inspect())
        #expect(management.isBusy)
        #expect(management.inspect() == nil)
        #expect(management.register(folder) == nil)
        await inspection.value
        #expect(management.status == .notRegistered)
        #expect(management.canRegister)
        #expect(await calls.events == [.load])

        let registration = try #require(management.register(folder))
        #expect(management.register(folder) == nil)
        await registration.value
        #expect(management.status == .verified)
        #expect(management.removalOffer == record.id)
        #expect(management.canRegister == false)
        #expect(management.isBusy == false)
        #expect(await calls.events == [.load, .register(folder)])
    }

    @Test func staleBookmarkRemainsRemovableOnlyWithItsConfirmedID() async throws {
        let calls = Calls()
        let record = try Self.makeRecord()
        let management = CoreAIExternalModelManagement(access: .init(load: {
            await calls.record(.load)
            return record
        }, register: { url in
            await calls.record(.register(url))
            return record
        }, revalidate: { registration in
            await calls.record(.revalidate(registration.bookmark))
            throw AssistCoreAIExternalRegistration.Failure.staleBookmark
        }, unregister: { id in
            await calls.record(.unregister(id))
        }))

        let inspection = try #require(management.inspect())
        await inspection.value
        #expect(management.status == .unusable)
        #expect(management.canRegister == false)
        #expect(management.removalOffer == record.id)
        #expect(management.unregister(expected: UUID()) == nil)

        let removal = try #require(management.unregister(expected: record.id))
        #expect(management.unregister(expected: record.id) == nil)
        await removal.value
        #expect(management.removalOffer == nil)
        #expect(management.unregister(expected: record.id) == nil)
        #expect(await calls.events == [.load, .revalidate(record.registration.bookmark), .load, .unregister(record.id)])
    }

    @Test func corruptStoreIsNotTreatedAsAnAbsentRegistration() async throws {
        let calls = Calls()
        let record = try Self.makeRecord()
        let folder = URL.temporaryDirectory.appending(path: "synthetic-model", directoryHint: .isDirectory)
        let management = CoreAIExternalModelManagement(access: .init(load: {
            await calls.record(.load)
            throw AssistCoreAIExternalRegistrationStore.Failure.corruptRecord
        }, register: { url in
            await calls.record(.register(url))
            return record
        }, revalidate: { registration in
            await calls.record(.revalidate(registration.bookmark))
        }, unregister: { id in
            await calls.record(.unregister(id))
        }))

        let inspection = try #require(management.inspect())
        await inspection.value
        #expect(management.status == .unavailable)
        #expect(management.removalOffer == nil)
        #expect(management.canRegister == false)
        #expect(management.register(folder) == nil)
        #expect(management.unregister(expected: record.id) == nil)
        #expect(await calls.events == [.load])
    }

    @Test func inspectionRejectsARegistrationReplacedDuringValidation() async throws {
        let calls = Calls()
        let original = try Self.makeRecord()
        let replacement = try Self.makeRecord()
        let management = CoreAIExternalModelManagement(access: .init(load: {
            await calls.load(original, then: replacement)
        }, register: { _ in
            throw AssistCoreAIExternalRegistrationStore.Failure.alreadyRegistered
        }, revalidate: { registration in
            await calls.record(.revalidate(registration.bookmark))
        }, unregister: { id in
            await calls.record(.unregister(id))
        }))

        let inspection = try #require(management.inspect())
        await inspection.value
        #expect(management.status == .unavailable)
        #expect(management.removalOffer == nil)
        #expect(management.canRegister == false)
        #expect(management.unregister(expected: original.id) == nil)
        #expect(management.unregister(expected: replacement.id) == nil)
        #expect(await calls.events == [.load, .revalidate(original.registration.bookmark), .load])
    }

    @Test(.timeLimit(.minutes(1))) func invalidationDiscardsSuccessfulLateValidation() async throws {
        let record = try Self.makeRecord()
        let (started, signalStarted) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (release, signalRelease) = AsyncStream<Void>.makeStream()
        defer {
            signalRelease.finish()
            signalStarted.finish()
        }
        let management = CoreAIExternalModelManagement(access: .init(load: { record }, register: { _ in
            throw AssistCoreAIExternalRegistration.Failure.unsupportedPayload
        }, revalidate: { registration in
            signalStarted.yield(registration.bookmark)
            // Simulate validation that returns success even after its caller is cancelled.
            await Task.detached { for await _ in release { break } }.value
        }, unregister: { _ in }))

        let inspection = try #require(management.inspect())
        var events = started.makeAsyncIterator()
        let bookmark = await events.next()
        try #require(bookmark == record.registration.bookmark)
        management.invalidate()
        #expect(management.status == .unchecked)
        #expect(management.removalOffer == nil)

        signalRelease.finish()
        await inspection.value
        #expect(management.status == .unchecked)
        #expect(management.removalOffer == nil)
        #expect(management.canRegister == false)
        #expect(management.unregister(expected: record.id) == nil)
    }
}
