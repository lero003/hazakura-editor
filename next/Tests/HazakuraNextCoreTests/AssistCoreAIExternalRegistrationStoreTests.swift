import Darwin
import Foundation
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIExternalRegistrationStoreTests {
    @Test func persistsOneRecordAndUnregistersOnlyThatRecord() async throws {
        let fixture = try Fixture()
        let store = Store(directory: fixture.directory)
        let reopened = Store(directory: fixture.directory)
        let initial = try await store.load()
        #expect(initial == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))

        let registration = try AssistCoreAIExternalRegistration(bookmark: Data(repeating: 0x83, count: 64 * 1024))
        let first = try await store.save(registration)
        let loaded = try await reopened.load()
        #expect(loaded?.id == first.id)
        #expect(loaded?.registration.bookmark == registration.bookmark)
        await #expect(throws: Store.Failure.alreadyRegistered) { try await reopened.save(registration) }
        #expect(try fixture.permissions(fixture.directory) == 0o700)
        let file = try fixture.recordFile()
        #expect(try fixture.permissions(file) == 0o600)

        let asset = fixture.parent.appending(component: "external-model")
        let original = Data("unchanged".utf8)
        try original.write(to: asset)
        try await reopened.unregister(expected: first.id)
        let replacement = try await store.save(registration)
        #expect(replacement.id != first.id)
        await #expect(throws: Store.Failure.changed) { try await reopened.unregister(expected: first.id) }
        #expect(try await reopened.load()?.id == replacement.id)
        #expect(try Data(contentsOf: asset) == original)
    }

    @Test(arguments: [true, false]) func invalidRecordIsNotOverwrittenOrUnregistered(unknownVersion: Bool) async throws {
        let fixture = try Fixture()
        let store = Store(directory: fixture.directory)
        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([1, 2, 3]))
        let saved = try await store.save(registration)
        let file = try fixture.recordFile()
        var invalid = try Data(contentsOf: file)
        if unknownVersion { invalid[invalid.startIndex] = 0xff }
        else { _ = invalid.popLast() }
        try invalid.write(to: file)
        let failure: Store.Failure = unknownVersion ? .unsupportedVersion : .corruptRecord
        await #expect(throws: failure) { try await store.load() }
        await #expect(throws: failure) { try await store.save(registration) }
        await #expect(throws: failure) { try await store.unregister(expected: saved.id) }
        #expect(try Data(contentsOf: file) == invalid)
    }

    @Test func rejectsAnAliasedRecordWithoutChangingItsTarget() async throws {
        let fixture = try Fixture()
        let store = Store(directory: fixture.directory)
        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([7]))
        let saved = try await store.save(registration)
        let file = try fixture.recordFile()
        let target = fixture.parent.appending(component: "outside")
        let bytes = try Data(contentsOf: file)
        try bytes.write(to: target)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        await #expect(throws: Store.Failure.unsafeLocation) { try await store.load() }
        await #expect(throws: Store.Failure.unsafeLocation) { try await store.unregister(expected: saved.id) }
        #expect(try Data(contentsOf: target) == bytes)
    }

    @Test func refusesAnUnsafeDirectoryWithoutCreatingARecord() async throws {
        let fixture = try Fixture()
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o755])
        let store = Store(directory: fixture.directory)
        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([3]))
        await #expect(throws: Store.Failure.unsafeLocation) { try await store.save(registration) }
        let contents = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
        #expect(contents.isEmpty)
    }

    @Test func holdsOffWhileAnotherInstanceOwnsTheDirectoryLock() async throws {
        let fixture = try Fixture()
        let store = Store(directory: fixture.directory)
        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([3]))
        let saved = try await store.save(registration)
        let fd = open(fixture.directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(fd >= 0)
        defer { _ = close(fd) }
        let acquired = flock(fd, LOCK_EX | LOCK_NB)
        try #require(acquired == 0)

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                // A regression to blocking flock must fail instead of hanging CI.
                do { try await Task.sleep(for: .seconds(5)) }
                catch { return }
                Issue.record("Unregister did not return while the directory lock was held")
                _ = flock(fd, LOCK_UN)
            }
            defer { group.cancelAll() }
            await #expect(throws: Store.Failure.busy) { try await store.unregister(expected: saved.id) }
        }
        let released = flock(fd, LOCK_UN)
        try #require(released == 0)
        #expect(try await store.load()?.id == saved.id)
        try await store.unregister(expected: saved.id)
        #expect(try await store.load() == nil)
    }

    @Test func refusesARecordWithAnACLDespiteOwnerOnlyMode() async throws {
        let fixture = try Fixture()
        let store = Store(directory: fixture.directory)
        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([3]))
        let saved = try await store.save(registration)
        let file = try fixture.recordFile()
        let original = try Data(contentsOf: file)
        let acl = try #require(acl_from_text("!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:::allow:read\n"))
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        let result = acl_set_file(file.path, ACL_TYPE_EXTENDED, acl)
        try #require(result == 0)
        try #require(fixture.permissions(file) == 0o600)
        await #expect(throws: Store.Failure.unsafeLocation) { try await store.load() }
        await #expect(throws: Store.Failure.unsafeLocation) { try await store.unregister(expected: saved.id) }
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func doesNotCreateThroughASymbolicLinkToTheParent() async throws {
        let fixture = try Fixture()
        let alias = fixture.parent.appending(component: "alias", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: fixture.parent)
        let store = Store(directory: alias.appending(component: "registrations", directoryHint: .isDirectory))
        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([3]))
        await #expect(throws: Store.Failure.unsafeLocation) { try await store.save(registration) }
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))
    }

    @Test func ignoresAnInterruptedWriteUntilTheNextExplicitSave() async throws {
        let fixture = try Fixture()
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let pending = fixture.directory.appending(component: "external-model.pending")
        let incomplete = Data([1, 2, 3])
        try incomplete.write(to: pending)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pending.path)
        let store = Store(directory: fixture.directory)
        #expect(try await store.load() == nil)
        #expect(try Data(contentsOf: pending) == incomplete)

        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([4]))
        let saved = try await store.save(registration)
        #expect(!FileManager.default.fileExists(atPath: pending.path))
        #expect(try await store.load()?.id == saved.id)
    }

    @Test func executionPreparationRejectsAnOldSelectionBeforeReadingAssets() async throws {
        let fixture = try Fixture()
        let store = Store(directory: fixture.directory)
        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([1]))
        let selection = try await store.save(registration)
        try await store.unregister(expected: selection.id)
        let replacement = try await store.save(registration)

        await #expect(throws: Store.Failure.changed) {
            let _: Int = try await store.withStagedPayload(for: selection.id, stage: { _, _ in
                Issue.record("A stale selection must not start staging")
                return 0
            }, use: { _ in
                Issue.record("A stale selection must not start execution")
                return 0
            })
        }
        #expect(try await store.load()?.id == replacement.id)
    }

    @Test func replacingRegistrationDuringStagingPreventsTheConsumerFromStarting() async throws {
        let fixture = try Fixture()
        let store = Store(directory: fixture.directory)
        let otherWindow = Store(directory: fixture.directory)
        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([1]))
        let selection = try await store.save(registration)
        let stageRoot = fixture.parent.appending(component: "stage")

        await confirmation { staged -> Void in
            await #expect(throws: Store.Failure.changed) {
                let _: Int = try await store.withStagedPayload(for: selection.id, stage: { selected, consume in
                    #expect(selected.bookmark == registration.bookmark)
                    staged()
                    try await otherWindow.unregister(expected: selection.id)
                    _ = try await otherWindow.save(registration)
                    return try await consume(stageRoot)
                }, use: { _ in
                    Issue.record("An old registration must not launch the consumer")
                    return 0
                })
            }
        }
    }

    @Test(arguments: [false, true]) func executionResultRequiresTheSameRegistrationAfterStagingScopeEnds(
        removeDuringUse: Bool
    ) async throws {
        let fixture = try Fixture()
        let store = Store(directory: fixture.directory)
        let otherWindow = Store(directory: fixture.directory)
        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([1]))
        let selection = try await store.save(registration)
        let stageRoot = fixture.parent.appending(component: "stage")

        try await confirmation { used -> Void in
            try await confirmation { finishedStage -> Void in
                do {
                    let value: Int = try await store.withStagedPayload(for: selection.id, stage: { selected, consume in
                        defer { finishedStage() }
                        #expect(selected.bookmark == registration.bookmark)
                        return try await consume(stageRoot)
                    }, use: { root in
                        #expect(root == stageRoot)
                        if removeDuringUse { try await otherWindow.unregister(expected: selection.id) }
                        used()
                        return 42
                    })
                    #expect(!removeDuringUse)
                    #expect(value == 42)
                } catch Store.Failure.changed {
                    #expect(removeDuringUse)
                }
            }
        }
    }

    private typealias Store = AssistCoreAIExternalRegistrationStore

    private final class Fixture {
        let parent: URL
        let directory: URL

        init() throws {
            let url = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                   appropriateFor: FileManager.default.temporaryDirectory, create: true)
            let physicalPath = url.withUnsafeFileSystemRepresentation { $0.flatMap { realpath($0, nil) } }
            let path = try #require(physicalPath)
            defer { free(path) }
            parent = URL(filePath: String(cString: path), directoryHint: .isDirectory)
            directory = parent.appending(component: "registrations", directoryHint: .isDirectory)
        }

        deinit { try? FileManager.default.removeItem(at: parent) }

        func recordFile() throws -> URL {
            let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            try #require(entries.count == 1)
            return try #require(entries.first)
        }

        func permissions(_ url: URL) throws -> Int {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return try #require(attributes[.posixPermissions] as? Int)
        }
    }
}
