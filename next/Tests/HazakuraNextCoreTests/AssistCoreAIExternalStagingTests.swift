import CryptoKit
import Darwin
import Foundation
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIExternalStagingTests {
    private typealias Registration = AssistCoreAIExternalRegistration
    private typealias Payload = AssistCoreAIManagedPayload

    @Test func stagesOnlyPinnedBytesAndClosesSourceAccessBeforeUse() async throws {
        let fixture = try Fixture()
        let result = try await fixture.registration.withStagedPayload(
            in: fixture.parent, using: fixture.access, pins: fixture.pins
        ) { tree in
            #expect(!fixture.isScoped)
            #expect(tree.deletingLastPathComponent().path == fixture.parent.path)
            let entries = try FileManager.default.subpathsOfDirectory(atPath: tree.path)
            #expect(Set(entries) == ["decoder", "decoder/weights.bin"])
            let bytes = try Data(contentsOf: tree.appending(path: "decoder/weights.bin"))
            #expect(bytes == fixture.bytes)
            return 42
        }
        #expect(result == 42)
        #expect(fixture.scopeEvents == [true, false])
        try fixture.expectUnchangedAndClean()
    }

    @Test(arguments: Rejection.allCases)
    func invalidSourceNeverReachesTheConsumer(_ rejection: Rejection) async throws {
        let fixture = try Fixture()
        switch rejection {
        case .stale: fixture.stale = true
        case .denied: fixture.allowed = false
        case .wrongDigest: try Data([0, 1, 2]).write(to: fixture.sourceFile)
        case .extraEntry: try Data().write(to: fixture.source.appending(component: "unexpected"))
        }
        await confirmation(expectedCount: 0) { used in
            await #expect(throws: (any Error).self) {
                try await fixture.registration.withStagedPayload(
                    in: fixture.parent, using: fixture.access, pins: fixture.pins
                ) { _ in used() }
            }
        }
        #expect(fixture.scopeEvents == (rejection == .stale || rejection == .denied ? [] : [true, false]))
        try fixture.expectUnchangedAndClean(expectedBytes: rejection == .wrongDigest ? Data([0, 1, 2]) : fixture.bytes)
    }

    @Test(arguments: [false, true])
    func refusesAStagingParentInTheSourceWithoutCreatingADirectory(_ useSubfolder: Bool) async throws {
        let fixture = try Fixture()
        let parent = useSubfolder ? fixture.sourceFile.deletingLastPathComponent() : fixture.source
        try FileManager.default.setAttributes([.posixPermissions: 0o700, .modificationDate: Date(timeIntervalSince1970: 1_500_000_000)],
                                              ofItemAtPath: parent.path)
        func parentModificationDate() throws -> Date {
            let attributes = try FileManager.default.attributesOfItem(atPath: parent.path)
            return try #require(attributes[.modificationDate] as? Date)
        }
        let originalDate = try parentModificationDate()
        await confirmation(expectedCount: 0) { used in
            await #expect(throws: Payload.StagingError.invalidDirectory) {
                try await fixture.registration.withStagedPayload(
                    in: parent, using: fixture.access, pins: fixture.pins
                ) { _ in used() }
            }
        }
        #expect(try parentModificationDate() == originalDate)
        #expect(fixture.scopeEvents == [true, false])
        try fixture.expectUnchangedAndClean()
    }

    enum Rejection: CaseIterable { case stale, denied, wrongDigest, extraEntry }

    private final class Fixture {
        let root: URL
        let source: URL
        let sourceFile: URL
        let parent: URL
        let bytes = Data([0x00, 0xff, 0x01])
        let registration: Registration
        var scopeEvents: [Bool] = []
        var stale = false
        var allowed = true
        var isScoped: Bool { scopeEvents.last == true }
        var pins: [Payload.FilePin] {
            [.init(path: "decoder/weights.bin", byteCount: bytes.count,
                   sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())]
        }

        init() throws {
            let temporary = FileManager.default.temporaryDirectory
            let actualPath = temporary.withUnsafeFileSystemRepresentation { $0.flatMap { realpath($0, nil) } }
            let path = try #require(actualPath)
            defer { free(path) }
            root = URL(filePath: String(cString: path)).appending(component: UUID().uuidString, directoryHint: .isDirectory)
            source = root.appending(component: "source", directoryHint: .isDirectory)
            sourceFile = source.appending(path: "decoder/weights.bin")
            parent = root.appending(component: "private", directoryHint: .isDirectory)
            registration = try Registration(bookmark: Data([1]))
            try FileManager.default.createDirectory(at: sourceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try bytes.write(to: sourceFile)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        var access: Registration.Access {
            .init(makeBookmark: { _ in throw Registration.Failure.invalidBookmark },
                  resolveBookmark: { _ in (self.source, self.stale) },
                  startAccess: { _ in
                      if self.allowed { self.scopeEvents.append(true) }
                      return self.allowed
                  }, stopAccess: { _ in self.scopeEvents.append(false) },
                  verifyPayload: { _, _ in
                      Issue.record("Do not perform a separate verification read before staging")
                      return false
                  })
        }

        func expectUnchangedAndClean(expectedBytes: Data? = nil) throws {
            #expect(try Data(contentsOf: sourceFile) == (expectedBytes ?? bytes))
            #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
        }
    }
}
