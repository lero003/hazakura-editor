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
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField(language.title("操作名で検索", "Find a Command", "そうさめいでさがす"), text: $query)
                    .textFieldStyle(.plain).focused($focused)
                    .onChange(of: query) { selectedID = nil }
                    .onSubmit { if let selection, !hasMarkedText { choose(selection.item) } }
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        guard !hasMarkedText, press.modifiers.isEmpty, !rows.isEmpty else { return .ignored }
                        let current = rows.firstIndex(where: { $0.id == selection?.id }) ?? 0
                        selectedID = rows[min(rows.count - 1, max(0, current + (press.key == .upArrow ? -1 : 1)))].id
                        return .handled
                    }
                Button { choose(nil) } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .accessibilityLabel(language.title("閉じる", "Close", "とじる"))
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    if rows.isEmpty { Text(language.title("一致する操作はありません", "No matching commands", "あてはまるそうさがありません")).foregroundStyle(.secondary) }
                    LazyVStack(spacing: 1) {
                        ForEach(rows) { command in
                            Button { choose(command.item) } label: {
                                HStack {
                                    Text(command.item.title)
                                    Spacer()
                                    Text(command.shortcut.isEmpty ? command.section : command.shortcut).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(selection?.id == command.id ? Color.accentColor.opacity(0.13) : .clear, in: .rect(cornerRadius: 5))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain).id(command.id)
                            .accessibilityAddTraits(selection?.id == command.id ? .isSelected : [])
                        }
                    }
                }
                .onChange(of: selection?.id) { if let selection { proxy.scrollTo(selection.id) } }
            }
        }
        .padding(14).frame(width: 490, height: 315)
        .defaultFocus($focused, true)
        .onExitCommand { if !hasMarkedText { choose(nil) } }
    }

    private var hasMarkedText: Bool { (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true }
}
