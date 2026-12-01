import SwiftUI

struct AppearanceSettingsView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.AppearanceSettingsRequest
    @Environment(\.hazakuraTheme) private var theme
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
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    appearanceSection
                    displaySection
                    manuscriptTransferGuide
                    if saveRejected {
                        HazakuraNotice(text: "設定を保存できませんでした。変換を確定するか、設定を開き直してください。",
                                       systemImage: "exclamationmark.triangle", tint: theme.warning)
                            .clipShape(.rect(cornerRadius: 6))
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Rectangle().fill(theme.border).frame(height: 1)
            footer
        }
        .frame(width: 468, height: 620)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("設定")
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Hazakura Editor Next")
                .font(.system(size: 11.5))
                .foregroundStyle(theme.faintText)
        }
    }

    private var appearanceSection: some View {
        settingsCard(title: "外観") {
            HStack(spacing: 12) {
                Text("テーマ")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer(minLength: 10)
                Picker("テーマ", selection: $choice) {
                    ForEach(WorkspaceSession.Appearance.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 168)
            }
            HStack(spacing: 12) {
                Text("メニューの言語")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer(minLength: 10)
                Picker("メニューの言語 / Menu Language", selection: $menuLanguage) {
                    ForEach(WorkspaceMenuLanguage.allCases, id: \.self) { language in
                        Text(verbatim: language.optionTitle).tag(language)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 168)
            }
            settingsNote("外観はこのウィンドウに、メニューの言語はメニューバーに適用します。本文の言語や文字コードは変わりません。")
        }
    }

    private var displaySection: some View {
        settingsCard(title: "表示") {
            MarkdownReaderTextSizePicker(title: "読書を開くときの文字サイズ", selection: $readerTextSize)
            settingsNote("次に開く読書画面に適用します。編集画面、右ペイン、書き出しには反映しません。")

            Rectangle().fill(theme.border).frame(height: 1)

            HazakuraSectionLabel(title: "次のウィンドウのペイン")
            ForEach(WorkspaceSession.SidePane.allCases, id: \.self) { pane in
                Toggle(pane.title, isOn: Binding(get: { !hiddenSidePanes.contains(pane) }, set: { visible in
                    if visible { hiddenSidePanes.remove(pane) }
                    else { hiddenSidePanes.insert(pane) }
                }))
                .toggleStyle(.switch)
                .font(.system(size: 12.5))
            }
            settingsNote("今のウィンドウの表示・幅は変わりません。")
        }
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HazakuraSectionLabel(title: title)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(theme.border, lineWidth: 1)
        }
    }

    private func settingsNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(theme.mutedText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(resettingPreferences
                 ? "初期化はまだ保存していません。「保存」で現在の選択を反映します。"
                 : "「初期値に戻す」でこの画面の設定を初期値に戻します。変更は「保存」まで反映されません。")
                .font(.system(size: 11))
                .foregroundStyle(theme.faintText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("初期値に戻す") {
                    choice = .system
                    readerTextSize = .standard
                    hiddenSidePanes = []
                    menuLanguage = .japanese
                    resettingPreferences = true
                    saveRejected = false
                }
                .buttonStyle(.borderless)
                .foregroundStyle(theme.mutedText)
                Spacer()
                Button("キャンセル") { session.dismissAppearanceSettings(request.id) }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    saveRejected = !session.confirmAppearanceSettings(
                        request.id, choice: choice, readerTextSize: readerTextSize, hiddenSidePanes: hiddenSidePanes,
                        menuLanguage: menuLanguage, resettingPreferences: resettingPreferences
                    )
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(session.tabs.isComposing)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(theme.chrome)
    }

    private var manuscriptTransferGuide: some View {
        // The menu still uses the saved language while this settings draft is open.
        let language = request.initialMenuLanguage
        return VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup {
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
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                }
                .frame(height: 148)
            } label: {
                HazakuraSectionLabel(title: "第一世代から原稿を引き継ぐ")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(theme.border, lineWidth: 1)
        }
    }
}
