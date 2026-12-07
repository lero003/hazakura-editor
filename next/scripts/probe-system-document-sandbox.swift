import AppKit
import Darwin
import Dispatch
import Foundation

// Standalone acceptance helper; the runner owns fixture creation, signature checks and disk checks.
@main @MainActor private struct SystemDocumentSandboxProbe {
    static func main() {
        // This deadline is independent of the AppKit run loop and coordinated I/O.
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(12)) { fail(.timedOut) }
        let arguments = CommandLine.arguments.dropFirst()
        let folderControl = arguments.elementsEqual(["--folder-control"])
        let denyFolder = arguments.elementsEqual(["--deny-parent-control"])
        let fixtures = Fixtures(folderFixtures: folderControl || denyFolder)
        if denyFolder || arguments.elementsEqual(["--deny-control"]) {
            // The runner invokes this without LaunchServices or an inherited selection grant.
            requireDeniedOpen(fixtures.selectedPath, flags: O_RDONLY | O_NONBLOCK | O_NOCTTY,
                              opened: .controlOpened, inconclusive: .controlInconclusive)
            succeed("Unselected document sandbox control passed.\n")
        }

        let application = NSApplication.shared
        let delegate = DocumentProbeDelegate(fixtures: fixtures, folderControl: folderControl)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
        fail(.applicationStopped)
    }
}

private struct Fixtures {
    static let selectedName = "原稿 # 50% %2F.md"
    static let source = "# 保存検証\r\nCafe\u{0301} と原稿 🌸\r\n"

    static func bytes(for source: String) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(source.utf8)
    }

    let parentPath: String
    let selectedPath: String
    let unselectedPath: String
    let sameNamePath: String
    let outsidePath: String

    init(folderFixtures: Bool) {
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

        let parent = root.appending(path: folderFixtures ? "folder-files" : "files", directoryHint: .isDirectory)
        let path = parent.path(percentEncoded: false)
        parentPath = path
        // Use literal filesystem names for the expected path; %2F is not a separator.
        let childPrefix = path.hasSuffix("/") ? path : path + "/"
        selectedPath = childPrefix + Self.selectedName
        unselectedPath = childPrefix + "unselected.md"
        sameNamePath = childPrefix + "章 # 50%/" + Self.selectedName
        outsidePath = root.appending(path: "outside.md", directoryHint: .notDirectory).path(percentEncoded: false)
    }
}

@MainActor private final class DocumentProbeDelegate: NSObject, NSApplicationDelegate {
    private let fixtures: Fixtures
    private let folderControl: Bool
    private var receivedDocument = false

    init(fixtures: Fixtures, folderControl: Bool) {
        self.fixtures = fixtures
        self.folderControl = folderControl
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !receivedDocument, urls.count == 1, let url = urls.first else { fail(.unexpectedDocumentCount) }
        let expectedPath = folderControl ? fixtures.parentPath : fixtures.selectedPath
        guard SelectedFileURL.isLocalAbsolute(url),
              url.path(percentEncoded: false).utf8.elementsEqual(expectedPath.utf8) else { fail(.unexpectedDocumentURL) }
        receivedDocument = true
        // A folder event admits only this fixed synthetic child; never enumerate the folder.
        let selected = folderControl ? URL(filePath: fixtures.selectedPath, directoryHint: .notDirectory) : url
        Task { await probe(selected) }
    }

