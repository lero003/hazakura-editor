import SwiftUI

struct WorkspaceTextSizeControl: View {
    @Binding var editor: Double
    @Binding var preview: Double
    @Binding var workspace: Double
    let language: WorkspaceMenuLanguage

    @State private var isPresented = false

    static let range = 10.0...36.0

    static func clamped(_ value: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    var body: some View {
        let title = language.title("文字サイズ", "Text Size", "もじさいず")
        HazakuraIconButton(systemImage: "textformat.size", label: title, isOn: isPresented) {
            isPresented.toggle()
        }
        .popover(isPresented: $isPresented) {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.headline)
                sizeRow(language.title("本文", "Editor", "ほんぶん"), points: $editor)
                sizeRow(language.title("プレビュー", "Preview", "ぷれびゅー"), points: $preview)
                sizeRow(language.title("ワークスペース", "Workspace", "わーくすぺーす"), points: $workspace)
                Button(language.title("すべて標準に戻す", "Restore Defaults", "すべてひょうじゅんにもどす")) {
                    editor = 14
                    preview = 15
                    workspace = 13
                }
                .controlSize(.small)
            }
            .padding(16)
            .frame(width: 264)
        }
    }

    private func sizeRow(_ label: String, points: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                Spacer()
                Text(verbatim: "\(Int(Self.clamped(points.wrappedValue))) pt")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: points, in: Self.range, step: 1) { Text(label) }
                .labelsHidden()
        }
    }
}
