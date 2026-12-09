import SwiftUI

struct AppearanceSettingsView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.AppearanceSettingsRequest
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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

    private var previewScheme: ColorScheme {
        switch choice {
        case .light, .shokou, .edohigan: .light
        case .dark, .yakou, .shinkai, .crt: .dark
        case .system: systemColorScheme
        }
    }

    private var theme: HazakuraTheme {
        HazakuraTheme(colorScheme: previewScheme, choice: choice)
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
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 12)
            Rectangle().fill(theme.border).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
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
        .frame(width: 660, height: 540)
        .background(theme.paper)
        .foregroundStyle(theme.text)
        .environment(\.hazakuraTheme, theme)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: choice)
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
            toggleRow(ui("編集中の本文を自動バックアップ"), isOn: $writing.automaticBackups,
                      disabled: session.savedVersionHistoryStore == nil)
            settingsNote(ui("30秒ごとに、選択中の原本付き原稿の変更をこのMacに記録します。1原稿につき最大30版です。「保存版履歴」から比較・復元できます。"))
            if let message = session.automaticBackupNotice { settingsNote(ui(message)) }
        }
    }

    #if !HAZAKURA_DIRECT_RELEASE
    private var assistSection: some View {
        settingsCard(title: "Local Assist") {
            toggleRow(ui("Local Assist を使用する"), isOn: $writing.localAssistEnabled)
            toggleRow(ui("推敲候補の差分を開いて表示"), isOn: $writing.assistDiffExpanded)
            settingsNote(systemModelStatus)
            if session.assistSystemCoordinator?.hasCoreAI == true {
                toggleRow(ui("Gemma 4 E4B でローカル推敲する"), isOn: $writing.coreAIEnabled)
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
            toggleRow(ui("外部フォルダの参照画像を自動で読み込む"), isOn: $writing.allowExternalFiles)
            settingsNote(ui("選択したワークスペース内の画像は自動で表示します。外部の画像は個別に選択することもできます。"))
            if !session.isDirectRelease {
                toggleRow(ui("HTTPSの参照画像を読み込む"), isOn: $writing.allowHTTPSImages)
                settingsNote(ui("オンにすると、プレビューと書き出し時に画像の配信元に接続します。"))
            } else {
                settingsNote(ui("GitHub版ではローカル画像のみ表示します（HTTPS画像は取得しません）。"))
            }
            toggleRow(ui("画像を書き出しに含める"), isOn: $writing.embedImages)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: ui("設定"))
                .font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var appearanceSection: some View {
        settingsCard(title: ui("テーマと言語")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: ui("テーマ"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.text)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 136, maximum: 160), spacing: 10)], spacing: 10) {
                    ForEach(WorkspaceSession.Appearance.allCases, id: \.self) { option in
                        ThemeSwatchCard(
                            option: option,
                            title: option.menuTitle(in: menuLanguage),
                            isSelected: choice == option,
                            systemColorScheme: systemColorScheme,
                            activeBorder: theme.accent
                        ) {
                            choice = option
                        }
                    }
                }
            }
            Rectangle().fill(theme.border).frame(height: 1)
            pickerRow(ui("背景の透過"), selection: $writing.materialStrength) {
                Text(verbatim: ui("オフ")).tag(WritingOptions.MaterialStrength.off)
                Text(verbatim: ui("控えめ")).tag(WritingOptions.MaterialStrength.quiet)
                Text(verbatim: ui("標準")).tag(WritingOptions.MaterialStrength.normal)
                Text(verbatim: ui("強め")).tag(WritingOptions.MaterialStrength.clear)
            }
            toggleRow(ui("テーマの静かなアニメーション"), isOn: $writing.themeAnimation)
            settingsNote(ui("名前付きテーマの背景光や余白のイラストを静かに動かします。動作を抑える設定がオンのときは自動で止まります。"))
            Rectangle().fill(theme.border).frame(height: 1)
            pickerRow(ui("表示言語"), selection: $menuLanguage) {
                ForEach(WorkspaceMenuLanguage.allCases, id: \.self) { language in
                    Text(verbatim: language.optionTitle).tag(language)
                }
            }
            settingsNote(ui("保存すると、メニューや画面の表示に反映されます。原稿の内容や文字コードは変わりません。"))
        }
    }

    private var writingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsCard(title: ui("エディタ")) {
                toggleRow(ui("本文を右端で折り返す"), isOn: $writing.wraps)
                toggleRow(ui("空白・タブ・改行を表示"), isOn: $writing.invisibleCharacters)
                toggleRow(ui("スペルをチェック"), isOn: $writing.spelling)
                toggleRow(ui("Markdown構文をハイライト"), isOn: $writing.syntaxHighlighting)
                toggleRow(ui("リスト・括弧の入力補助"), isOn: $writing.smartEditing)
                settingsNote(ui("改行時のリスト・引用の自動継続や、選択テキストの装飾囲みを有効にします。"))
                pickerRow(ui("タブ幅"), selection: $writing.tabWidth) {
                    ForEach([2, 4, 8], id: \.self) {
                        Text(verbatim: menuLanguage.title("\($0) 文字", "\($0) characters", "\($0) もじ")).tag($0)
                    }
                }
            }

            settingsCard(title: menuLanguage.title("えるモード", "L Mode", "えるもーど")) {
                toggleRow(menuLanguage.title("えるモード", "L Mode", "えるもーど"), isOn: $writing.lMode)
                sizeRow(menuLanguage.title("文字サイズ", "Text Size", "もじさいず"), points: $writing.focusSize)
                toggleRow(
                    menuLanguage.title("えるモードで入力行を中央に保つ", "Keep active line centered in L Mode",
                                       "えるもーどで にゅうりょくぎょうを ちゅうおうに たもつ"),
                    isOn: $writing.typewriter
                )
                settingsNote(menuLanguage.title("原稿の左右に余白を取り、少し大きめの読み書き書体に切り替えます。Markdownや保存内容は変更しません。",
                                                "Adds generous horizontal margins and reading typography without changing your Markdown or saved file.",
                                                "げんこうのさゆうによはくをとり、よみかきしやすいしょたいにきりかえます。Markdownやほぞんないようはかえません。"))
            }

            settingsCard(title: ui("プレビュー")) {
                toggleRow(ui("このウィンドウにプレビューを表示"), isOn: $showsCurrentPreview)
                toggleRow(ui("プレビューを自動更新"), isOn: $writing.livePreview)
                toggleRow(ui("プレビューで単発改行を折り返す"), isOn: $writing.previewSoftBreaks)
                settingsNote(ui("Markdownの単発改行をプレビュー上で改行として表示します。原文は変更しません。"))
            }

            settingsCard(title: ui("文字サイズ")) {
                sizeRow(ui("本文"), points: $editorSize)
                sizeRow(ui("プレビュー"), points: $previewSize)
                sizeRow(ui("ワークスペース"), points: $workspaceSize)
                Rectangle().fill(theme.border).frame(height: 1)
                pickerRow(ui("読書モード（初期値）"), selection: $readerTextSize) {
                    ForEach(MarkdownReaderTextSize.allCases, id: \.self) { size in
                        Text(verbatim: size.title(in: menuLanguage)).tag(size)
                    }
                }
                settingsNote(ui("読書モードを開いたときの初期サイズ（標準 15 pt／大きめ 20 pt）です。読書画面の「Aa」ボタンからも切り替えられます。"))
            }
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>, disabled: Bool = false) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: title)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.text)
            Spacer(minLength: 12)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(disabled)
        }
    }

    private func pickerRow<Selection: Hashable, Content: View>(
        _ title: String, selection: Binding<Selection>, @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: title)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.text)
            Spacer(minLength: 10)
            Picker(title, selection: selection, content: content)
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 168)
        }
    }

    private func sizeRow(_ title: String, points: Binding<Double>) -> some View {
        HStack {
            Text(verbatim: title)
                .font(.system(size: 12.5))
                .frame(width: 104, alignment: .leading)
            Slider(value: points, in: WorkspaceTextSizeControl.range, step: 1) { Text(verbatim: title) }.labelsHidden()
            Text(verbatim: "\(Int(points.wrappedValue)) pt")
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(theme.mutedText)
                .frame(width: 42, alignment: .trailing)
        }
    }

    private var displaySection: some View {
        settingsCard(title: ui("新規ウィンドウのペイン")) {
            ForEach(WorkspaceSession.SidePane.allCases, id: \.self) { pane in
                toggleRow(pane.menuTitle(in: menuLanguage), isOn: Binding(get: { !hiddenSidePanes.contains(pane) }, set: { visible in
                    if visible { hiddenSidePanes.remove(pane) }
                    else { hiddenSidePanes.insert(pane) }
                }))
            }
            settingsNote(ui("新しく開くウィンドウの初期表示に適用します。今のウィンドウの表示・幅は変わりません。"))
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

private struct ThemeSwatchCard: View {
    let option: WorkspaceSession.Appearance
    let title: String
    let isSelected: Bool
    let systemColorScheme: ColorScheme
    let activeBorder: Color
    let action: () -> Void
    @State private var hovering = false

    private var swatchTheme: HazakuraTheme {
        let scheme: ColorScheme = switch option {
        case .light, .shokou, .edohigan: .light
        case .dark, .yakou, .shinkai, .crt: .dark
        case .system: systemColorScheme
        }
        return HazakuraTheme(colorScheme: scheme, choice: option)
    }

    var body: some View {
        let swatch = swatchTheme
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(swatch.surface)
                        .frame(height: 44)
                        .overlay(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(swatch.paper)
                                .padding(5)
                                .overlay(alignment: .topLeading) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Capsule()
                                            .fill(swatch.accent)
                                            .frame(width: 28, height: 3)
                                        Capsule()
                                            .fill(swatch.text.opacity(0.65))
                                            .frame(width: 46, height: 2.5)
                                        Capsule()
                                            .fill(swatch.mutedText.opacity(0.45))
                                            .frame(width: 34, height: 2.5)
                                    }
                                    .padding(10)
                                }
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(swatch.borderStrong.opacity(0.7), lineWidth: 0.75)
                        }
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(activeBorder)
                            .background(Circle().fill(swatch.paper).padding(2))
                            .padding(5)
                    }
                }
                Text(verbatim: title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(swatch.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(swatch.chrome.opacity(hovering ? 1.0 : 0.75), in: .rect(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(
                        isSelected ? activeBorder : (hovering ? swatch.borderStrong : swatch.border),
                        lineWidth: isSelected ? 1.75 : 1
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityLabel(Text(verbatim: title))
    }
}
