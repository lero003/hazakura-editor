import SwiftUI

/// A reader-only typography preset. The standard preset leaves the existing semantic fonts intact.
enum MarkdownReaderTextSize: CaseIterable, Hashable {
    case standard, large

    var title: LocalizedStringKey { self == .standard ? "標準" : "大きめ" }
    var bodyFont: Font { self == .standard ? .body : .system(size: 20) }
    var calloutFont: Font { self == .standard ? .callout : .system(size: 18) }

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
    var title: LocalizedStringKey = "本文の文字サイズ"
    @Binding var selection: MarkdownReaderTextSize

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(MarkdownReaderTextSize.allCases, id: \.self) { size in
                Text(size.title).tag(size)
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
    }
}
