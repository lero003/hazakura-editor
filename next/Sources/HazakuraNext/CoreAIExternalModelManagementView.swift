import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct CoreAIExternalModelManagementView: View {
    let management: CoreAIExternalModelManagement
    let language: WorkspaceMenuLanguage

    @State private var showsPicker = false
    @State private var awaitingFolder = false
    @State private var pendingRemoval: UUID?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                statusLabel
                HStack {
                    Button(language.title("登録を確認", "Check Registration", "とうろくをたしかめる")) {
                        management.inspect()
                    }
                    .disabled(!management.canInspect)
                    Button(language.title("フォルダを選んで登録…", "Register Folder…", "ふぉるだをえらんでとうろく…")) {
                        guard management.canRegister, !awaitingFolder else { return }
                        awaitingFolder = true
                        showsPicker = true
                    }
                    .disabled(!management.canRegister)
                    Button(language.title("登録を解除…", "Unregister…", "とうろくをはずす…")) {
                        guard pendingRemoval == nil else { return }
                        pendingRemoval = management.removalOffer
                    }
                    .disabled(management.removalOffer == nil)
                }
                .disabled(awaitingFolder)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(language.title("外部フォルダの登録", "External Folder Registration", "そとのふぉるだのとうろく"))
                .accessibilityAddTraits(.isHeader)
        }
        .fileImporter(isPresented: $showsPicker, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            guard awaitingFolder else { return }
            awaitingFolder = false
            if let folders = try? result.get(), folders.count == 1, let folder = folders.first {
                management.register(folder)
            } else {
                management.rejectSelection()
            }
        } onCancellation: {
            awaitingFolder = false
        }
        .alert(
            language.title("外部フォルダの登録を解除しますか？", "Unregister the External Folder?", "そとのふぉるだのとうろくをはずしますか？"),
            isPresented: showsRemoval, presenting: pendingRemoval
        ) { id in
            Button(language.title("キャンセル", "Cancel", "とりけす"), role: .cancel) { pendingRemoval = nil }
                .keyboardShortcut(.defaultAction)
            Button(language.title("登録を解除", "Unregister", "とうろくをはずす"), role: .destructive) {
                management.unregister(expected: id)
            }
        } message: { _ in
            Text(language.title("このアプリの登録記録だけを消します。元のフォルダやファイルは変更しません。",
                                "Only this app’s registration is removed. The folder and its files won’t change.",
                                "このあぷりのとうろくのきろくだけをけします。もとのふぉるだやふぁいるはかわりません。"))
        }
        .onDisappear { awaitingFolder = false }
    }

    @ViewBuilder private var statusLabel: some View {
        if management.isBusy {
            ProgressView(language.title("外部モデルの登録を処理しています…", "Working on the external registration…", "そとのもでるのとうろくをしょりしています…"))
                .controlSize(.small)
            Text(language.title("途中で閉じた場合は、開き直して「登録を確認」を選んでください。",
                                "If you close this sheet before it finishes, reopen it and choose Check Registration.",
                                "とちゅうでとじたときは、ひらきなおして「とうろくをたしかめる」をえらんでください。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(statusMessage).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var showsRemoval: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    private var statusMessage: String {
        switch management.status {
        case .unchecked:
            language.title("登録の有無とファイルの状態は「登録を確認」で調べます。",
                           "Use Check Registration to check for a registration and verify its files.",
                           "「とうろくをたしかめる」でとうろくとふぁいるをしらべます。")
        case .notRegistered:
            language.title("未登録です。展開済みの Gemma 4 E4B v2 フォルダを読み取り専用で登録できます。",
                           "No folder is registered. You can register the unpacked Gemma 4 E4B v2 folder as read-only.",
                           "まだとうろくされていません。てんかいずみの Gemma 4 E4B v2 のふぉるだをよみとりせんようでとうろくできます。")
        case .verified:
            language.title("登録済みです。照合に成功しましたが、このフォルダはまだ推論には使えません。",
                           "Registered and verified. Inference from this folder isn’t available yet.",
                           "とうろくとふぁいるのかくにんができました。このふぉるだはまだすいろんにつかえません。")
        case .unusable:
            language.title("登録済みのフォルダを照合できません。登録だけを解除して、対応するフォルダを選び直せます。",
                           "The registered folder couldn’t be verified. Unregister it to choose a supported folder again.",
                           "とうろくしたふぉるだをたしかめられません。とうろくをはずして、つかえるふぉるだをえらびなおせます。")
        case .selectionRejected:
            language.title("選んだフォルダを読み取り専用で確認できません。展開済みの固定モデルフォルダを選び直してください。",
                           "The selected folder couldn’t be verified with read-only access. Choose the unpacked designated model folder.",
                           "えらんだふぉるだをよみとりせんようでたしかめられません。てんかいずみのもでるのふぉるだをえらびなおしてください。")
        case .unavailable:
            language.title("登録を確認または変更できませんでした。記録を上書きせず、「登録を確認」で調べ直してください。",
                           "The registration couldn’t be checked or changed. Use Check Registration to check again; the app won’t overwrite the record.",
                           "とうろくをたしかめたり、かえたりできませんでした。きろくをうわがきせず、「とうろくをたしかめる」でしらべなおしてください。")
        }
    }
}
