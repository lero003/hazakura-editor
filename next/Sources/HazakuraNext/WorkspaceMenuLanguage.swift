import Foundation

/// An explicit app menu preference, independent of macOS and manuscript languages.
enum WorkspaceMenuLanguage: String, CaseIterable, Sendable {
    case japanese = "ja"
    case english = "en"
    case kana

    /// Look up fixed interface copy only. Manuscripts and filenames never pass through this table.
    func interfaceText(_ key: String, bundle: Bundle = .main) -> String {
        guard self != .japanese,
              let url = bundle.url(forResource: self == .kana ? "ja" : "en", withExtension: "lproj"),
              let localized = Bundle(url: url) else { return key }
        return localized.localizedString(forKey: key, value: key, table: self == .kana ? "Kana" : "Localizable")
    }

    var optionTitle: String { title("日本語", "English", "かな") }
    var fileMenu: String { title("ファイル", "File", "ふぁいる") }
    var openFile: String { title("読み取り専用で開く…", "Open Read-Only…", "よみとりせんようでひらく…") }
    var openWithEncoding: String { title("文字コードを指定して開く", "Open with Encoding", "もじこーどをえらんでひらく") }
    var quickOpenTitle: String { title("名前で原稿を探す…", "Open Manuscript by Name…", "なまえでげんこうをさがす…") }
    var workspaceSourceSearchHeading: String {
        title("ワークスペースの本文を検索", "Find in Workspace", "わーくすぺーすのほんぶんをさがす")
    }
    var workspaceSourceSearchTitle: String { workspaceSourceSearchHeading + "…" }
    var checkOriginalDisk: String { title("原本の変更を確認", "Check Original for Changes", "げんぽんのへんこうをかくにん") }
    var compareOriginal: String { title("原本の版を比較…", "Compare Original Versions…", "もとのげんこうとくらべる…") }
    var compareWithTab: String { title("別のタブと比較", "Compare with Tab", "べつのたぶとくらべる") }
    var restoreDraftsTitle: String { title("未保存の原稿を復元…", "Restore Unsaved Drafts…", "みほぞんのげんこうをふくげん…") }
    var restoreDraftsHelp: String { title("復旧用に退避した本文を確認して別のタブで開く", "Recover a saved draft in a separate tab", "ふっきゅうようのぶんをべつのたぶでひらく") }
    var saveAsTitle: String { title("別名で保存…", "Save As…", "べつめいでほぞん…") }
    var originalComparisonHeading: String { title("原本との比較", "Original Comparison", "くらべたけっか") }

    func recentWorkspaceTitle(name: String?) -> String {
        if let name, !name.isEmpty {
            return title("「\(name)」を再開", "Reopen “\(name)”", "「\(name)」をさいかい")
        }
        return title("前回のワークスペースを再開", "Reopen Last Workspace", "ぜんかいのわーくすぺーすをさいかい")
    }

    func folderLabel(for name: String?) -> String {
        name ?? title("選択したフォルダ", "Selected folder", "えらんだふぉるだ")
    }

    func title(_ japanese: String, _ english: String, _ kana: String) -> String {
        switch self {
        case .japanese: japanese
        case .english: english
        case .kana: kana
        }
    }
}
