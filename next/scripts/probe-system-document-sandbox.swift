import AppKit
import Darwin
import Dispatch
import Foundation

// Standalone acceptance helper; the runner owns fixture creation, signature checks and disk checks.
@main @MainActor private struct SystemDocumentSandboxProbe {
    static func main() {
        // This deadline is independent of the AppKit run loop and coordinated I/O.
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(12)) { fail(.timedOut) }
        let fixtures = Fixtures()
        if CommandLine.arguments.dropFirst().elementsEqual(["--deny-control"]) {
            // The runner invokes this without LaunchServices or an inherited selection grant.
            requireDeniedOpen(fixtures.selectedPath, flags: O_RDONLY | O_NONBLOCK | O_NOCTTY,
                              opened: .controlOpened, inconclusive: .controlInconclusive)
            succeed("Unselected document sandbox control passed.\n")
        }

        let application = NSApplication.shared
        let delegate = DocumentProbeDelegate(fixtures: fixtures)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        fail(.applicationStopped)
    }
}

private struct Fixtures {
    let parentPath: String
    let selectedPath: String
    let unselectedPath: String

    init() {
        let bundle = Bundle.main
        let id = "dev.hazakura.editor.next.os-document-probe.dev"
        guard bundle.bundleIdentifier == id,
              bundle.bundleURL.lastPathComponent == "DocumentProbe.app",
              bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool == true,
              NSHomeDirectory().hasSuffix("/Library/Containers/\(id)/Data") else { fail(.identityMismatch) }

        let root = bundle.bundleURL.deletingLastPathComponent()
        let build = root.deletingLastPathComponent()
        let prefix = "system-document-sandbox.".utf8
        let rootName = root.lastPathComponent.utf8
        let suffix = rootName.dropFirst(prefix.count)
        guard build.lastPathComponent == ".build", build.deletingLastPathComponent().lastPathComponent == "next",
              rootName.starts(with: prefix), suffix.count == 6, suffix.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
              }) else { fail(.layoutMismatch) }

        let parent = root.appending(path: "files", directoryHint: .isDirectory)
        parentPath = parent.path(percentEncoded: false)
        selectedPath = parent.appending(path: "selected.md", directoryHint: .notDirectory).path(percentEncoded: false)
        unselectedPath = parent.appending(path: "unselected.md", directoryHint: .notDirectory).path(percentEncoded: false)
    }
}

@MainActor private final class DocumentProbeDelegate: NSObject, NSApplicationDelegate {
    private let fixtures: Fixtures
    private var receivedDocument = false

