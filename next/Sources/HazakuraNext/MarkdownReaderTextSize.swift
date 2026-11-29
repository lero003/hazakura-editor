import SwiftUI

/// A reader-only typography preset. The standard preset leaves the existing semantic fonts intact.
enum MarkdownReaderTextSize: CaseIterable, Hashable {
    case standard, large

    var bodyFont: Font { self == .standard ? .body : .system(size: 20) }
    var calloutFont: Font { self == .standard ? .callout : .system(size: 18) }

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
            return .system(size: size, weight: .semibold)
        }
        return switch level {
        case 1: .largeTitle.weight(.semibold)
        case 2: .title.weight(.semibold)
        case 3: .title2.weight(.semibold)
        case 4: .title3.weight(.semibold)
        default: .headline
        }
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
