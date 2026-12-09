import AppKit
import SwiftUI

/// All help text ships in the executable, including when used offline.
enum EditorHelpTopic: String, CaseIterable, Identifiable {
    case guide, shortcuts, books, privacy, localData, acknowledgements, diagnostics, about
    var id: Self { self }

    func title(_ language: WorkspaceMenuLanguage) -> String {
        switch self {
        case .guide: language.title("使い方", "Getting Started", "つかいかた")
        case .shortcuts: language.title("キーボードショートカット", "Keyboard Shortcuts", "きーぼーどそうさ")
        case .books: language.title("本と原稿フォルダ", "Books and Manuscript Folders", "ほんとげんこうふぉるだ")
        case .privacy: language.title("プライバシーポリシー", "Privacy Policy", "ぷらいばしーぽりしー")
        case .localData: language.title("端末に保存するデータ", "Local Data Disclosure", "たんまつにほぞんするでーた")
        case .acknowledgements: language.title("ライセンスと謝辞", "Licenses and Acknowledgements", "らいせんすとしゃじ")
        case .diagnostics: language.title("サポート用の診断情報", "Support Diagnostics", "さぽーとようのしんだんじょうほう")
        case .about: language.title("Hazakura Editor について", "About Hazakura Editor", "Hazakura Editor について")
        }
    }

    var symbol: String {
        switch self {
        case .guide: "questionmark.circle"
        case .shortcuts: "keyboard"
        case .books: "book"
        case .privacy: "hand.raised"
        case .localData: "internaldrive"
        case .acknowledgements: "doc.text"
        case .diagnostics: "stethoscope"
        case .about: "info.circle"
        }
    }

