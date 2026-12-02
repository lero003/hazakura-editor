import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct EPUBMetadataSheet: View {
    private typealias Metadata = MarkdownEPUBExport.Metadata

    private struct Draft: Equatable {
        var title = Metadata.standard.title
        var author = Metadata.standard.author ?? ""
        var language = Metadata.standard.language
    }

    private enum Field: Hashable { case title, author }

    private let language: WorkspaceMenuLanguage
    private let accept: @MainActor (Metadata, EPUBCover?) -> Bool
    private let cancel: @MainActor () -> Void
    private let isCurrent: @MainActor () -> Bool
    @State private var draft = Draft()
    @State private var accepted = false
    @State private var rejected = false
    @State private var cover: EPUBCover?
    @State private var coverPick: CoverPick?
    @State private var coverFailed = false
    @State private var windowReference = WindowReference()
    @FocusState private var focusedField: Field?

    init(
        language: WorkspaceMenuLanguage,
        accept: @escaping @MainActor (MarkdownEPUBExport.Metadata, EPUBCover?) -> Bool,
        cancel: @escaping @MainActor () -> Void,
        isCurrent: @escaping @MainActor () -> Bool
    ) {
        self.language = language
        self.accept = accept
        self.cancel = cancel
        self.isCurrent = isCurrent
    }

    var body: some View {
        let validation = self.validation
        let current = isCurrent()
        let pick = current ? coverPick : nil
        VStack(alignment: .leading, spacing: 12) {
            Text(language.title("EPUB書き出し", "Export EPUB", "EPUB のかきだし"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(language.title(
                "入力した書誌情報は今回の書き出しにだけ使います。",
                "The book details you enter are used only for this export.",
                "ここでいれたほんのじょうほうは、こんかいのかきだしにだけつかいます。"
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            Form {
                TextField(language.title("書名", "Book Title", "ほんのなまえ"), text: $draft.title)
                    .focused($focusedField, equals: .title)
                TextField(language.title("著者（任意）", "Author (Optional)", "ちょしゃ（いれなくてもよい）"), text: $draft.author)
                    .focused($focusedField, equals: .author)
                Picker(language.title("言語", "Language", "ことば"), selection: $draft.language) {
                    Text(language.title("未指定", "Not Specified", "していしない")).tag(Metadata.Language.unspecified)
                    Text(language.title("日本語", "Japanese", "にほんご")).tag(Metadata.Language.japanese)
                    Text(language.title("英語", "English", "えいご")).tag(Metadata.Language.english)
                }
            }
            .formStyle(.columns)
            coverControls(current: current)
            if case let .failure(error) = validation {
                Text(validationMessage(for: error))
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if rejected {
                Text(language.title(
                    "続行できませんでした。キャンセルして、書き出しをやり直してください。",
                    "Couldn’t continue. Cancel and start the export again.",
                    "つづけられませんでした。とりけして、かきだしをやりなおしてください。"
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(language.title("キャンセル", "Cancel", "とりけす"), action: cancelSheet)
                Button(language.title("続ける", "Continue", "つづける"), action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!current || accepted || coverPick != nil || (try? validation.get()) == nil)
            }
        }
        .defaultFocus($focusedField, .title)
        .onExitCommand(perform: cancelSheet)
        .onChange(of: draft) { rejected = false }
        .task(id: pick?.id) {
            if let pick { await pickCover(pick) }
        }
        .onDisappear(perform: cancelCoverPick)
        .padding(20)
        .frame(width: 440)
        .background {
            WindowReader(reference: windowReference)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func coverControls(current: Bool) -> some View {
        let coverStatus = cover == nil
            ? language.title("表紙なし", "No cover", "ひょうしなし")
            : language.title("表紙を設定済み", "Cover added", "ひょうしあり")
        let chooseCoverTitle = cover == nil
            ? language.title("表紙を選ぶ…", "Choose Cover…", "ひょうしをえらぶ…")
            : language.title("表紙を選び直す…", "Change Cover…", "ひょうしをえらびなおす…")
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(coverStatus)
                Spacer()
                Button(chooseCoverTitle, action: requestCover)
                if cover != nil {
                    Button(language.title("表紙を外す", "Remove Cover", "ひょうしをはずす"), action: removeCover)
                }
            }
            .disabled(!current || accepted || coverPick != nil)
            Text(language.title(
                "表紙は任意です。PNGまたはJPEG（4 MiB以下）を選べます。",
                "The cover is optional. Choose a PNG or JPEG up to 4 MiB.",
                "ひょうしはつけなくてもかまいません。4 MiB までの PNG か JPEG をえらべます。"
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            if coverPick != nil {
                ProgressView {
                    Text(language.title("表紙の選択・読み込み中…", "Selecting or loading a cover…",
                                        "ひょうしをえらんでよみこんでいます…"))
                }
                .controlSize(.small)
            } else if coverFailed {
                Text(language.title(
                    "表紙を読み込めませんでした。ローカルにある別のPNGまたはJPEGを選んでください。",
                    "Couldn’t load the cover. Choose a different PNG or JPEG on this Mac.",
                    "ひょうしをよみこめませんでした。この Mac にある、べつの PNG か JPEG をえらんでください。"
                ))
                .font(.callout)
                .foregroundStyle(.red)
            }
        }
    }

    private var validation: Result<Metadata, any Error> {
        Result { try Metadata(title: draft.title, author: draft.author, language: draft.language) }
    }

    private var sheetWindow: NSWindow? {
        guard let window = windowReference.view?.window,
              window.sheetParent != nil, window.isVisible else { return nil }
        return window
    }

    private var inputWindow: NSWindow? {
        // Use this sheet's live field editor, not a cached focus state or another window.
        guard let window = sheetWindow, window.isKeyWindow, window.attachedSheet == nil,
              (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true else { return nil }
        return window
    }

    private var canActOnInput: Bool {
        !accepted && coverPick == nil && isCurrent() && inputWindow != nil
    }

    private func requestCover() {
        guard canActOnInput else { return }
        coverFailed = false
        coverPick = CoverPick()
    }

    private func removeCover() {
        guard canActOnInput else { return }
        cover = nil
        coverFailed = false
        rejected = false
    }

    private func cancelSheet() {
        // Let the field editor handle Escape during composition; a dismissed sheet
        // still invalidates its cover picker via onDisappear.
        guard !accepted, isCurrent(), inputWindow != nil else { return }
        cancelCoverPick()
        cancel()
    }

    private func cancelCoverPick() {
        guard let pick = coverPick else { return }
        pick.invalidate()
        // Keep a started pick reserved until its panel or read has actually returned.
        if !pick.started { coverPick = nil }
    }

    private func pickCover(_ pick: CoverPick) async {
        guard coverPick === pick, !pick.started else { return }
        pick.started = true
        defer { if coverPick === pick { coverPick = nil } }
        guard let window = inputWindow, canUseCoverPick(pick, in: window) else { return }
        let panel = NSOpenPanel()
        panel.title = language.title("表紙の画像を選ぶ", "Choose a Cover Image", "ひょうしのがぞうをえらぶ")
        panel.message = language.title("今回のEPUBに使う画像を1枚選んでください。", "Select one image for this EPUB.",
                                       "こんかいの EPUB につかうがぞうを1まいえらんでください。")
        panel.prompt = language.title("表紙に使う", "Use as Cover", "ひょうしにつかう")
        panel.allowedContentTypes = [.png, .jpeg]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.canDownloadUbiquitousContents = false
        panel.canResolveUbiquitousConflicts = false

        let answer = await withTaskCancellationHandler {
            guard canUseCoverPick(pick, in: window), inputWindow === window else {
                return NSApplication.ModalResponse.cancel
            }
            pick.panel = panel
            return await panel.beginSheetModal(for: window)
        } onCancel: {
            Task { @MainActor in pick.invalidate() }
        }
        pick.panel = nil
        guard answer == .OK, let url = panel.url else {
            if answer != .cancel, canUseCoverPick(pick, in: window) { coverFailed = true }
            return
        }
        // Balance the panel grant even when an OK result arrives after cancellation or dismissal.
        defer { url.stopAccessingSecurityScopedResource() }
        guard canUseCoverPick(pick, in: window) else { return }
        do {
            let prepared = try await EPUBCover.read(from: url)
            guard canUseCoverPick(pick, in: window) else { return }
            cover = prepared
            rejected = false
        } catch is CancellationError {
            return
        } catch {
            guard canUseCoverPick(pick, in: window) else { return }
            coverFailed = true
        }
    }

    private func canUseCoverPick(_ pick: CoverPick, in window: NSWindow) -> Bool {
        !Task.isCancelled && !pick.invalidated && coverPick === pick && isCurrent() && sheetWindow === window
    }

    private func submit() {
        guard canActOnInput, case let .success(metadata) = validation else { return }
        accepted = accept(metadata, cover)
        rejected = !accepted
    }

    private func validationMessage(for error: any Error) -> String {
        guard let error = error as? Metadata.ValidationError else {
            return language.title("書誌情報を確認してください。", "Check the book details.", "ほんのじょうほうをかくにんしてください。")
        }
        switch error {
        case .missingTitle:
            return language.title("書名を入力してください。", "Enter a book title.", "ほんのなまえをいれてください。")
        case .tooLong(.title):
            return language.title("書名はUTF-8で512バイト以内にしてください。", "Use at most 512 UTF-8 bytes for the book title.",
                                  "ほんのなまえは UTF-8 で 512 ばいとまでです。")
        case .tooLong(.author):
            return language.title("著者名はUTF-8で256バイト以内にしてください。", "Use at most 256 UTF-8 bytes for the author’s name.",
                                  "ちょしゃのなまえは UTF-8 で 256 ばいとまでです。")
        case .invalidCharacter(.title):
            return language.title("書名に改行や使用できない文字が含まれています。",
                                  "The book title contains a line break or an unsupported character.",
                                  "ほんのなまえに、かいぎょうや、つかえないもじがはいっています。")
        case .invalidCharacter(.author):
            return language.title("著者名に改行や使用できない文字が含まれています。",
                                  "The author’s name contains a line break or an unsupported character.",
                                  "ちょしゃのなまえに、かいぎょうや、つかえないもじがはいっています。")
        }
    }

    @MainActor
    private final class CoverPick {
        let id = UUID()
        var started = false
        var panel: NSOpenPanel?
        private(set) var invalidated = false

        func invalidate() {
            invalidated = true
            let activePanel = panel
            panel = nil
            activePanel?.cancel(nil)
        }
    }

    @MainActor
    private final class WindowReference {
        weak var view: NSView?
    }

    private struct WindowReader: NSViewRepresentable {
        let reference: WindowReference

        func makeNSView(context: Context) -> NSView {
            NSView()
        }

        func updateNSView(_ nsView: NSView, context: Context) {
            reference.view = nsView
        }
    }
}
