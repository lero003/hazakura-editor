// Opt-in local App Sandbox probe. Not a product entry point or a File Provider test.
import Darwin
import Dispatch
import Foundation
import Synchronization

@main
struct SelectedFileCoordinationProbe {
    private static let bundleID = "dev.hazakura.editor.next.coordinated-read-probe.dev"
    private static let source = "# 協調読取り\r\n合成原稿だけ。\r\n"
    private static let bytes = Data(source.utf8)
    private typealias Version = SelectedTextFile.Version

    private enum Failure: String, Error {
        case arguments, container, fixture, coordination, accessorLocation, accessorIdentity
        case accessorVersion, mismatch, reader, snapshot, cleanup, timeout, unexpected
        case markerNotDenied = "marker-not-denied"
    }

    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 2 else { fail(.arguments) }
        let outsideMarker = arguments[1]
        let parts = outsideMarker.split(separator: "/", omittingEmptySubsequences: false)
        guard outsideMarker.hasPrefix("/"), parts.count > 1, !outsideMarker.utf8.contains(0),
              parts.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !outsideMarker.contains("/Library/Containers/") else { fail(.arguments) }
        let bundle = Bundle.main
        let home = NSHomeDirectory()
        guard bundle.bundleIdentifier == bundleID, bundle.bundleURL.pathExtension == "app", home.hasPrefix("/"),
              home.hasSuffix("/Library/Containers/\(bundleID)/Data") else { fail(.container) }
        let marker = bundle.bundleURL.deletingLastPathComponent().appending(path: "outside.marker")
        guard marker.path(percentEncoded: false).utf8.elementsEqual(outsideMarker.utf8) else { fail(.arguments) }

