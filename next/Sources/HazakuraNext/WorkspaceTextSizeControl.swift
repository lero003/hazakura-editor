import SwiftUI

struct WorkspaceTextSizeControl: View {
    let title: String
    @Binding var points: Double
    let defaultSize: Double
    let language: WorkspaceMenuLanguage
    @Environment(\.hazakuraTheme) private var theme

    @State private var isPresented = false

    static let range = 10.0...36.0

    static func clamped(_ value: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Label(title, systemImage: "textformat.size")
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 6)
                .frame(minHeight: 26)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.mutedText)
        .help(title)
        .popover(isPresented: $isPresented) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Text(verbatim: "\(Int(Self.clamped(points))) pt").monospacedDigit()
                }
                Slider(value: $points, in: Self.range, step: 1) { Text(title) }
                    .labelsHidden()
                Button(language.title("標準に戻す", "Reset to Default", "ひょうじゅんにもどす")) {
                    points = defaultSize
                }
                .controlSize(.small)
            }
            .padding(14)
            .frame(width: 240)
        }
    }
}
