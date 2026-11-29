import HazakuraNextCore

extension WorkspaceMenuLanguage {
    func bookRenderFailure(_ failure: MarkdownBookPreview.Failure, tabNumber: Int?) -> String {
        switch failure {
        case .invalidSelection:
            title("2件以上の原稿を選び直してください。", "Select at least two manuscripts again.",
                  "2けんいじょうのげんこうをえらびなおしてください。")
        case .tooLarge:
            title("選んだ原稿の合計が256 KiBを超えています。対象を減らしてください。",
                  "The selected manuscripts exceed 256 KiB in total. Select fewer manuscripts.",
                  "えらんだげんこうのごうけいが256 KiBをこえています。げんこうをへらしてください。")
        case .unavailable(_, let reason):
            unavailableBookChapter(reason, tabNumber: tabNumber)
        }
    }

    private func unavailableBookChapter(_ reason: MarkdownPreview.Limit, tabNumber: Int?) -> String {
        let subject = tabNumber.map { title("タブ \($0)", "tab \($0)", "たぶ \($0)") }
            ?? title("選んだ原稿", "the selected manuscript", "えらんだげんこう")
        let introduction = title("\(subject)を表示できません。", "Could not display \(subject). ",
                                 "\(subject)をひょうじできません。")
        let detail = switch reason {
        case .inputTooLarge:
            title("本文が1件あたりの上限（128 KiB）を超えています。", "This manuscript exceeds the 128 KiB limit.",
                  "ほんぶんが1けんあたりのじょうげん（128 KiB）をこえています。")
        case .tooManyBlocks, .tooComplex:
            title("本文の構造が表示の上限を超えています。", "The manuscript’s structure exceeds the display limit.",
                  "ほんぶんのこうぞうがひょうじのじょうげんをこえています。")
        case .parseFailed:
            title("Markdownを読み取れませんでした。", "The Markdown could not be read.",
                  "Markdownをよみとれませんでした。")
        }
        return introduction + detail + title(" 元の原稿は変わりません。", " The original manuscripts were not changed.",
                                             " もとのげんこうはかわりません。")
    }
}
