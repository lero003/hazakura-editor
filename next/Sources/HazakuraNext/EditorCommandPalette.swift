import AppKit
import SwiftUI

@MainActor struct EditorCommand: Identifiable {
    let item: NSMenuItem
    let section: String
    let id: ObjectIdentifier

    var shortcut: String {
        let key = item.keyEquivalent
        guard !key.isEmpty else { return "" }
        let mods = item.keyEquivalentModifierMask
        let glyph: String
        switch key {
        case "\t", "\u{19}": glyph = "⇥"
        case "\r": glyph = "↩"
        case " ": glyph = "␣"
        default: glyph = key.uppercased()
        }
        return (mods.contains(.control) ? "⌃" : "") + (mods.contains(.option) ? "⌥" : "") +
            (mods.contains(.shift) || (key.lowercased() != key) ? "⇧" : "") +
            (mods.contains(.command) ? "⌘" : "") + glyph
    }

    static func collect(from menu: NSMenu, target: ScratchApplicationDelegate, excluding action: Selector) -> [Self] {
        menu.items.flatMap { item -> [Self] in
            guard !item.isHidden, !item.isSeparatorItem else { return [] }
            if let submenu = item.submenu {
                target.menuNeedsUpdate(submenu)
                return collect(from: submenu, target: target, excluding: action)
            }
            guard item.target === target, let selector = item.action, selector != action,
                  target.validateMenuItem(item) else { return [] }
            return [Self(item: item, section: menu.title, id: ObjectIdentifier(item))]
        }
    }
}

struct EditorCommandPalette: View {
    let commands: [EditorCommand]
    let language: WorkspaceMenuLanguage
    let choose: (NSMenuItem?) -> Void
    @Environment(\.hazakuraTheme) private var theme
    @State private var query = ""
    @State private var selectedID: ObjectIdentifier?
    @FocusState private var focused: Bool

    private var matches: [EditorCommand] {
        let words = query.split(whereSeparator: { $0.isWhitespace })
        return commands.filter { command in
            let label = [command.item.title, command.section, command.shortcut, command.item.toolTip ?? ""].joined(separator: " ")
            return words.allSatisfy { label.localizedCaseInsensitiveContains(String($0)) }
        }
    }

    var body: some View {
        let rows = matches
        let selection = rows.first(where: { $0.id == selectedID }) ?? rows.first
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(focused ? theme.accent : theme.mutedText)
                    .accessibilityHidden(true)
                TextField(language.title("操作名で検索", "Find a Command", "そうさめいでさがす"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(theme.text)
                    .focused($focused)
                    .onChange(of: query) { selectedID = nil }
                    .onSubmit { if let selection, !hasMarkedText { choose(selection.item) } }
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        guard !hasMarkedText, press.modifiers.isEmpty, !rows.isEmpty else { return .ignored }
                        let current = rows.firstIndex(where: { $0.id == selection?.id }) ?? 0
                        selectedID = rows[min(rows.count - 1, max(0, current + (press.key == .upArrow ? -1 : 1)))].id
                        return .handled
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.mutedText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(language.title("検索語を消す", "Clear Search", "けんさくごをけす"))
                }
                Button { choose(nil) } label: {
                    Text(verbatim: "Esc")
                        .font(.system(size: 10.5, weight: .medium).monospaced())
                        .foregroundStyle(theme.mutedText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(theme.navigation, in: .rect(cornerRadius: 4))
                        .overlay {
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(theme.border, lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(language.title("閉じる", "Close", "とじる"))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(theme.surface, in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(focused ? theme.borderStrong : theme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    if rows.isEmpty {
                        Text(language.title("一致する操作はありません", "No matching commands", "あてはまるそうさがありません"))
                            .font(.callout)
                            .foregroundStyle(theme.mutedText)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                    }
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { command in
                            let isSelected = selection?.id == command.id
                            Button { choose(command.item) } label: {
                                HStack(spacing: 10) {
                                    Text(command.item.title)
                                        .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                                        .foregroundStyle(isSelected ? theme.accentStrong : theme.text)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    if !command.section.isEmpty {
                                        Text(command.section)
                                            .font(.system(size: 11))
                                            .foregroundStyle(theme.mutedText)
                                            .lineLimit(1)
                                    }
                                    if !command.shortcut.isEmpty {
                                        Text(command.shortcut)
                                            .font(.system(size: 11, weight: .medium).monospaced())
                                            .foregroundStyle(isSelected ? theme.accentStrong : theme.mutedText)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(isSelected ? theme.paper : theme.navigation, in: .rect(cornerRadius: 4))
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 4)
                                                    .strokeBorder(theme.border, lineWidth: 1)
                                                    .allowsHitTesting(false)
                                            }
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? theme.accentSoft : .clear,
                                    in: .rect(cornerRadius: 6)
                                )
                                .overlay(alignment: .leading) {
                                    if isSelected {
                                        Capsule()
                                            .fill(theme.accent)
                                            .frame(width: 2.5, height: 14)
                                            .padding(.leading, 2)
                                    }
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .id(command.id)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(4)
                }
                .background(theme.surface.opacity(0.6), in: .rect(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(theme.border, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .onChange(of: selection?.id) { if let selection { proxy.scrollTo(selection.id) } }
            }
        }
        .padding(14)
        .frame(width: 510, height: 340)
        .defaultFocus($focused, true)
        .onExitCommand { if !hasMarkedText { choose(nil) } }
    }

    private var hasMarkedText: Bool { (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true }
}
