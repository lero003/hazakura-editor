import AppKit

/// Presentation only. Each caller owns the revalidation and any recovery cleanup.
@MainActor
struct DraftDiscardAlert {
    enum Scope {
        case tab
        case window(count: Int)
        case application(count: Int)
    }

    static func make(scope: Scope, language: WorkspaceMenuLanguage, includesRecovery: Bool,
                     offersSaveAndClose: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let keepEditing = language.title("編集を続ける", "Keep Editing", "へんしゅうをつづける")
        let keepTitle: String
        let discardTitle: String
        switch scope {
        case .tab:
            alert.messageText = language.title("このタブの未保存原稿を破棄しますか？", "Discard the unsaved draft in this tab?", "このたぶのほぞんしていないげんこうをはきしますか？")
            alert.informativeText = includesRecovery
                ? language.title("このタブの未保存原稿と、その復旧記録が削除されます。", "This tab’s unsaved draft and any recovery records for it will be discarded.", "このたぶのほぞんしていないげんこうと、そのふっきゅうきろくがきえます。")
                : language.title("このタブの未保存原稿が削除されます。", "This tab’s unsaved draft will be discarded.", "このたぶのほぞんしていないげんこうがきえます。")
            keepTitle = language.title("キャンセル", "Cancel", "きゃんせる")
            discardTitle = language.title("破棄", "Discard", "はき")
        case .window(let count):
            alert.messageText = countMessage(count, language: language)
            alert.informativeText = includesRecovery
                ? language.title("破棄して閉じると、このウィンドウの未保存原稿とその復旧記録が削除されます。", "If you discard and close, the unsaved drafts in this window and their recovery records will be lost.", "はきしてとじると、このうぃんどうのほぞんしていないげんこうと、そのふっきゅうきろくがきえます。")
                : language.title("破棄して閉じると、このウィンドウの未保存原稿が削除されます。", "If you discard and close, the unsaved drafts in this window will be lost.", "はきしてとじると、このうぃんどうのほぞんしていないげんこうがきえます。")
            keepTitle = keepEditing
            discardTitle = language.title("破棄して閉じる", "Discard and Close", "はきしてとじる")
        case .application(let count):
            alert.messageText = countMessage(count, language: language)
            alert.informativeText = includesRecovery
                ? language.title("破棄して終了すると、開いている未保存原稿とその復旧記録が削除されます。", "If you discard and quit, the open unsaved drafts and their recovery records will be lost.", "はきしておわると、ひらいているほぞんしていないげんこうと、そのふっきゅうきろくがきえます。")
                : language.title("破棄して終了すると、開いている未保存原稿が削除されます。", "If you discard and quit, the open unsaved drafts will be lost.", "はきしておわると、ひらいているほぞんしていないげんこうがきえます。")
            keepTitle = keepEditing
            discardTitle = language.title("破棄して終了", "Discard and Quit", "はきしておわる")
        }
        let keep = alert.addButton(withTitle: keepTitle)
        keep.keyEquivalent = "\u{1B}"
        let discard = alert.addButton(withTitle: discardTitle)
        discard.keyEquivalent = ""
        discard.hasDestructiveAction = true
        if case .tab = scope, offersSaveAndClose {
            alert.messageText = language.title("このタブに未保存の変更があります", "This tab has unsaved changes", "このたぶにほぞんしていないへんこうがあります")
            if includesRecovery {
                alert.informativeText = language.title("破棄すると、未保存の変更と復旧記録は失われます。",
                                                       "Discarding removes the unsaved changes and their recovery records.",
                                                       "はきすると、ほぞんしていないへんこうとふっきゅうきろくがきえます。")
            }
        }
        if offersSaveAndClose {
            switch scope {
            case .tab, .window(count: 1):
                let save = alert.addButton(withTitle: language.title("保存して閉じる", "Save and Close", "ほぞんしてとじる"))
                save.keyEquivalent = ""
            case .application(count: 1):
                let save = alert.addButton(withTitle: language.title("保存して終了", "Save and Quit", "ほぞんしておわる"))
                save.keyEquivalent = ""
            case .window:
                let save = alert.addButton(withTitle: language.title("すべて保存して閉じる", "Save All and Close", "すべてほぞんしてとじる"))
                save.keyEquivalent = ""
            case .application:
                let save = alert.addButton(withTitle: language.title("すべて保存して終了", "Save All and Quit", "すべてほぞんしておわる"))
                save.keyEquivalent = ""
            }
        }
        return alert
    }

    private static func countMessage(_ count: Int, language: WorkspaceMenuLanguage) -> String {
        language.title("未保存の原稿が\(count)件あります", count == 1 ? "1 unsaved draft" : "\(count) unsaved drafts",
                       "ほぞんしていないげんこうが\(count)けんあります")
    }
}
