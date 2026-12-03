import SwiftUI

struct WorkspaceTextSizeControl: View {
    let title: String
    @Binding var points: Double
    let defaultSize: Double
    let language: WorkspaceMenuLanguage
    @Environment(\.hazakuraTheme) private var theme

    static let range = 10.0...36.0

    static func clamped(_ value: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .lineLimit(1)
                .font(.system(size: 11.5, weight: .medium))
            Slider(value: $points, in: Self.range, step: 1) { Text(title) }
                .labelsHidden()
                .controlSize(.small)
                .frame(minWidth: 48, idealWidth: 88, maxWidth: 96)
                .help(title)
            Button {
                points = defaultSize
            } label: {
                Text(verbatim: "\(Int(Self.clamped(points))) pt")
                    .monospacedDigit()
                    .font(.caption)
                    .fixedSize()
                    .frame(minHeight: 24)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(language.title("標準に戻す", "Reset to Default", "ひょうじゅんにもどす"))
            .accessibilityLabel(language.title("\(title)を標準に戻す", "Reset \(title)", "\(title)をひょうじゅんにもどす"))
        }
        .foregroundStyle(theme.mutedText)
    }
}
