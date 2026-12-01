import SwiftUI

/// A reader-only typography preset. The standard preset leaves the existing semantic fonts intact.
enum MarkdownReaderTextSize: CaseIterable, Hashable {
    case standard, large

    var bodyFont: Font { self == .standard ? .system(size: 15, design: .serif) : .system(size: 20, design: .serif) }
    var calloutFont: Font { self == .standard ? .system(size: 12.5) : .system(size: 18) }
    var codeFont: Font { self == .standard ? .system(size: 12.5, design: .monospaced) : .system(size: 17, design: .monospaced) }

    func title(in language: WorkspaceMenuLanguage) -> String {
        switch self {
        case .standard: language.title("標準", "Standard", "ふつう")
        case .large: language.title("大きめ", "Large", "おおきめ")
        }
    }

    func headingFont(level: Int) -> Font {
        if self == .large {
            let size: CGFloat = switch level {
            case 1: 34
            case 2: 29
            case 3: 26
            case 4: 23
            default: 21
            }
            return .system(size: size, weight: .semibold, design: .serif)
        }
        let size: CGFloat = switch level {
        case 1: 27
        case 2: 22
        case 3: 17
        case 4: 15.5
        default: 14.5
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