    init(fixtures: Fixtures) { self.fixtures = fixtures }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !receivedDocument, urls.count == 1, let url = urls.first else { fail(.unexpectedDocumentCount) }
        let path = url.path(percentEncoded: false).utf8
        guard SelectedFileURL.isLocalAbsolute(url), path.elementsEqual(fixtures.selectedPath.utf8),
              !path.elementsEqual(fixtures.unselectedPath.utf8) else { fail(.unexpectedDocumentURL) }
        receivedDocument = true
        Task { await probe(url) }
    }

    private func probe(_ url: URL) async -> Never {
        requireDeniedOpen(fixtures.unselectedPath, flags: O_RDONLY | O_NONBLOCK | O_NOCTTY,
                          opened: .unselectedOpened, inconclusive: .unselectedInconclusive)

        let baseline: SelectedTextFile
        do {
            baseline = try await SelectedTextFile.readForEditing(from: url)
        } catch {
            fail(.selectedReadFailed)
        }
        guard baseline.originalBytes == Data("# Synthetic\n".utf8), baseline.format.encoding == .utf8 else {
            fail(.unexpectedSelectedBytes)
        }
        guard baseline.hasObservedParent else { fail(.parentNotObserved) }

        // An existing file's read/write descriptor does not authorize a parent descriptor.
        // Opening the file uses neither truncation nor a write.
        let file = Darwin.open(fixtures.selectedPath, O_RDWR | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard file >= 0 else { fail(.selectedReadWriteOpenFailed) }
        _ = Darwin.close(file)
        requireDeniedOpen(fixtures.parentPath, flags: O_RDONLY | O_DIRECTORY,
                          opened: .parentOpened, inconclusive: .parentInconclusive)

        let edited = "# Synthetic edited\n"
        var tabs = ScratchTabs(source: "")
        guard let documentID = tabs.openEditable(baseline),
              let draft = tabs.applyCommittedSource(edited, to: documentID), draft.source.utf8.elementsEqual(edited.utf8),
              let attempt = tabs.prepareOriginalSave(for: documentID), attempt.draft == draft else { fail(.editFailed) }
        do {
            let receipt = try await OriginalFileWriter.save(attempt, at: url)
            switch receipt.outcome {
            case .saved: fail(.writerSaved)
            case .unchanged: fail(.writerUnchanged)
            case .conflict: fail(.writerConflict)
            case .unverifiedAfterReplacement: fail(.writerUnverified)
            }
        } catch let error as OriginalFileWriter.SaveError {
            switch error {
            case .parentAccessDenied: break // Required: initial parent open was denied.
            case .selectionAccessDenied: fail(.writerSelectedFileDenied)
            case .accessDenied: fail(.writerOtherAccessDenied)
            case .coordinationFailed: fail(.writerCoordinationFailed)
            case .unsupportedMetadata: fail(.writerUnsupportedMetadata)
            case .replacementFailed: fail(.writerReplacementFailed)
            }
        } catch {
            fail(.writerUnexpectedError)
        }

        guard tabs.selectedTab?.id == documentID, tabs.selectedTabIsDirty,
              tabs.recoveryDraft(for: documentID) == draft else { fail(.draftChanged) }
        // Compare the object and bytes, not ctime: OS event delivery can touch metadata
        // even while this callback is running. The production version gate is unchanged.
        guard let afterRefusal = try? await SelectedTextFile.readForEditing(from: url),
              afterRefusal.version.identifiesSameObject(as: baseline.version),
              afterRefusal.originalBytes == baseline.originalBytes else {
            fail(.selectedChangedAfterRefusal)
        }
        succeed("System document sandbox probe passed.\n")
    }
}

private func requireDeniedOpen(_ path: String, flags: Int32, opened: ProbeFailure, inconclusive: ProbeFailure) {
    let descriptor = Darwin.open(path, flags | O_NOFOLLOW_ANY | O_CLOEXEC)
    if descriptor >= 0 {
        _ = Darwin.close(descriptor)
        fail(opened)
    }
    let code = errno
    guard code == EPERM || code == EACCES else { fail(inconclusive) }
}

private enum ProbeFailure: String, Sendable {
    case identityMismatch, layoutMismatch, unexpectedDocumentCount, unexpectedDocumentURL
    case controlOpened, controlInconclusive, unselectedOpened, unselectedInconclusive
    case selectedReadFailed, unexpectedSelectedBytes, selectedReadWriteOpenFailed
    case parentNotObserved, parentOpened, parentInconclusive, editFailed, draftChanged, selectedChangedAfterRefusal
    case writerSaved, writerUnchanged, writerConflict, writerUnverified
    case writerSelectedFileDenied, writerOtherAccessDenied, writerCoordinationFailed, writerUnsupportedMetadata, writerReplacementFailed
    case writerUnexpectedError, timedOut, applicationStopped
}

private func fail(_ failure: ProbeFailure) -> Never {
    FileHandle.standardError.write(Data("System document sandbox probe failed: \(failure.rawValue).\n".utf8))
    Darwin._exit(1)
}

private func succeed(_ line: String) -> Never {
    FileHandle.standardOutput.write(Data(line.utf8))
    Darwin._exit(0)
}