    func paragraphs(english: Bool, isDirectRelease: Bool = false) -> [String] {
        if isDirectRelease {
            switch self {
            case .about:
                return english ? ["Hazakura Editor for GitHub is a Markdown editor by Hazakura Lab. Write plain text and read your manuscripts as a book."] :
                    ["Hazakura EditorのGitHub版です。Markdownやプレーンテキストで書き、原稿を本として読み返せます。"]
            case .privacy:
                return english ? [
                    "Hazakura Lab does not collect manuscripts, paths, analytics or crash reports. The app handles your manuscripts, drafts and version history on this Mac.",
                    "The app does not load HTTPS images. Only when you explicitly choose Check for Updates does the app send a single HTTPS request to api.github.com to read public release metadata; update and support pages open in your browser. Downloads from GitHub and files you choose from synced folders are subject to those services’ own policies."
                ] : [
                    "葉桜ラボは原稿、ファイルのパス、利用状況、クラッシュレポートを収集しません。原稿、下書き、保存版履歴はこのMacで扱います。",
                    "アプリはHTTPS画像を取得しません。利用者が「アップデートを確認」を明示的に選んだときだけ api.github.com に公開リリース情報を1回照会します。ダウンロードやサポートへのリンクはブラウザで開きます。GitHubからのダウンロードと同期フォルダ内のファイルには、各サービスのポリシーが適用されます。"
                ]
            case .localData:
                return english ? [
                    "The GitHub edition stores preferences, workspace bookmarks, recovery drafts and version history in its own app container. To continue a draft from an older app, save it there as a file and open it here.",
                    "Use File → Restore Unsaved Drafts to review and open a recovery draft. Use Saved Version History to compare and manage saved versions. Recovery text and history are stored locally without app-level encryption."
                ] : [
                    "GitHub版は、設定、ワークスペースのブックマーク、復旧用の下書き、保存版履歴を専用のアプリコンテナに保管します。旧版の下書きは旧版でファイルに保存してから、このアプリで開いてください。",
                    "下書きは「ファイル」→「未保存の原稿を復元…」で確認して開けます。保存版は「保存版履歴」で比較・管理できます。復旧用の本文と履歴には、アプリ独自の暗号化を施していません。"
                ]
            default: break
            }
        }
        return switch self {
        case .guide:
            english ? [
                "Choose Open to edit Markdown or text, or view a PNG, JPEG, GIF, or WebP image. Animated images show their first frame. Choose a workspace folder to browse its files in the left pane. Click × on a tab to close that manuscript.",
                "Use Preview to read beside your source, or the book button to read one page at a time. Escape returns to editing. The text-size button above the panes adjusts each surface independently.",
                "Save writes to the original after checking its identity and version. If the original changed, compare it or save a separate copy. Saved Version History lets you compare a recorded version before restoring it."
            ] : [
                "「開く」からMarkdownやテキストを編集したり、PNG・JPEG・GIF・WebPを表示したりできます。アニメーション画像は先頭の1コマを表示します。フォルダを選ぶと、左ペインから中の原稿を開けます。タブの×でその原稿を閉じます。",
                "「プレビュー併記」で本文と仕上がりを並べます。本のボタンを押すとページで読めます。Escで編集に戻ります。ペインの上の文字サイズボタンで、本文・プレビュー・一覧の文字を個別に調整できます。",
                "「保存」は原本とその版を確認して書き込みます。原本が外部で変わったときは、差分を確認するか別名で保存してください。「保存版履歴」では過去の本文と見比べてから編集に戻せます。"
            ]
        case .shortcuts:
            english ? ["⌘O   Open a manuscript     ⇧⌘O   Open a workspace folder", "⌘T   New tab     ⌘W   Close the current tab", "⌘S   Save     ⇧⌘S   Save As", "⌘F   Find in the manuscript     ⇧⌘F   Find in the workspace", "⌘P   Find a manuscript by name     ⇧⌘P   Find a command", "⌘,   Settings     Esc   Return from reading"] :
                ["⌘O　原稿を開く　　 ⇧⌘O　フォルダを開く", "⌘T　新規タブ　　 ⌘W　現在のタブを閉じる", "⌘S　保存　　 ⇧⌘S　別名で保存", "⌘F　原稿内を検索　　 ⇧⌘F　ワークスペースを検索", "⌘P　原稿を名前で探す　　 ⇧⌘P　コマンドを検索", "⌘,　設定　　 Esc　読書から編集に戻る"]
        case .books:
            english ? [
                "Open the chapters you want to read. In View, choose Read Open Manuscripts Together. Review the order in the book window, then turn the pages or choose a chapter.",
                "A workspace folder lists files. Book composition records a reading order independently of their names and locations. Changing the order does not rename, move or rewrite the chapters.",
                "Export a composed book as PDF or EPUB from the book window. To export the current manuscript alone, use Export in the editor."
            ] : [
                "読みたい章の原稿を開き、「表示」から「開いている原稿を続けて読む」を選びます。本の画面で順番を確認し、ページ送りや章移動で読み進めます。",
                "ワークスペースにはフォルダ内のファイルが並びます。本の章順は別に記録されるため、並べ替えてもファイル名や本文は変わりません。",
                "複数の章をまとめたPDF・EPUBは本の画面から、今開いている1原稿は編集画面の「書き出す」から書き出せます。"
            ]
        case .privacy:
            english ? [
                "Hazakura Lab does not collect manuscripts, file paths or usage analytics. Hazakura Editor has no analytics service, advertising tracker or third-party crash reporter.",
                "Manuscripts, recovery drafts and version history are processed on this Mac. Local Assist uses supported on-device models. You review suggestions before applying them.",
                "Remote images are off by default. If you enable HTTPS images, preview and export may contact the image host, which receives the requested URL and the connection’s IP address. Files you open in a synced folder are subject to that provider’s own settings.",
                "Contact Hazakura Lab at support@hazakura.dev. Share only information you choose. The public privacy policy and support page open in your browser."
            ] : [
                "Hazakura Labは原稿の本文、ファイルのパス、利用状況を収集しません。アプリに広告トラッカー、利用解析サービス、第三者のクラッシュ収集サービスはありません。",
                "原稿、復旧用の下書き、保存版履歴はこのMacで扱います。推敲には対応する端末内モデルを使い、候補を本文に採用するかは利用者が決めます。",
                "HTTPS画像は初期状態でオフです。オンにするとプレビューや書き出し時に画像の配信元へ接続し、画像URLと接続元のIPアドレスが伝わります。同期フォルダの原稿には、利用中のクラウドサービスの設定が適用されます。",
                "お問い合わせは support@hazakura.dev で受け付けています。共有する情報はご自身でお選びください。公開ポリシーとサポートページはブラウザで開きます。"
            ]
        case .localData:
            english ? [
                "Selecting a file or folder grants access through macOS. Editing changes the draft. Save commits it to disk. After an interruption, choose File → Restore Unsaved Drafts to check the saved text and reopen it in a new tab.",
                "If you enable automatic backups, changes to the active original-backed manuscript are recorded locally every 30 seconds, up to 30 versions per manuscript within the shared storage limit. Use Saved Version History to compare and restore.",
                "Appearance, reading order and recovery use second-generation storage. Opening a first-generation manuscript works through the file picker. Local settings and recovery records from the older app are not imported.",
                "Workspace PNG and JPEG images can appear in preview. External files and HTTPS images have separate permissions in Settings. Supported images can be embedded when exporting. Copy Full Path and Copy Diagnostics use the macOS clipboard only when you choose them."
            ] : [
                "ファイルやフォルダはmacOSの選択画面で指定します。編集した本文は下書きになり、「保存」で原本に書き込みます。作業が中断したときは「ファイル」→「未保存の原稿を復元…」で退避した本文を確認して別タブに開けます。",
                "自動バックアップをオンにすると、選択中の原本付き原稿の変更を30秒ごとに端末に記録します。保存枠全体の上限の範囲で1原稿につき最大30版です。「保存版履歴」から比較して復元できます。",
                "設定、章順、復旧には第二世代専用の保存領域を使います。第一世代で作成した原稿はファイルの選択画面から開けます。第一世代の設定や復旧記録は引き継ぎません。",
                "ワークスペース内のPNG・JPEGをプレビューできます。外部フォルダとHTTPS画像の許可は「設定」で個別に変更できます。対応する画像は書き出すファイルに同梱できます。フルパスと診断情報は「コピー」を選んだときにクリップボードへ送ります。"
            ]
        case .acknowledgements:
            english ? ["Hazakura Editor is developed by Hazakura Lab. Read the application license and acknowledgements below."] :
                ["Hazakura EditorはHazakura Labが開発しています。アプリのライセンスと、使用している技術の著作権表示を確認できます。"]
        case .diagnostics:
            english ? ["Review the snapshot below before copying it for support. It is generated on this Mac and includes only the build, macOS version and the settings shown. Copying it does not send a report."] :
                ["問い合わせに添える場合は、下の内容を確認してコピーしてください。このMacで生成したビルド情報、macOSの版、表示中の設定だけを含みます。コピーした情報は自動送信されません。"]
        case .about:
            english ? ["Hazakura Editor is a Markdown-first native editor by Hazakura Lab. Write plain text, read it as a book and refine selected passages on supported Macs."] :
                ["Hazakura EditorはHazakura LabのMarkdownエディタです。テキストで書き、本として読み、対応するMacでは選択した文章を端末内で推敲できます。"]
        }
    }
}

