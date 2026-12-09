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

    private func ui(_ text: String) -> String { menuLanguage.interfaceText(text) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                header
                Spacer()
                Picker(ui("設定の分類"), selection: $section) {
                    ForEach(Section.allCases.filter { $0 != .assist || !session.isDirectRelease }, id: \.self) {
                        Text(ui($0.rawValue)).tag($0)
                    }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }.padding(.horizontal, 22).padding(.top, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch section {
                    case .writing: writingSection
                    case .display:
                        appearanceSection
                        displaySection
                    case .storage: storageSection
                    case .assist:
                        #if !HAZAKURA_DIRECT_RELEASE
                        assistSection
                        #endif
                    case .media: imageSection
                    }
                    if saveRejected {
                        HazakuraNotice(text: ui("設定を保存できませんでした。変換を確定するか、設定を開き直してください。"),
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
        .frame(width: 640, height: 490)
        .sheet(isPresented: Binding(get: { management != nil }, set: { open in
            if !open { management?.invalidate(); management = nil }
        })) {
            if let management {
                CoreAIModelManagementView(management: management, language: menuLanguage) {
                    management.invalidate()
                    self.management = nil
                }
            }
        }
    }

    private var storageSection: some View {
        settingsCard(title: ui("保存")) {
            Toggle(ui("編集中の本文を自動バックアップ"), isOn: $writing.automaticBackups)
                .disabled(session.savedVersionHistoryStore == nil)
            settingsNote(ui("30秒ごとに、選択中の原本付き原稿の変更をこのMacに記録します。1原稿につき最大30版です。「保存版履歴」から比較・復元できます。"))
            if let message = session.automaticBackupNotice { settingsNote(ui(message)) }
        }
    }

    #if !HAZAKURA_DIRECT_RELEASE
    private var assistSection: some View {
        settingsCard(title: "Local Assist") {
            Toggle(ui("Local Assist を使用する"), isOn: $writing.localAssistEnabled)
            Toggle(ui("推敲候補の差分を開いて表示"), isOn: $writing.assistDiffExpanded)
            settingsNote(systemModelStatus)
            if session.assistSystemCoordinator?.hasCoreAI == true {
                Toggle(ui("Gemma 4 E4B でローカル推敲する"), isOn: $writing.coreAIEnabled)
                settingsNote(ui("初回は「モデルを管理…」でモデルを取得します。設定を保存した後、本文を選択してツールバーの「推敲」をクリックしてください。"))
                Button(ui("モデルを管理…")) { management = session.modelManagementForSettings(request.id) }
            } else {
                settingsNote(ui("Gemma 4 E4B の推敲には、Appleシリコン、macOS 27.2以降、モデル配信に対応したビルドが必要です。"))
            }
        }
    }

    private var systemModelStatus: String {
        guard session.assistSystemCoordinator != nil else { return ui("このビルドではシステムの推敲を利用できません。") }
        return switch AssistSystemBackend.status() {
        case .available: ui("Apple Intelligence の推敲を利用できます。")
        case .deviceNotEligible: ui("このMacは Apple Intelligence の対象外です。")
        case .appleIntelligenceNotEnabled: ui("Apple Intelligence はシステム設定でオフになっています。")
        case .modelNotReady: ui("システムのモデルを準備中です。")
        case .localeUnsupported: ui("現在の言語はシステムのモデルに対応していません。")
        case .unavailable: ui("現在システムのモデルを利用できません。")
        }
    }
    #endif

    private var imageSection: some View {
        settingsCard(title: ui("原稿の画像")) {
            Toggle(ui("外部フォルダの参照画像を自動で読み込む"), isOn: $writing.allowExternalFiles)
            settingsNote(ui("選択したワークスペース内の画像は自動で表示します。外部の画像は個別に選択することもできます。"))
            if !session.isDirectRelease {
                Toggle(ui("HTTPSの参照画像を読み込む"), isOn: $writing.allowHTTPSImages)
                settingsNote(ui("オンにすると、プレビューと書き出し時に画像の配信元に接続します。"))
            }
            Toggle(ui("画像を書き出しに含める"), isOn: $writing.embedImages)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(ui("設定"))
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var appearanceSection: some View {
        settingsCard(title: ui("外観")) {
            HStack(spacing: 12) {
                Text(ui("テーマ"))
                    .font(.system(size: 12.5, weight: .medium))
                Spacer(minLength: 10)
                Picker(ui("テーマ"), selection: $choice) {
                    ForEach(WorkspaceSession.Appearance.allCases, id: \.self) { option in
                        Text(option.menuTitle(in: menuLanguage)).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 168)
            }
            HStack(spacing: 12) {
                Text(ui("表示言語"))
                    .font(.system(size: 12.5, weight: .medium))
                Spacer(minLength: 10)
                Picker(ui("表示言語"), selection: $menuLanguage) {
                    ForEach(WorkspaceMenuLanguage.allCases, id: \.self) { language in
                        Text(verbatim: language.optionTitle).tag(language)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 168)
            }
            settingsNote(ui("保存すると、メニューや画面の表示に反映されます。原稿の内容や文字コードは変わりません。"))
            Rectangle().fill(theme.border).frame(height: 1)
            Toggle(ui("テーマの静かなアニメーション"), isOn: $writing.themeAnimation)
            settingsNote(ui("名前付きテーマの背景光や余白のイラストを静かに動かします。動作を抑える設定がオンのときは自動で止まります。"))
        }
    }

    private var writingSection: some View {
        settingsCard(title: ui("編集とプレビュー")) {
            Toggle(ui("このウィンドウにプレビューを表示"), isOn: $showsCurrentPreview)
            Toggle(ui("プレビューを自動更新"), isOn: $writing.livePreview)
            Toggle(ui("プレビューで単発改行を折り返す"), isOn: $writing.previewSoftBreaks)
            Toggle(ui("本文を右端で折り返す"), isOn: $writing.wraps)
            Toggle(ui("空白・タブ・改行を表示"), isOn: $writing.invisibleCharacters)
            Toggle(ui("スペルをチェック"), isOn: $writing.spelling)
            Picker(ui("タブ幅"), selection: $writing.tabWidth) {
                ForEach([2, 4, 8], id: \.self) { Text(menuLanguage.title("\($0) 文字", "\($0) characters", "\($0) もじ")).tag($0) }
            }
            sizeRow(ui("本文"), points: $editorSize)
            sizeRow(ui("プレビュー"), points: $previewSize)
            sizeRow(ui("ワークスペース"), points: $workspaceSize)
            Divider()
            Toggle(ui("Markdown構文をハイライト"), isOn: $writing.syntaxHighlighting)
            Toggle(ui("リスト・括弧の入力補助"), isOn: $writing.smartEditing)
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
        settingsCard(title: ui("表示")) {
            Picker(ui("背景の透過"), selection: $writing.materialStrength) {
                Text(ui("オフ")).tag(WritingOptions.MaterialStrength.off)
                Text(ui("控えめ")).tag(WritingOptions.MaterialStrength.quiet)
                Text(ui("標準")).tag(WritingOptions.MaterialStrength.normal)
                Text(ui("強め")).tag(WritingOptions.MaterialStrength.clear)
            }
            MarkdownReaderTextSizePicker(title: LocalizedStringKey(ui("読書を開くときの文字サイズ")), language: menuLanguage, selection: $readerTextSize)
            settingsNote(ui("次に開く読書画面に適用します。編集画面、右ペイン、書き出しには反映しません。"))

            Rectangle().fill(theme.border).frame(height: 1)

            HazakuraSectionLabel(title: ui("次のウィンドウのペイン"))
            ForEach(WorkspaceSession.SidePane.allCases, id: \.self) { pane in
                Toggle(pane.menuTitle(in: menuLanguage), isOn: Binding(get: { !hiddenSidePanes.contains(pane) }, set: { visible in
                    if visible { hiddenSidePanes.remove(pane) }
                    else { hiddenSidePanes.insert(pane) }
                }))
                .toggleStyle(.switch)
                .font(.system(size: 12.5))
            }
            settingsNote(ui("今のウィンドウの表示・幅は変わりません。"))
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
                 ? ui("初期化はまだ保存していません。「保存」で現在の選択を反映します。")
                 : ui("「初期値に戻す」でこの画面の設定を初期値に戻します。変更は「保存」まで反映されません。"))
                .font(.system(size: 11))
                .foregroundStyle(theme.faintText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(ui("初期値に戻す")) {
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
                Button(ui("キャンセル")) { session.dismissAppearanceSettings(request.id) }
                    .keyboardShortcut(.cancelAction)
                Button(ui("保存")) {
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
}
