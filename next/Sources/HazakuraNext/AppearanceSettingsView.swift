import SwiftUI

struct AppearanceSettingsView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.AppearanceSettingsRequest
    @State private var choice: WorkspaceSession.Appearance
    @State private var readerTextSize: MarkdownReaderTextSize
    @State private var hiddenSidePanes: Set<WorkspaceSession.SidePane>
    @State private var menuLanguage: WorkspaceMenuLanguage
    @State private var resettingPreferences = false
    @State private var saveRejected = false

    init(session: WorkspaceSession, request: WorkspaceSession.AppearanceSettingsRequest) {
        self.session = session
        self.request = request
        _choice = State(initialValue: request.initialChoice)
        _readerTextSize = State(initialValue: request.initialReaderTextSize)
        _hiddenSidePanes = State(initialValue: request.initialHiddenSidePanes)
        _menuLanguage = State(initialValue: request.initialMenuLanguage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("設定")
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Picker("外観", selection: $choice) {
                ForEach(WorkspaceSession.Appearance.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
            Picker("メニューの言語 / Menu Language", selection: $menuLanguage) {
                ForEach(WorkspaceMenuLanguage.allCases, id: \.self) { language in
                    Text(verbatim: language.optionTitle).tag(language)
                }
            }
            .pickerStyle(.menu)
            Text("この設定はメニューバーに適用します。本文の言語や文字コードは変わりません。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            MarkdownReaderTextSizePicker(title: "読書を開くときの文字サイズ", selection: $readerTextSize)
            Text("文字サイズは次に開く読書画面に適用します。編集画面、右ペイン、書き出しには反映しません。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            GroupBox("次のウィンドウのペイン") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(WorkspaceSession.SidePane.allCases, id: \.self) { pane in
                        Toggle(pane.title, isOn: Binding(get: { !hiddenSidePanes.contains(pane) }, set: { visible in
                            if visible { hiddenSidePanes.remove(pane) }
                            else { hiddenSidePanes.insert(pane) }
                        }))
                    }
                    Text("今のウィンドウの表示・幅は変わりません。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if saveRejected {
                Label("設定を保存できませんでした。変換を確定するか、設定を開き直してください。", systemImage: "info.circle")
                    .font(.callout)
            }
            Text(resettingPreferences
                 ? "初期化はまだ保存していません。「保存」で現在の選択を反映します。"
                 : "「初期値に戻す」でこの画面の設定を初期値に戻します。変更は「保存」まで反映されません。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            manuscriptTransferGuide
            HStack {
                Button("初期値に戻す") {
                    choice = .system
                    readerTextSize = .standard
                    hiddenSidePanes = []
                    menuLanguage = .japanese
                    resettingPreferences = true
                    saveRejected = false
                }
                Spacer()
                Button("キャンセル") { session.dismissAppearanceSettings(request.id) }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    saveRejected = !session.confirmAppearanceSettings(
                        request.id, choice: choice, readerTextSize: readerTextSize, hiddenSidePanes: hiddenSidePanes,
                        menuLanguage: menuLanguage, resettingPreferences: resettingPreferences
                    )
                }
                .keyboardShortcut(.defaultAction)
                .disabled(session.tabs.isComposing)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private var manuscriptTransferGuide: some View {
        // The menu still uses the saved language while this settings draft is open.
        let language = request.initialMenuLanguage
        return DisclosureGroup("第一世代から原稿を引き継ぐ") {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("設定、章順、読書位置、復旧記録は引き継ぎません。必要な原稿だけをファイルとして開き直します。")
                    Text("1. 第一世代の「別名で保存…」で、元ファイルを上書きせず、未使用の名前でMarkdownまたはテキストとして保存します。下書きを復元して引き継ぐ場合、第一世代の復元や保存で元の復旧記録が変わることがあります。")
                    Text("2. 保存を確認し、第二世代の設定を閉じます。案内を読んだだけなら「キャンセル」を選びます。UTF-8またはBOM付きUTF-16の原稿は「\(language.fileMenu)」→「\(language.openFile)」で、Shift-JISまたはEUC-JPの原稿は「\(language.fileMenu)」→「\(language.openWithEncoding)」で、対応する読み取り専用の項目を選びます。")
                    if menuLanguage != language {
                        Text("上のメニュー名は、言語の変更を取り消した場合の表記です。言語を変更して保存する場合は、⌘, で設定を開き直すと新しいメニュー名を確認できます。")
                    }
                    Text("保存を取り消した場合や保存できなかった場合は、第一世代の編集タブを閉じずに原稿を残してください。第二世代で開けない場合も、別名保存したファイルと第一世代の原稿は残してください。")
                }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
            }
            .frame(height: 152)
            .padding(.top, 4)
        }
    }
}
