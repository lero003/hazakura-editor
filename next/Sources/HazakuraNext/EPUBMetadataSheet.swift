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
        accept: @escaping @MainActor (MarkdownEPUBExport.Metadata, EPUBCover?) -> Bool,
        cancel: @escaping @MainActor () -> Void,
        isCurrent: @escaping @MainActor () -> Bool
    ) {
        self.accept = accept
        self.cancel = cancel
        self.isCurrent = isCurrent
    }

    var body: some View {
        let validation = self.validation
        let current = isCurrent()
        let pick = current ? coverPick : nil
        VStack(alignment: .leading, spacing: 12) {
            Text("EPUB書き出し").font(.headline).accessibilityAddTraits(.isHeader)
            Text("入力した書誌情報は今回の書き出しにだけ使います。")
                .font(.callout)
                .foregroundStyle(.secondary)
            Form {
                TextField("書名", text: $draft.title)
                    .focused($focusedField, equals: .title)
                TextField("著者（任意）", text: $draft.author)
                    .focused($focusedField, equals: .author)
                Picker("言語", selection: $draft.language) {
                    Text("未指定").tag(Metadata.Language.unspecified)
                    Text("日本語").tag(Metadata.Language.japanese)
                    Text("英語").tag(Metadata.Language.english)
                }
            }
            .formStyle(.columns)
            coverControls(current: current)
            if case let .failure(error) = validation {
                Text(validationMessage(for: error))
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if rejected {
                Text("続行できませんでした。キャンセルして、書き出しをやり直してください。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel, action: cancelSheet)
                    .keyboardShortcut(.cancelAction)
                Button("続ける", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!current || accepted || coverPick != nil || (try? validation.get()) == nil)
            }
        }
        .defaultFocus($focusedField, .title)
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
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(cover == nil ? "表紙なし" : "表紙を設定済み")
                Spacer()
                Button(cover == nil ? "表紙を選ぶ…" : "表紙を選び直す…", action: requestCover)
                if cover != nil {
                    Button("表紙を外す", action: removeCover)
                }
            }
            .disabled(!current || accepted || coverPick != nil)
            Text("表紙は任意です。PNGまたはJPEG（4 MiB以下）を選べます。")
                .font(.callout)
                .foregroundStyle(.secondary)
            if coverPick != nil {
                ProgressView("表紙の選択・読み込み中…")
                    .controlSize(.small)
            } else if coverFailed {
                Text("表紙を読み込めませんでした。ローカルにある別のPNGまたはJPEGを選んでください。")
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
        panel.title = "表紙の画像を選ぶ"
        panel.message = "今回のEPUBに使う画像を1枚選んでください。"
        panel.prompt = "表紙に使う"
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

    private func validationMessage(for error: any Error) -> LocalizedStringKey {
        guard let error = error as? Metadata.ValidationError else { return "書誌情報を確認してください。" }
        switch error {
        case .missingTitle: return "書名を入力してください。"
        case .tooLong(.title): return "書名はUTF-8で512バイト以内にしてください。"
        case .tooLong(.author): return "著者名はUTF-8で256バイト以内にしてください。"
        case .invalidCharacter(.title): return "書名に改行や使用できない文字が含まれています。"
        case .invalidCharacter(.author): return "著者名に改行や使用できない文字が含まれています。"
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
