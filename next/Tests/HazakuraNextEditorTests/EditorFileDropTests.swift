import AppKit
import Testing
@testable import HazakuraNextEditor

@MainActor
struct EditorFileDropTests {
    @Test
    func acceptsOneNativeURLWithoutChangingItsRepresentation() throws {
        let expected = URL(fileURLWithPath: "/synthetic/原稿 #%.txt")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try #require(pasteboard.writeObjects([expected as NSURL]))

        #expect(EditorFileDrop.classify(pasteboard) == .candidate)
        let actual = try #require(EditorFileDrop.readURL(from: pasteboard))
        #expect(actual.absoluteString == expected.absoluteString)
    }

    @Test
    func distinguishesAlternateTextRepresentationFromSeparateDraggedItem() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        try #require(item.setString("file:///synthetic/draft.txt", forType: .fileURL))
        try #require(item.setString("draft.txt", forType: .string))
        try #require(pasteboard.writeObjects([item]))
        #expect(EditorFileDrop.classify(pasteboard) == .candidate)

        let file = URL(fileURLWithPath: "/synthetic/draft.txt") as NSURL
        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([file, "second item" as NSString]))
        #expect(EditorFileDrop.classify(pasteboard) == .reject)
        pasteboard.clearContents()
        try #require(pasteboard.writeObjects([file, URL(fileURLWithPath: "/synthetic/second.txt") as NSURL]))
        #expect(EditorFileDrop.classify(pasteboard) == .reject)
    }

    @Test
    func textAndURLAliasesAloneRemainOrdinaryDrags() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        try #require(item.setString("file:///synthetic/literal.txt", forType: .string))
        try #require(pasteboard.writeObjects([item]))
        #expect(EditorFileDrop.classify(pasteboard) == .unrelated)

        pasteboard.clearContents()
        let link = NSPasteboardItem()
        try #require(link.setString("https://example.invalid/", forType: .URL))
        try #require(pasteboard.writeObjects([link]))
        #expect(EditorFileDrop.classify(pasteboard) == .unrelated)
    }

    @Test
    func rejectsLegacyFilenamesEvenWhenAppKitSynthesizesFileURLs() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let legacy = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        pasteboard.declareTypes([legacy], owner: nil)
        try #require(pasteboard.setPropertyList(["/synthetic/draft.txt"], forType: legacy))

        #expect(EditorFileDrop.classify(pasteboard) == .reject)
        #expect(EditorFileDrop.readURL(from: pasteboard) == nil)
    }

    @Test(arguments: ["com.apple.NSFilePromiseItemMetaData", "com.apple.pasteboard.promised-file-content-type",
                      "com.apple.pasteboard.promised-file-url"])
    func rejectsPromiseCombinedWithAnExplicitFileURL(_ promiseType: String) throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        try #require(item.setString("file:///synthetic/draft.txt", forType: .fileURL))
        try #require(item.setString("public.plain-text", forType: NSPasteboard.PasteboardType(promiseType)))
        try #require(pasteboard.writeObjects([item]))

        #expect(EditorFileDrop.classify(pasteboard) == .reject)
        #expect(EditorFileDrop.readURL(from: pasteboard) == nil)
    }

    @Test(arguments: ["https://example.invalid/", "file://example.invalid/synthetic/draft.txt", "not a URL"])
    func rejectsNonlocalOrMalformedFileURLWithoutFallingBackToURLOrText(_ invalid: String) throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        try #require(item.setString(invalid, forType: .fileURL))
        try #require(item.setString("file:///synthetic/draft.txt", forType: .URL))
        try #require(item.setString("draft.txt", forType: .string))
        try #require(pasteboard.writeObjects([item]))

        #expect(EditorFileDrop.readURL(from: pasteboard) == nil)
    }

    @Test
    func performsOnlyWhileEligibleAndCopyIsAllowed() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let expected = URL(fileURLWithPath: "/synthetic/draft.txt")
        try #require(pasteboard.writeObjects([expected as NSURL]))
        var eligible = true
        var targetIsLive = true
        var accepted: [URL] = []
        let drop = EditorFileDrop.Handler(canAccept: { eligible }, receive: { accepted.append($0); return true })
        let noHandler = EditorFileDrop.Handler(canAccept: { true }, receive: nil)

        #expect(noHandler.perform(pasteboard, sourceMask: .copy, targetIsLive: { true }) == false)
        #expect(drop.perform(pasteboard, sourceMask: [.move, .link], targetIsLive: { targetIsLive }) == false)
        targetIsLive = false
        #expect(drop.perform(pasteboard, sourceMask: .copy, targetIsLive: { targetIsLive }) == false)
        targetIsLive = true
        eligible = false
        #expect(drop.perform(pasteboard, sourceMask: .copy, targetIsLive: { targetIsLive }) == false)
        #expect(accepted.isEmpty)
        eligible = true
        #expect(drop.perform(pasteboard, sourceMask: [.copy, .move], targetIsLive: { targetIsLive }))
        #expect(accepted == [expected])
    }

    @Test
    func addsFileTypesWithoutReplacingAnExistingRegistration() throws {
        let view = NSView()
        view.registerForDraggedTypes([.string, .rtf])
        EditorFileDrop.registerTypes(in: view)
        #expect(Set(view.registeredDraggedTypes).isSuperset(of: [.string, .rtf, .fileURL]))

        let editor = TextKitEditor.makeScrollView(initialText: "synthetic", coordinator: nil)
        let textView = try #require(editor.documentView as? NSTextView)
        #expect(textView.registeredDraggedTypes.contains(.fileURL))
        TextKitEditor.setActive(true, in: editor, readOnly: true)
        #expect(textView.registeredDraggedTypes.contains(.fileURL))
        TextKitEditor.setActive(false, in: editor)
        #expect(textView.registeredDraggedTypes.contains(.fileURL))
    }
}
