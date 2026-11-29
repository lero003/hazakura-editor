import SwiftUI

struct AppearanceSettingsView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.AppearanceSettingsRequest
    @State private var choice: WorkspaceSession.Appearance
    @State private var readerTextSize: MarkdownReaderTextSize
    @State private var hiddenSidePanes: Set<WorkspaceSession.SidePane>
    @State private var saveRejected = false

    init(session: WorkspaceSession, request: WorkspaceSession.AppearanceSettingsRequest) {
        self.session = session
        self.request = request
        _choice = State(initialValue: request.initialChoice)
        _readerTextSize = State(initialValue: request.initialReaderTextSize)
        _hiddenSidePanes = State(initialValue: request.initialHiddenSidePanes)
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
            HStack {
                Spacer()
                Button("キャンセル") { session.dismissAppearanceSettings(request.id) }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    saveRejected = !session.confirmAppearanceSettings(
                        request.id, choice: choice, readerTextSize: readerTextSize, hiddenSidePanes: hiddenSidePanes
                    )
                }
                .keyboardShortcut(.defaultAction)
                .disabled(session.tabs.isComposing)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
