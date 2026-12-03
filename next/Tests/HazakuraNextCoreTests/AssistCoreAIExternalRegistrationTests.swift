import Darwin
import Foundation
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIExternalRegistrationTests {
    private typealias Registration = AssistCoreAIExternalRegistration
    private typealias Failure = Registration.Failure

    private let selected = URL(filePath: "/synthetic/selected-model", directoryHint: .isDirectory)
    private let bookmark = Data([0x00, 0xff, 0x01])

    @Test(arguments: [1, 64 * 1024])
    func acceptsBothBookmarkSizeLimitsAndPreservesTheBytes(_ count: Int) throws {
        let bytes = Data(repeating: 0xa5, count: count)
        let restored = try Registration(bookmark: bytes)
        #expect(restored.bookmark == bytes)

        let probe = AccessProbe(resolved: selected, bookmark: bytes)
        let created = try Registration.register(selected, using: probe.access)
        #expect(created.bookmark == bytes)
        #expect(probe.events.contains(.resolve(bytes)))
        #expect(probe.openScopes.isEmpty)
    }

    @Test(arguments: [0, 64 * 1024 + 1])
    func rejectsEmptyAndOversizedBookmarksBeforeResolving(_ count: Int) {
        let bytes = Data(repeating: 0xa5, count: count)
        #expect(throws: Failure.invalidBookmark) { try Registration(bookmark: bytes) }

        let probe = AccessProbe(resolved: selected, bookmark: bytes)
        #expect(throws: Failure.invalidBookmark) { try Registration.register(selected, using: probe.access) }
        #expect(probe.events.contains(.make(selected, scoped: false)))
        #expect(probe.resolvedBookmarks.isEmpty)
        #expect(probe.openScopes.isEmpty)
    }

    @Test(arguments: [true, false])
    func createsBookmarkFromSelectionEvenWithoutAnInitialScope(_ selectionScopeAvailable: Bool) throws {
        let probe = AccessProbe(resolved: selected, bookmark: bookmark)
        probe.canAccessSelection = selectionScopeAvailable

        let registration = try Registration.register(selected, using: probe.access)

        #expect(registration.bookmark == bookmark)
        let creation = try #require(probe.events.firstIndex(of: .make(selected, scoped: selectionScopeAvailable)))
        let resolution = try #require(probe.events.firstIndex(of: .resolve(bookmark)))
        #expect(creation < resolution)
        let access = try #require(probe.eventsAfterResolution.firstIndex(of: .start(selected, granted: true)))
        let verification = try #require(probe.eventsAfterResolution.firstIndex(of: .verify(selected, scoped: true)))
        #expect(access < verification)
        #expect(probe.openScopes.isEmpty)
    }

    @Test func rejectsCanonicallyEquivalentPathsWithDifferentUTF8Bytes() throws {
        let selected = try #require(URL(string: "file:///synthetic/Caf%C3%A9/"))
        let resolved = try #require(URL(string: "file:///synthetic/Cafe%CC%81/"))
        let selectedPath = selected.path(percentEncoded: false)
        let resolvedPath = resolved.path(percentEncoded: false)
        try #require(selectedPath == resolvedPath, "Swift string equality treats these spellings as equivalent")
        try #require(Array(selectedPath.utf8) != Array(resolvedPath.utf8))
        let probe = AccessProbe(resolved: resolved, bookmark: bookmark)

        #expect(throws: Failure.selectionChanged) { try Registration.register(selected, using: probe.access) }
        #expect(probe.events.contains(.resolve(bookmark)))
        #expect(probe.eventsAfterResolution.isEmpty)
        #expect(probe.openScopes.isEmpty)
    }

    @Test func rejectsASubstitutedDirectoryAtTheSamePath() {
        let probe = AccessProbe(resolved: selected, bookmark: bookmark)
        probe.observedRoot = AccessProbe.version(inode: 29)

        #expect(throws: Failure.selectionChanged) { try Registration.register(selected, using: probe.access) }
        #expect(Array(probe.eventsAfterResolution) == [.start(selected, granted: true),
                                                       .verify(selected, scoped: true), .stop(selected)])
        #expect(probe.openScopes.isEmpty)
    }

    @Test func revalidationChecksTheCurrentResolvedFolderWithoutRecreatingTheBookmark() throws {
        let moved = URL(filePath: "/synthetic/moved-model", directoryHint: .isDirectory)
        let initial = AccessProbe(resolved: selected, bookmark: bookmark)
        let registration = try Registration.register(selected, using: initial.access)
        let current = AccessProbe(resolved: moved, bookmark: Data([0xee]))

        try registration.revalidate(using: current.access)

        #expect(current.events == [.resolve(bookmark), .start(moved, granted: true),
                                   .verify(moved, scoped: true), .stop(moved)])
        #expect(current.openScopes.isEmpty)
        #expect(registration.bookmark == bookmark)
    }

    enum Operation: CaseIterable, Sendable { case register, revalidate }

    @Test(arguments: Operation.allCases)
    func rejectsStaleBookmarksWithoutOpeningTheResolvedFolder(_ operation: Operation) {
        let probe = AccessProbe(resolved: selected, bookmark: bookmark)
        probe.isStale = true

        #expect(throws: Failure.staleBookmark) { try exercise(operation, using: probe) }
        #expect(probe.events.contains(.resolve(bookmark)))
        #expect(probe.eventsAfterResolution.isEmpty)
        #expect(probe.openScopes.isEmpty)
    }

    @Test(arguments: Operation.allCases)
    func deniesVerificationAndDoesNotStopAccessThatWasNeverGranted(_ operation: Operation) {
        let probe = AccessProbe(resolved: selected, bookmark: bookmark)
        probe.canAccessResolved = false

        #expect(throws: Failure.accessDenied) { try exercise(operation, using: probe) }
        #expect(Array(probe.eventsAfterResolution) == [.start(selected, granted: false)])
        #expect(probe.openScopes.isEmpty)
    }

    @Test(arguments: Operation.allCases, [false, true])
    func releasesTheScopeOnRejectedOrThrowingVerification(_ operation: Operation, verifierThrows: Bool) {
        let probe = AccessProbe(resolved: selected, bookmark: bookmark)
        probe.verification = verifierThrows ? .failure(.readFailed) : .success(false)

        if verifierThrows {
            do {
                try exercise(operation, using: probe)
                Issue.record("A throwing payload verifier must not produce a valid registration")
            } catch {
                // Scope cleanup is required regardless of how the verifier's error is surfaced.
            }
        } else {
            #expect(throws: Failure.unsupportedPayload) { try exercise(operation, using: probe) }
        }

        #expect(Array(probe.eventsAfterResolution) == [.start(selected, granted: true),
                                                       .verify(selected, scoped: true), .stop(selected)])
        #expect(probe.openScopes.isEmpty)
    }

    private func exercise(_ operation: Operation, using probe: AccessProbe) throws {
        switch operation {
        case .register:
            _ = try Registration.register(selected, using: probe.access)
        case .revalidate:
            let registration = try Registration(bookmark: bookmark)
            defer {
                #expect(registration.bookmark == bookmark)
                #expect(probe.events.first == .resolve(bookmark))
                #expect(probe.events.contains(.make(selected, scoped: false)) == false)
            }
            try registration.revalidate(using: probe.access)
        }
    }

    private final class AccessProbe {
        enum Event: Equatable {
            case make(URL, scoped: Bool)
            case resolve(Data)
            case start(URL, granted: Bool)
            case verify(URL, scoped: Bool)
            case stop(URL)
        }

        enum StubError: Error { case readFailed }

        let resolved: URL
        let bookmark: Data
        var canAccessSelection = false
        var canAccessResolved = true
        var isStale = false
        var observedRoot = AccessProbe.version(inode: 14)
        var verification: Result<Bool, StubError> = .success(true)

        static func version(inode: ino_t) -> SelectedTextFile.Version {
            var info = stat()
            info.st_ino = inode
            return SelectedTextFile.Version(info)
        }
        private(set) var events: [Event] = []
        private(set) var openScopes: [URL: Int] = [:]
        private(set) var resolvedBookmarks: [Data] = []

        init(resolved: URL, bookmark: Data) {
            self.resolved = resolved
            self.bookmark = bookmark
        }

        var eventsAfterResolution: ArraySlice<Event> {
            guard let first = resolvedBookmarks.first else { return [] }
            return events.drop(while: { $0 != .resolve(first) }).dropFirst()
        }

        var access: Registration.Access {
            .init(
                makeBookmark: { url in
                    self.events.append(.make(url, scoped: self.openScopes[url, default: 0] > 0))
                    return (self.bookmark, Self.version(inode: 14))
                },
                resolveBookmark: { bytes in
                    self.events.append(.resolve(bytes))
                    self.resolvedBookmarks.append(bytes)
                    return (url: self.resolved, isStale: self.isStale)
                },
                startAccess: { url in
                    let granted = self.resolvedBookmarks.isEmpty ? self.canAccessSelection : self.canAccessResolved
                    self.events.append(.start(url, granted: granted))
                    if granted { self.openScopes[url, default: 0] += 1 }
                    return granted
                },
                stopAccess: { url in
                    self.events.append(.stop(url))
                    switch self.openScopes[url, default: 0] {
                    case 0: Issue.record("Stopped access to a URL without acquiring its scope")
                    case 1: self.openScopes[url] = nil
                    default: self.openScopes[url, default: 0] -= 1
                    }
                },
                verifyPayload: { url, checkRoot in
                    self.events.append(.verify(url, scoped: self.openScopes[url, default: 0] > 0))
                    try checkRoot(self.observedRoot)
                    return try self.verification.get()
                }
            )
        }
    }
}
