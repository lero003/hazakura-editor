import SwiftUI

struct WorkspaceTextSizeControl: View {
    @Binding var editor: Double
    @Binding var preview: Double
    @Binding var workspace: Double
    let language: WorkspaceMenuLanguage
    @Environment(\.hazakuraTheme) private var theme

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
                HStack {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.text)
                    Spacer()
                    Button(language.title("標準に戻す", "Reset", "もどす")) {
                        editor = 14
                        preview = 15
                        workspace = 13
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.accent)
                }
                Rectangle().fill(theme.border).frame(height: 1)
                sizeRow(language.title("本文", "Editor", "ほんぶん"), points: $editor)
                sizeRow(language.title("プレビュー", "Preview", "ぷれびゅー"), points: $preview)
                sizeRow(language.title("ワークスペース", "Workspace", "わーくすぺーす"), points: $workspace)
            }
            .padding(16)
            .frame(width: 268)
            .background(theme.surface)
        }
    }

    private func sizeRow(_ label: String, points: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.text)
                Spacer()
                Text(verbatim: "\(Int(Self.clamped(points.wrappedValue))) pt")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(theme.mutedText)
            }
            Slider(value: points, in: Self.range, step: 1) { Text(label) }
                .labelsHidden()
        }
    }
}
