import HazakuraNextCore
import JavaScriptCore
import SwiftUI

enum OKFAction: CaseIterable {
    case review, minimal, book
    func title(_ language: WorkspaceMenuLanguage) -> String {
        switch self {
        case .review: language.title("知識フォルダを点検…", "Review Knowledge Folder…", "ちしきふぉるだをてんけん…")
        case .minimal: language.title("最小のひな形を作成…", "Create Minimal Starter…", "ちいさなひながたをつくる…")
        case .book: language.title("章立てのひな形を作成…", "Create Book-like Starter…", "しょうだてのひながたをつくる…")
        }
    }
}

struct OKFRequest: Identifiable {
    let id = UUID()
    let action: OKFAction
    let catalogs: [SelectedFolderCatalog]
    let root: SelectedOpenAccess
    let parent: URL
    let language: WorkspaceMenuLanguage
}

enum OKFEngine {
    /// Only the app's build-time script is evaluated. Manuscripts cross the bridge as data.
    private static func call(_ method: String, arguments: [Any], resource: URL?) throws -> String {
        guard let resource, let context = JSContext() else { throw CocoaError(.fileNoSuchFile) }
        context.evaluateScript(try String(contentsOf: resource, encoding: .utf8))
        guard context.exception == nil, let model = context.objectForKeyedSubscript("HazakuraOKF"),
              let value = model.invokeMethod(method, withArguments: arguments), context.exception == nil,
              value.isString, let text = value.toString() else { throw CocoaError(.fileReadCorruptFile) }
        return text
    }

    @concurrent static func review(_ catalogs: [SelectedFolderCatalog], root: URL, language: WorkspaceMenuLanguage,
                                   resource: URL? = Bundle.main.url(forResource: "OKF", withExtension: "js")) async throws -> String {
        let discovery = try OKFDiscovery.scan(catalogs, rootURL: root)
        let data = try JSONEncoder().encode(discovery)
        var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        object["truncated"] = discovery.truncated
        try Task.checkCancellation()
        return try call("review", arguments: [object, language.rawValue], resource: resource)
    }

    @concurrent static func create(_ action: OKFAction, catalogs: [SelectedFolderCatalog], root: URL, parent: URL,
                                   resource: URL? = Bundle.main.url(forResource: "OKF", withExtension: "js")) async throws -> URL {
        guard action != .review else { throw POSIXError(.EINVAL) }
        let json = try call("scaffold", arguments: [action == .minimal ? "minimal" : "book-like"], resource: resource)
        return try JSONDecoder().decode(OKFTemplate.self, from: Data(json.utf8)).create(catalogs, rootURL: root, parentURL: parent)
    }
}

struct OKFWorkspaceView: View {
    let request: OKFRequest
    let close: () -> Void
    let open: (URL) -> Void
    @State private var started = false
    @State private var output: String?
    @State private var created: URL?
    private var language: WorkspaceMenuLanguage { request.language }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("OKF v0.2").font(.headline)
            Text(verbatim: request.parent.lastPathComponent).font(.title2)
            if let output {
                ScrollView { Text(verbatim: output).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            } else if started || request.action == .review {
                ProgressView()
            } else {
                let folder = request.action == .minimal ? "知識フォルダ" : "OKF互換の本"
                Text(language.title("ここに「\(folder)」フォルダとMarkdown原稿を作成します。同名の項目があるときは作成を中止します。",
                                    "Create “\(folder)” and its Markdown files here. An existing folder or file with that name is preserved.",
                                    "ここに「\(folder)」とMarkdownげんこうをつくります。おなじなまえがあるときはつくりません。"))
            }
            Spacer()
            HStack {
                Spacer()
                Button(language.title("閉じる", "Close", "とじる"), action: close)
                    .keyboardShortcut(.cancelAction)
                    .disabled(started && request.action != .review && output == nil)
                if let created {
                    Button(language.title("index.mdを開く", "Open index.md", "index.mdをひらく")) { open(created) }
                } else if request.action != .review && !started {
                    Button(language.title("作成", "Create", "つくる")) { started = true }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22).frame(width: 570, height: 380)
        .task(id: started) {
            guard request.action == .review || started else { return }
            do {
                if request.action == .review {
                    output = try await OKFEngine.review(request.catalogs, root: request.root.url, language: language)
                } else {
                    created = try await OKFEngine.create(request.action, catalogs: request.catalogs, root: request.root.url, parent: request.parent)
                    output = language.title("ひな形を作成しました。", "Starter created.", "ひながたをつくりました。")
                }
            } catch is CancellationError { return }
            catch {
                output = (error as? POSIXError)?.code == .EEXIST
                    ? language.title("同名の項目があります。", "An item with that name already exists.", "おなじなまえがあります。")
                    : language.title("処理できませんでした。フォルダを確認し、もう一度お試しください。", "Check the folder and try again.", "ふぉるだをたしかめて、もういちどためしてください。")
            }
        }
    }
}
