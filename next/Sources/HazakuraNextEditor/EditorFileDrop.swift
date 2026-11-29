import AppKit
import HazakuraNextCore
import SwiftUI
import UniformTypeIdentifiers

/// Native pasteboard validation and synchronous handoff shared by the editor and its empty state.
@MainActor
enum EditorFileDrop {
    enum Payload {
        case unrelated, reject, candidate
    }

    private static let legacyFilenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    // AppKit promotes legacy filename lists to file URLs. `pasteboard.types` also advertises
    // the legacy type for native file URLs, but only legacy input has this flavor on its item.
    private static let legacyFilenameItem = UTType(tag: legacyFilenames.rawValue,
                                                   tagClass: UTTagClass(rawValue: "com.apple.nspboard-type"),
                                                   conformingTo: .data)
        .map { NSPasteboard.PasteboardType($0.identifier) }
    private static let promiseTypes: Set<NSPasteboard.PasteboardType> = Set(
        NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) } + [
            NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
            NSPasteboard.PasteboardType("NSFilesPromisePboardType"),
        ]
    )
    private static let recognizedTypes: Set<NSPasteboard.PasteboardType> =
        promiseTypes.union([.fileURL, legacyFilenames] + [legacyFilenameItem].compactMap { $0 })

    static func registerTypes(in view: NSView) {
        let existing = view.registeredDraggedTypes
        let missing = recognizedTypes.subtracting(existing)
        if !missing.isEmpty { view.registerForDraggedTypes(existing + missing.sorted { $0.rawValue < $1.rawValue }) }
    }

    /// Inspect declared types, not data. In particular, never ask a promise provider for its data.
    static func classify(_ pasteboard: NSPasteboard) -> Payload {
        let types = pasteboard.types ?? []
        let items = pasteboard.pasteboardItems ?? []
        guard !recognizedTypes.isDisjoint(with: types)
                || items.contains(where: { !recognizedTypes.isDisjoint(with: $0.types) }) else { return .unrelated }
        guard promiseTypes.isDisjoint(with: types), items.count == 1,
              let item = items.first, promiseTypes.isDisjoint(with: item.types),
              !item.types.contains(legacyFilenames),
              legacyFilenameItem.map({ !item.types.contains($0) }) == true,
              item.types.contains(.fileURL) else { return .reject }
        // Multiple flavors of one file (e.g. its display name) aren't separate dragged items.
        return .candidate
    }

    static func readURL(from pasteboard: NSPasteboard) -> URL? {
        guard classify(pasteboard) == .candidate,
              let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]),
              objects.count == 1, let nativeURL = objects.first as? NSURL else { return nil }
        // Keep the URL returned by AppKit, including the handed-off access it may carry.
        // Never reconstruct it from a string, a path, or a legacy pasteboard representation.
        let url = nativeURL as URL
        return SelectedFileURL.isLocalAbsolute(url) ? url : nil
    }

    @MainActor
    struct Handler {
        let canAccept: @MainActor () -> Bool
        let receive: (@MainActor (URL) -> Bool)?

        func accepts(_ payload: Payload, sourceMask: NSDragOperation, targetIsLive: Bool) -> Bool {
            payload == .candidate && sourceMask.contains(.copy) && targetIsLive && receive != nil && canAccept()
        }

        func perform(_ pasteboard: NSPasteboard, sourceMask: NSDragOperation, targetIsLive: () -> Bool) -> Bool {
            guard let receive, accepts(EditorFileDrop.classify(pasteboard), sourceMask: sourceMask,
                                       targetIsLive: targetIsLive()),
                  let url = EditorFileDrop.readURL(from: pasteboard), targetIsLive(), canAccept() else { return false }
            return receive(url)
        }
    }
}

/// A native file-drop receiver for use behind an empty state. It doesn't handle text drags.
@MainActor
public struct EditorFileDropTarget: NSViewRepresentable {
    private let handler: EditorFileDrop.Handler

    public init(
        canAcceptFileDrop: @escaping @MainActor () -> Bool = { true },
        onFileDrop: (@MainActor (URL) -> Bool)? = nil
    ) {
        handler = .init(canAccept: canAcceptFileDrop, receive: onFileDrop)
    }

    public func makeNSView(context: Context) -> NSView {
        let view = DropView()
        view.handler = handler
        EditorFileDrop.registerTypes(in: view)
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? DropView)?.handler = handler
    }

    public static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? DropView)?.handler = nil
    }

    private final class DropView: NSView {
        var handler: EditorFileDrop.Handler?

        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            prepareForDragOperation(sender) ? .copy : []
        }

        override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
            prepareForDragOperation(sender) ? .copy : []
        }

        override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            guard sender.draggingSource == nil else { return false }
            return handler?.accepts(EditorFileDrop.classify(sender.draggingPasteboard),
                                    sourceMask: sender.draggingSourceOperationMask,
                                    targetIsLive: window != nil && window?.attachedSheet == nil) == true
        }

        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            guard sender.draggingSource == nil, let window else { return false }
            return handler?.perform(sender.draggingPasteboard, sourceMask: sender.draggingSourceOperationMask) {
                self.window === window && window.attachedSheet == nil && self.handler != nil
            } == true
        }
    }
}