    private func probe(_ url: URL) async -> Never {
        if folderControl {
            requireDeniedOpen(fixtures.outsidePath, flags: O_RDONLY | O_NONBLOCK | O_NOCTTY,
                              opened: .outsideOpened, inconclusive: .outsideInconclusive)
            let parent = Darwin.open(fixtures.parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard parent >= 0 else { fail(.parentControlOpenFailed) }
            _ = Darwin.close(parent)
        } else {
            requireDeniedOpen(fixtures.unselectedPath, flags: O_RDONLY | O_NONBLOCK | O_NOCTTY,
                              opened: .unselectedOpened, inconclusive: .unselectedInconclusive)
            requireDeniedOpen(fixtures.sameNamePath, flags: O_RDONLY | O_NONBLOCK | O_NOCTTY,
                              opened: .sameNameOpened, inconclusive: .sameNameInconclusive)
        }

        // No truncation or write. Even this control open can change ctime, so take the baseline afterward.
        let file = Darwin.open(fixtures.selectedPath, O_RDWR | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard file >= 0 else { fail(.selectedReadWriteOpenFailed) }
        _ = Darwin.close(file)

        let baseline: SelectedTextFile
        do {
            baseline = try await SelectedTextFile.readForEditing(from: url)
        } catch {
            fail(.selectedReadFailed)
        }
        guard baseline.name.utf8.elementsEqual(Fixtures.selectedName.utf8) else { fail(.unexpectedSelectedName) }
        guard baseline.originalBytes == Fixtures.bytes(for: Fixtures.source),
              baseline.source.utf8.elementsEqual(Fixtures.source.utf8),
              baseline.format.encoding == .utf8BOM, baseline.format.lineEndings == .crlf else {
            fail(.unexpectedSelectedBytes)
        }
        guard baseline.hasObservedParent else { fail(.parentNotObserved) }

        if !folderControl {
            // An existing file's read/write descriptor does not authorize a parent descriptor.
            requireDeniedOpen(fixtures.parentPath, flags: O_RDONLY | O_DIRECTORY,
                              opened: .parentOpened, inconclusive: .parentInconclusive)
        }

        let edited = Fixtures.source + "追記\r\n"
        var tabs = ScratchTabs(source: "")
        guard let documentID = tabs.openEditable(baseline),
              let draft = tabs.applyCommittedSource(edited, to: documentID), draft.source.utf8.elementsEqual(edited.utf8),
              let attempt = tabs.prepareOriginalSave(for: documentID), attempt.draft == draft else { fail(.editFailed) }
        do {
            let receipt = try await OriginalFileWriter.save(attempt, at: url)
            switch receipt.outcome {
            case let .saved(saved):
                guard folderControl else { fail(.writerSaved) }
                guard tabs.recordOriginalSave(attempt, receipt: receipt), tabs.selectedTab?.id == documentID,
                      !tabs.selectedTabIsDirty, tabs.selectedTab?.originalSaveBaseline?.version == saved.version else {
                    fail(.saveReceiptNotApplied)
                }
                let editedBytes = Fixtures.bytes(for: edited)
                guard saved.originalBytes == editedBytes, !saved.version.identifiesSameObject(as: baseline.version),
                      let afterSave = try? await SelectedTextFile.readForEditing(from: url),
                      afterSave.version.identifiesSameObject(as: saved.version), afterSave.originalBytes == editedBytes,
                      afterSave.name.utf8.elementsEqual(Fixtures.selectedName.utf8),
                      afterSave.format.encoding == .utf8BOM, afterSave.format.lineEndings == .crlf else {
                    fail(.savedBytesNotVerified)
                }
                succeed("System parent folder sandbox probe passed.\n")
            case .unchanged: fail(.writerUnchanged)
            case .conflict: fail(.writerConflict)
            case .unverifiedAfterReplacement: fail(.writerUnverified)
            }
        } catch let error as OriginalFileWriter.SaveError {
            switch error {
            case .parentAccessDenied:
                if folderControl { fail(.writerParentDenied) }
                // Required in the default mode: initial parent open was denied.
            case .selectionAccessDenied: fail(.writerSelectedFileDenied)
            case .accessDenied, .materializationUnavailable: fail(.writerOtherAccessDenied)
            case .coordinationFailed: fail(.writerCoordinationFailed)
            case .unsupportedMetadata, .multipleNames: fail(.writerUnsupportedMetadata)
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
    case controlOpened, controlInconclusive, unselectedOpened, unselectedInconclusive, outsideOpened, outsideInconclusive
    case sameNameOpened, sameNameInconclusive
    case selectedReadFailed, unexpectedSelectedName, unexpectedSelectedBytes, selectedReadWriteOpenFailed
    case parentNotObserved, parentOpened, parentInconclusive, parentControlOpenFailed
    case editFailed, draftChanged, selectedChangedAfterRefusal, saveReceiptNotApplied, savedBytesNotVerified
    case writerSaved, writerUnchanged, writerConflict, writerUnverified, writerParentDenied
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
