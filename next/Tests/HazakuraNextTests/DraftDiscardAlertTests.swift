import AppKit
@testable import HazakuraNext
import Testing

@MainActor
struct DraftDiscardAlertTests {
    @Test(arguments: WorkspaceMenuLanguage.allCases, [false, true])
    func localizedAlertsKeepCancellationSeparateFromDiscard(_ language: WorkspaceMenuLanguage, includesRecovery: Bool) throws {
        let expected: (cancel: String, keepEditing: String, discard: String, close: String, quit: String, recovery: String)
        switch language {
        case .japanese: expected = ("キャンセル", "編集を続ける", "破棄", "破棄して閉じる", "破棄して終了", "復旧記録")
        case .english: expected = ("Cancel", "Keep Editing", "Discard", "Discard and Close", "Discard and Quit", "recovery records")
        case .kana: expected = ("きゃんせる", "へんしゅうをつづける", "はき", "はきしてとじる", "はきしておわる", "ふっきゅうきろく")
        }

        for (scope, keep, discard): (DraftDiscardAlert.Scope, String, String) in [
            (.tab, expected.cancel, expected.discard),
            (.window(count: 2), expected.keepEditing, expected.close),
            (.application(count: 2), expected.keepEditing, expected.quit),
        ] {
            let alert = DraftDiscardAlert.make(scope: scope, language: language, includesRecovery: includesRecovery)
            #expect(alert.alertStyle == .warning)
            #expect(alert.informativeText.contains(expected.recovery) == includesRecovery)
            try #require(alert.buttons.count == 2)
            #expect(alert.buttons.map(\.title) == [keep, discard])
            #expect(alert.buttons[0].keyEquivalent == "\u{1B}")
            #expect(!alert.buttons[0].hasDestructiveAction)
            #expect(alert.buttons[1].keyEquivalent.isEmpty)
            #expect(alert.buttons[1].hasDestructiveAction)
        }
    }

    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func saveAndExitIsExplicitAndDistinguishesOneDraftFromAll(_ language: WorkspaceMenuLanguage) throws {
        let label = language.title("保存して閉じる", "Save and Close", "ほぞんしてとじる")
        let tab = DraftDiscardAlert.make(scope: .tab, language: language, includesRecovery: true, offersSaveAndClose: true)
        try #require(tab.buttons.count == 3)
        #expect(tab.buttons[0].keyEquivalent == "\u{1B}")
        #expect(tab.buttons[1].hasDestructiveAction)
        #expect(tab.buttons[2].title == label)
        #expect(tab.buttons[2].keyEquivalent.isEmpty)
        #expect(!tab.buttons[2].hasDestructiveAction)
        let window = DraftDiscardAlert.make(scope: .window(count: 1), language: language, includesRecovery: true,
                                            offersSaveAndClose: true)
        try #require(window.buttons.count == 3)
        #expect(window.buttons[0].keyEquivalent == "\u{1B}")
        #expect(window.buttons[2].title == label && window.buttons[2].keyEquivalent.isEmpty)
        #expect(!window.buttons[2].hasDestructiveAction)
        let quit = DraftDiscardAlert.make(scope: .application(count: 1), language: language, includesRecovery: true,
                                          offersSaveAndClose: true)
        try #require(quit.buttons.count == 3)
        #expect(quit.buttons[0].keyEquivalent == "\u{1B}")
        #expect(quit.buttons[2].title == language.title("保存して終了", "Save and Quit", "ほぞんしておわる"))
        #expect(quit.buttons[2].keyEquivalent.isEmpty && !quit.buttons[2].hasDestructiveAction)
        for (scope, title): (DraftDiscardAlert.Scope, String) in [
            (.window(count: 2), language.title("すべて保存して閉じる", "Save All and Close", "すべてほぞんしてとじる")),
            (.application(count: 2), language.title("すべて保存して終了", "Save All and Quit", "すべてほぞんしておわる")),
        ] {
            let alert = DraftDiscardAlert.make(scope: scope, language: language, includesRecovery: true, offersSaveAndClose: true)
            try #require(alert.buttons.count == 3)
            #expect(alert.buttons[0].keyEquivalent == "\u{1B}")
            #expect(alert.buttons[2].title == title && alert.buttons[2].keyEquivalent.isEmpty)
            #expect(!alert.buttons[2].hasDestructiveAction)
        }
    }

    @Test(arguments: [1, 2])
    func englishWindowWarningDistinguishesSingularAndPlural(_ count: Int) {
        let alert = DraftDiscardAlert.make(scope: .window(count: count), language: .english, includesRecovery: true)
        #expect(alert.messageText == (count == 1 ? "1 unsaved draft" : "2 unsaved drafts"))
    }
}