        let done = DispatchSemaphore(value: 0)
        let outcome = Mutex<Failure?>(.unexpected)
        DispatchQueue(label: "dev.hazakura.selected-file-coordination").async {
            let failure: Failure?
            do {
                try run(home: home, outsideMarker: outsideMarker)
                failure = nil
            } catch let reason as Failure {
                failure = reason
            } catch {
                failure = .unexpected
            }
            outcome.withLock { $0 = failure }
            done.signal()
        }
        // Terminate the standalone process if coordination stalls; do not race
        // a blocked accessor to clean up any synthetic files it may still use.
        guard done.wait(timeout: .now() + .seconds(10)) == .success else { fail(.timeout) }
        if let failure = outcome.withLock({ $0 }) { fail(failure) }
        print("Selected coordinated-read probe passed.")
    }

    private static func run(home: String, outsideMarker: String) throws {
        guard !Thread.isMainThread else { throw Failure.coordination }
        let folderFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        let homeFD = Darwin.open(home, folderFlags)
        guard homeFD >= 0 else { throw Failure.container }
        defer { _ = Darwin.close(homeFD) }
        var homeInfo = stat()
        var volume = statfs()
        guard fstat(homeFD, &homeInfo) == 0, homeInfo.st_uid == geteuid(),
              homeInfo.st_mode & 0o022 == 0, fstatfs(homeFD, &volume) == 0,
              volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw Failure.container }

        // The harness supplies an existing, host-readable synthetic marker.
        // This single open is a deny control, not a path used for reading or coordination.
        let outside = Darwin.open(outsideMarker, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        let outsideError = errno
        if outside >= 0 { _ = Darwin.close(outside) }
        guard outside < 0, outsideError == EPERM || outsideError == EACCES else { throw Failure.markerNotDenied }

        let directory = "coordinated-read-fixture.\(UUID().uuidString)"
        guard mkdirat(homeFD, directory, 0o700) == 0 else { throw Failure.fixture }
        let fixtureFD = openat(homeFD, directory, folderFlags)
        guard fixtureFD >= 0 else { throw Failure.fixture }
        defer { _ = Darwin.close(fixtureFD) }
        var directoryInfo = stat()
        guard fstat(fixtureFD, &directoryInfo) == 0, directoryInfo.st_uid == geteuid(),
              directoryInfo.st_mode & 0o777 == 0o700, directoryInfo.st_dev == homeInfo.st_dev
        else { throw Failure.fixture }
        let directoryVersion = Version(directoryInfo)
        let parentPath = "\(home)/\(directory)"
        let leaf = "selected.md"
        let control = "different-identity.md"
        let expected = try writeFixture(leaf, in: fixtureFD)
        // Same bytes but a different live inode, never coordinated or read.
        let other = try writeFixture(control, in: fixtureFD)
        guard !expected.identifiesSameObject(as: other),
              namedVersion(parentPath, at: AT_FDCWD, type: S_IFDIR)?.identifiesSameObject(as: directoryVersion) == true,
              namedVersion(leaf, at: fixtureFD, type: S_IFREG) == expected else { throw Failure.fixture }
        let selected = URL(filePath: "\(parentPath)/\(leaf)", directoryHint: .notDirectory)

        func checkedRead(_ url: URL, expecting version: Version) throws -> SelectedTextFile {
            func checkLocation() throws {
                guard SelectedFileURL.isLocalAbsolute(url), !url.hasDirectoryPath,
                      sameFileSystemPath(url, selected),
                      namedVersion(parentPath, at: AT_FDCWD, type: S_IFDIR)?
                        .identifiesSameObject(as: directoryVersion) == true else { throw Failure.accessorLocation }
            }
            try checkLocation()
            guard let observed = namedVersion(leaf, at: fixtureFD, type: S_IFREG),
                  observed.identifiesSameObject(as: version) else { throw Failure.accessorIdentity }
            guard observed == version else { throw Failure.accessorVersion }
            var revalidated = false
            let snapshot = try SelectedTextFile.read(from: url, beforePathRevalidation: {
                try checkLocation()
                revalidated = true
            })
            guard revalidated, snapshot.version == version else { throw Failure.snapshot }
            return snapshot
        }

        var error: NSError?
        var outcome: Result<Void, any Error>?
        var calls = 0
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: selected, options: .withoutChanges,
                                                            error: &error) { coordinated in
            calls += 1
            outcome = Result {
                guard !Thread.isMainThread else { throw Failure.coordination }
                do {
                    _ = try checkedRead(coordinated, expecting: other)
                    throw Failure.mismatch
                } catch Failure.accessorIdentity {
                    // This specific rejection is issued before submitting the URL to the FD reader.
                }
                let snapshot: SelectedTextFile
                do {
                    snapshot = try checkedRead(coordinated, expecting: expected)
                } catch let failure as Failure {
                    throw failure
                } catch {
                    throw Failure.reader
                }
                guard snapshot.name.utf8.elementsEqual(leaf.utf8), snapshot.source.utf8.elementsEqual(source.utf8),
                      snapshot.originalBytes == bytes, snapshot.format.encoding == .utf8,
                      snapshot.format.lineEndings == .crlf else { throw Failure.snapshot }
            }
        }
        guard error == nil, calls == 1, let outcome else { throw Failure.coordination }
        try outcome.get()

        // On failure leave synthetic artifacts only. No recursive cleanup or enumeration.
        guard namedVersion(directory, at: homeFD, type: S_IFDIR)?.identifiesSameObject(as: directoryVersion) == true,
              namedVersion(leaf, at: fixtureFD, type: S_IFREG) == expected,
              namedVersion(control, at: fixtureFD, type: S_IFREG) == other,
              unlinkat(fixtureFD, leaf, 0) == 0, unlinkat(fixtureFD, control, 0) == 0,
              unlinkat(homeFD, directory, AT_REMOVEDIR) == 0 else { throw Failure.cleanup }
    }

    private static func sameFileSystemPath(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.withUnsafeFileSystemRepresentation { left in
            rhs.withUnsafeFileSystemRepresentation { right in
                guard let left, let right else { return false }
                return strcmp(left, right) == 0
            }
        }
    }

    private static func namedVersion(_ name: String, at fd: Int32, type: mode_t) -> Version? {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              info.st_mode & S_IFMT == type, info.st_uid == geteuid() else { return nil }
        return Version(info)
    }

    private static func writeFixture(_ leaf: String, in directory: Int32) throws -> Version {
        let fd = openat(directory, leaf, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.fixture }
        defer { _ = Darwin.close(fd) }
        let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        var info = stat()
        guard written == bytes.count, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o777 == 0o600, info.st_uid == geteuid(), info.st_size == bytes.count
        else { throw Failure.fixture }
        return Version(info)
    }

    private static func fail(_ failure: Failure) -> Never {
        FileHandle.standardError.write(Data("Selected coordinated-read probe failed: \(failure.rawValue).\n".utf8))
        exit(1)
    }
}
