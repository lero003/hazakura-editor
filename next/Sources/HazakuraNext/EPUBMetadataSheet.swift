import AppKit
import SwiftUI

@MainActor
struct EPUBMetadataSheet: View {
    private typealias Metadata = MarkdownEPUBExport.Metadata

    private struct Draft: Equatable {
        var title = Metadata.standard.title
        var author = Metadata.standard.author ?? ""
        var language = Metadata.standard.language
    }

    private enum Field: Hashable { case title, author }

    private let accept: @MainActor (Metadata) -> Bool
    private let cancel: @MainActor () -> Void
    @State private var draft = Draft()
    @State private var accepted = false
    @State private var rejected = false
    @State private var windowReference = WindowReference()
    @FocusState private var focusedField: Field?

    init(accept: @escaping @MainActor (MarkdownEPUBExport.Metadata) -> Bool, cancel: @escaping @MainActor () -> Void) {
        self.accept = accept
        self.cancel = cancel
    }

    var body: some View {
        let validation = self.validation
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
                Button("キャンセル", role: .cancel) { cancel() }
                    .keyboardShortcut(.cancelAction)
                Button("続ける", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(accepted || (try? validation.get()) == nil)
            }
        }
        .defaultFocus($focusedField, .title)
        .onChange(of: draft) { rejected = false }
        .padding(20)
        .frame(width: 440)
        .background {
            WindowReader(reference: windowReference)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var validation: Result<Metadata, any Error> {
        Result { try Metadata(title: draft.title, author: draft.author, language: draft.language) }
    }

    private func submit() {
        // Use this sheet's live field editor, not a cached focus state or another window.
        guard !accepted, let window = windowReference.view?.window,
              (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              case let .success(metadata) = validation else { return }
        accepted = accept(metadata)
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