struct EditorSupportSnapshot: Encodable {
    let version: String
    let build: String
    let lane: String
    var isDirectRelease: Bool { lane == "direct" }
    let macOS: String
    let wrapsLines: Bool
    let lMode: Bool
    let livePreview: Bool
    let automaticBackups: Bool
    let allowsHTTPSImages: Bool

    init(bundle: Bundle = .main, options: WritingOptions) {
        version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "development"
        switch bundle.bundleIdentifier {
        case HazakuraNextApp.CandidateLane.direct.rawValue: lane = "direct"
        case "dev.hazakura.editor": lane = "store"
        case "dev.hazakura.editor.next.device-qa.dev": lane = "device-qa"
        default: lane = "development"
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        macOS = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        lMode = options.lMode
        wrapsLines = options.wraps
        livePreview = options.livePreview
        automaticBackups = options.automaticBackups
        allowsHTTPSImages = options.allowHTTPSImages
    }

    var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? "{}"
    }
}

struct EditorHelpView: View {
    let topic: EditorHelpTopic
    let language: WorkspaceMenuLanguage
    let snapshot: EditorSupportSnapshot
    @State private var copied = false
    @State private var showsUpdateCheck = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(topic.title(language)).font(.title.bold()).accessibilityAddTraits(.isHeader)
                ForEach(topic.paragraphs(english: language == .english, isDirectRelease: snapshot.isDirectRelease), id: \.self) {
                    Text($0).textSelection(.enabled)
                }
                if topic == .diagnostics {
                    Text(verbatim: snapshot.json).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(snapshot.json, forType: .string)
                    } label: {
                        Label(copied ? language.title("コピーしました", "Copied", "こぴーしました") : language.title("コピー", "Copy", "こぴー"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                }
                if topic == .acknowledgements {
                    ForEach(["LICENSE", "THIRD_PARTY_NOTICES.md", "CoreAI-Notices.txt"], id: \.self) { name in
                        if let url = Bundle.main.url(forResource: name, withExtension: nil) {
                            DisclosureGroup(noticeTitle(name)) {
                                BundledNotice(url: url)
                            }
                        }
                    }
                }
                if topic == .about {
                    Text(verbatim: "\(snapshot.version) (\(snapshot.build))").foregroundStyle(.secondary)
                    if snapshot.isDirectRelease || snapshot.lane == "development" {
                        HStack(spacing: 12) {
                            Button(language.title("アップデートを確認…", "Check for Updates…", "あっぷでーとをかくにん…")) {
                                showsUpdateCheck = true
                            }
                            .buttonStyle(.borderedProminent)
                            .sheet(isPresented: $showsUpdateCheck) {
                                UpdateCheckSheet(language: language) {
                                    showsUpdateCheck = false
                                }
                            }
                            Link(language.title("GitHub Releases", "GitHub Releases", "GitHub Releases"),
                                 destination: URL(string: "https://github.com/lero003/hazakura-editor/releases")!)
                        }
                    }
                }
                if topic == .privacy {
                    Link(language.title("公開プライバシーポリシー", "Public Privacy Policy", "こうかいぽりしー"), destination: URL(string: "https://hazakura.dev/hazakura-editor/privacy/")!)
                }
                if [.about, .privacy, .diagnostics].contains(topic) {
                    Link(language.title("サポート", "Support", "さぽーと"), destination: URL(string: "https://hazakura.dev/hazakura-editor/support/")!)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .frame(minWidth: 330, minHeight: 300)
    }

    private func noticeTitle(_ name: String) -> String {
        switch name {
        case "LICENSE": language.title("Hazakura Editor のライセンス", "Hazakura Editor License", "はざくらえでぃたのらいせんす")
        case "CoreAI-Notices.txt": language.title("Core AI とモデルのライセンス", "Core AI and Model Licenses", "Core AI ともでるのらいせんす")
        default: language.title("使用している技術と謝辞", "Technologies and Acknowledgements", "つかっているぎじゅつとしゃじ")
        }
    }
}

private struct BundledNotice: View {
    let url: URL
    @State private var text = ""

    var body: some View {
        Text(verbatim: text).font(.callout).textSelection(.enabled)
            .task(id: url) { text = (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    }
}

struct EditorHelpBrowser: View {
    @State var topic: EditorHelpTopic
    let language: WorkspaceMenuLanguage
    let session: WorkspaceSession?

    var body: some View {
        HSplitView {
            List(EditorHelpTopic.allCases, selection: $topic) { item in
                Label(item.title(language), systemImage: item.symbol).tag(item)
            }
            .listStyle(.sidebar).frame(minWidth: 175, idealWidth: 190, maxWidth: 240)
            .accessibilityLabel(language.title("ヘルプの目次", "Help Topics", "へるぷのもくじ"))
            EditorHelpView(topic: topic, language: language, snapshot: EditorSupportSnapshot(options: session?.writingOptions ?? .init()))
                .id(topic)
        }
    }
}
