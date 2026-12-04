import SwiftUI

struct AppearanceSettingsView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.AppearanceSettingsRequest
    @Environment(\.hazakuraTheme) private var theme
    let saveSizes: (Double, Double, Double) -> Void
    private enum Section: String, CaseIterable { case writing = "編集", display = "外観", media = "画像", storage = "保存", assist = "推敲" }
    @State private var section: Section = .writing
    @State private var writing: WritingOptions
    @State private var editorSize: Double
    @State private var previewSize: Double
    @State private var workspaceSize: Double
    @State private var choice: WorkspaceSession.Appearance
    @State private var readerTextSize: MarkdownReaderTextSize
    @State private var hiddenSidePanes: Set<WorkspaceSession.SidePane>
    @State private var menuLanguage: WorkspaceMenuLanguage
    @State private var showsCurrentPreview: Bool
    @State private var management: CoreAIModelManagement?
    @State private var resettingPreferences = false
    @State private var saveRejected = false

    init(session: WorkspaceSession, request: WorkspaceSession.AppearanceSettingsRequest, sizes: (editor: Double, preview: Double, workspace: Double),
         saveSizes: @escaping (Double, Double, Double) -> Void) {
        _showsCurrentPreview = State(initialValue: session.showsSidePane(.preview))
        _section = State(initialValue: request.opensAssistSettings ? .assist : .writing)
        self.saveSizes = saveSizes
        _writing = State(initialValue: session.writingOptions)
        _editorSize = State(initialValue: sizes.editor)
        _previewSize = State(initialValue: sizes.preview)
        _workspaceSize = State(initialValue: sizes.workspace)
        self.session = session
        self.request = request
        _choice = State(initialValue: request.initialChoice)
        _readerTextSize = State(initialValue: request.initialReaderTextSize)
        _hiddenSidePanes = State(initialValue: request.initialHiddenSidePanes)
        _menuLanguage = State(initialValue: request.initialMenuLanguage)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                header
                Spacer()
                Picker("設定の分類", selection: $section) {
                    ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }.padding(.horizontal, 22).padding(.top, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch section {
                    case .writing: writingSection
                    case .display:
                        appearanceSection
                        displaySection
                    case .storage:
                        storageSection
                        manuscriptTransferGuide
                    case .assist: assistSection
                    case .media: imageSection
                    }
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
        .frame(width: 490, height: 490)
        .sheet(isPresented: Binding(get: { management != nil }, set: { open in
            if !open { management?.invalidate(); management = nil }
        })) {
            if let management {
                CoreAIModelManagementView(management: management, language: request.initialMenuLanguage) {
                    management.invalidate()
                    self.management = nil
                }
            }
        }
    }

    private var storageSection: some View {
        settingsCard(title: "保存") {
            Toggle("編集中の本文を自動バックアップ", isOn: $writing.automaticBackups)
                .disabled(session.savedVersionHistoryStore == nil)
            settingsNote("30秒ごとに、選択中の原本付き原稿の変更をこのMacに記録します。1原稿につき最大30版です。「保存版履歴」から比較・復元できます。")
            if let message = session.automaticBackupNotice { settingsNote(message) }
        }
    }

    private var assistSection: some View {
        settingsCard(title: "Local Assist") {
            Toggle("Local Assist を使用する", isOn: $writing.localAssistEnabled)
            Toggle("推敲候補の差分を開いて表示", isOn: $writing.assistDiffExpanded)
            settingsNote(systemModelStatus)
            if session.assistSystemCoordinator?.hasCoreAI == true {
                Toggle("Gemma 4 E4B でローカル推敲する", isOn: $writing.coreAIEnabled)
                settingsNote("初回は「モデルを管理…」でモデルを取得します。設定を保存した後、本文を選択してツールバーの「推敲」をクリックしてください。")
                Button("モデルを管理…") { management = session.modelManagementForSettings(request.id) }
            } else {
                settingsNote("Gemma 4 E4B の推敲には、Appleシリコン、macOS 27.2以降、モデル配信に対応したビルドが必要です。")
            }
        }
    }

    private var systemModelStatus: String {
        guard session.assistSystemCoordinator != nil else { return "このビルドではシステムの推敲を利用できません。" }
        return switch AssistSystemBackend.status() {
        case .available: "Apple Intelligence の推敲を利用できます。"
        case .deviceNotEligible: "このMacは Apple Intelligence の対象外です。"
        case .appleIntelligenceNotEnabled: "Apple Intelligence はシステム設定でオフになっています。"
        case .modelNotReady: "システムのモデルを準備中です。"
        case .localeUnsupported: "現在の言語はシステムのモデルに対応していません。"
        case .unavailable: "現在システムのモデルを利用できません。"
        }
    }

    private var imageSection: some View {
        settingsCard(title: "原稿の画像") {
            Toggle("外部フォルダの参照画像を自動で読み込む", isOn: $writing.allowExternalFiles)
            settingsNote("選択したワークスペース内の画像は自動で表示します。外部の画像は個別に選択することもできます。")
            Toggle("HTTPSの参照画像を読み込む", isOn: $writing.allowHTTPSImages)
            settingsNote("オンにすると、プレビューと書き出し時に画像の配信元に接続します。")
            Toggle("画像を書き出しに含める", isOn: $writing.embedImages)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("設定")
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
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

    private var writingSection: some View {
        settingsCard(title: "編集とプレビュー") {
            Toggle("このウィンドウにプレビューを表示", isOn: $showsCurrentPreview)
            Toggle("プレビューを自動更新", isOn: $writing.livePreview)
            Toggle("本文を右端で折り返す", isOn: $writing.wraps)
            Toggle("空白・タブ・改行を表示", isOn: $writing.invisibleCharacters)
            Toggle("スペルをチェック", isOn: $writing.spelling)
            Picker("タブ幅", selection: $writing.tabWidth) {
                ForEach([2, 4, 8], id: \.self) { Text("\($0) 文字").tag($0) }
            }
            sizeRow("本文", points: $editorSize)
            sizeRow("プレビュー", points: $previewSize)
            sizeRow("ワークスペース", points: $workspaceSize)
            Divider()
            Toggle("えるモード", isOn: $writing.lMode)
            sizeRow("えるモード", points: $writing.focusSize)
            Toggle("えるモードで入力行を中央に保つ", isOn: $writing.typewriter)
        }
    }

    private func sizeRow(_ title: String, points: Binding<Double>) -> some View {
        HStack {
            Text(title).frame(width: 100, alignment: .leading)
            Slider(value: points, in: WorkspaceTextSizeControl.range, step: 1) { Text(title) }.labelsHidden()
            Text("\(Int(points.wrappedValue)) pt").monospacedDigit().frame(width: 42, alignment: .trailing)
        }
    }

    private var displaySection: some View {
        settingsCard(title: "表示") {
            Picker("背景の透過", selection: $writing.materialStrength) {
                Text("オフ").tag(WritingOptions.MaterialStrength.off)
                Text("控えめ").tag(WritingOptions.MaterialStrength.quiet)
                Text("標準").tag(WritingOptions.MaterialStrength.normal)
                Text("強め").tag(WritingOptions.MaterialStrength.clear)
            }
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
                    writing = .init()
                    showsCurrentPreview = true
                    editorSize = 14
                    previewSize = 15
                    workspaceSize = 13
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
                        menuLanguage: menuLanguage, resettingPreferences: resettingPreferences, writing: writing,
                        showsCurrentPreview: showsCurrentPreview
                    )
                    if !saveRejected {
                        saveSizes(editorSize, previewSize, workspaceSize)
                    }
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
