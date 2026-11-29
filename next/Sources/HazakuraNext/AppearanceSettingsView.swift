import SwiftUI

struct AppearanceSettingsView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.AppearanceSettingsRequest
    @State private var choice: WorkspaceSession.Appearance
    @State private var saveRejected = false

    init(session: WorkspaceSession, request: WorkspaceSession.AppearanceSettingsRequest) {
        self.session = session
        self.request = request
        _choice = State(initialValue: request.initialChoice)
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
            Text("外観は第二世代の通常開発版だけに保存します。第一世代の設定や原稿には影響しません。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if saveRejected {
                Label("外観を保存できませんでした。変換を確定するか、設定を開き直してください。", systemImage: "info.circle")
                    .font(.callout)
            }
            HStack {
                Spacer()
                Button("キャンセル") { session.dismissAppearanceSettings(request.id) }
                    .keyboardShortcut(.cancelAction)
                Button("保存") { saveRejected = !session.confirmAppearanceSettings(request.id, choice: choice) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.tabs.isComposing)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
