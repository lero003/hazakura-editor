/// An explicit app menu preference, independent of macOS and manuscript languages.
enum WorkspaceMenuLanguage: String, CaseIterable, Sendable {
    case japanese = "ja"
    case english = "en"
    case kana

    var optionTitle: String { title("日本語", "English", "かな") }
    var fileMenu: String { title("ファイル", "File", "ふぁいる") }
    var openFile: String { title("読み取り専用で開く…", "Open Read-Only…", "よみとりせんようでひらく…") }
    var openWithEncoding: String { title("文字コードを指定して開く", "Open with Encoding", "もじこーどをえらんでひらく") }

    func title(_ japanese: String, _ english: String, _ kana: String) -> String {
        switch self {
        case .japanese: japanese
        case .english: english
        case .kana: kana
        }
    }
}
