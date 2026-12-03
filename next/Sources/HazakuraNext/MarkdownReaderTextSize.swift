import SwiftUI

/// The two presets offered by the standalone Reader.
enum MarkdownReaderTextSize: CaseIterable, Hashable {
    case standard, large

    func title(in language: WorkspaceMenuLanguage) -> String {
        switch self {
        case .standard: language.title("標準", "Standard", "ふつう")
        case .large: language.title("大きめ", "Large", "おおきめ")
        }
    }
}

struct MarkdownBlockTypography {
    let points: CGFloat

    // Preserve both Reader presets and proportionally scale smaller and larger pane text.
    private func scaled(_ standard: CGFloat, _ large: CGFloat) -> CGFloat {
        if points <= 15 { return standard * points / 15 }
        if points >= 20 { return large * points / 20 }
        return standard + (large - standard) * (points - 15) / 5
    }

    var bodyFont: Font { .system(size: points, design: .serif) }
    var calloutPoints: CGFloat { scaled(12.5, 18) }
    var calloutFont: Font { .system(size: calloutPoints) }
    var codeFont: Font { .system(size: scaled(12.5, 17), design: .monospaced) }

    func headingFont(level: Int) -> Font {
        let size: CGFloat = switch level {
        case 1: scaled(27, 34)
        case 2: scaled(22, 29)
        case 3: scaled(17, 26)
        case 4: scaled(15.5, 23)
        default: scaled(14.5, 21)
        }
        return .system(size: size, weight: .semibold, design: .serif)
    }
}

struct MarkdownReaderTextSizePicker: View {
    var title: LocalizedStringKey? = nil
    var language: WorkspaceMenuLanguage = .japanese
    @Binding var selection: MarkdownReaderTextSize

    var body: some View {
        Picker(selection: $selection) {
            ForEach(MarkdownReaderTextSize.allCases, id: \.self) { size in
                Text(size.title(in: language)).tag(size)
            }
        } label: {
            title.map { Text($0) } ?? Text(language.title("本文の文字サイズ", "Text Size", "ほんぶんのもじのおおきさ"))
        }
        .pickerStyle(.menu)
        .fixedSize()
    }
}
