import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

struct DraftRecoveryViewTests {
    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func localizesOnlyRecoveryPlaceholders(_ language: WorkspaceMenuLanguage) {
        let draft = RecoveryDraft(id: UUID(), revision: 1, source: "  原稿か\u{3099}  \r\n本文🌸")
        let blankTitle = RecoveryDraft(id: UUID(), revision: 1, source: " \r\n本文")
        let empty = RecoveryDraft(id: UUID(), revision: 1, source: "")
        let (expectedTitle, expectedExcerpt) = switch language {
        case .japanese: ("原稿", "（空の原稿）")
        case .english: ("Draft", "(Empty draft)")
        case .kana: ("げんこう", "（からのげんこう）")
        }

        #expect(DraftRecoveryPresentation.label(for: blankTitle, language: language) ==
                "\(expectedTitle) · \(blankTitle.id.uuidString.prefix(8))")
        #expect(DraftRecoveryPresentation.excerpt(for: empty, language: language) == expectedExcerpt)
        let label = DraftRecoveryPresentation.label(for: draft, language: language)
        #expect(label.utf8.elementsEqual("原稿か\u{3099} · \(draft.id.uuidString.prefix(8))".utf8))
        #expect(DraftRecoveryPresentation.excerpt(for: draft, language: language).utf8.elementsEqual(draft.source.utf8))
    }

    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func fullTabNoticeNamesTheAvailableFullTextAction(_ language: WorkspaceMenuLanguage) {
        let notice = DraftRecoveryPresentation.fullTabNotice(language: language)
        #expect(notice.contains(String(ScratchTabs.limit)))
        #expect(notice.contains(DraftRecoveryPresentation.saveFullTextAction(language: language)))
    }

    @MainActor
    @Test(arguments: WorkspaceMenuLanguage.allCases,
          [EditorSourceAdmission.Rejection.paragraphTooLong, .tooManyLines])
    func editorLimitNoticeNamesTheAvailableFullTextAction(
        _ language: WorkspaceMenuLanguage, _ rejection: EditorSourceAdmission.Rejection
    ) {
        let notice = DraftRecoveryPresentation.editorLimitNotice(rejection, language: language)
        #expect(notice.hasPrefix(WorkspaceSession.editorAdmissionNotice(rejection, language: language)))
        let action = DraftRecoveryPresentation.saveFullTextAction(language: language)
        switch language {
        case .japanese: #expect(action == "全文を保存…")
        case .english: #expect(action == "Save Full Text…")
        case .kana: #expect(action == "ぜんぶんをほぞん…")
        }
        #expect(notice.contains(action))
    }
}
