import HazakuraNextCore
import SwiftUI

struct SourceHeadingJumpView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.SourceNavigationRequest
    @State private var result: WorkspaceSession.SourceHeadings?
    @State private var selectedID: Int?
    @State private var pendingInitialScrollID: Int?
    @State private var loading = true
    @State private var rejected = false
    @FocusState private var isListFocused: Bool

    private var language: WorkspaceMenuLanguage { session.savedMenuLanguage }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(language.title("原文の見出しへ移動", "Go to Source Heading", "げんぶんのみだしへいどう"))
                .font(.headline)
            Text(verbatim: request.title).lineLimit(1).foregroundStyle(.secondary)
            switch result {
            case .available(let headings) where !headings.isEmpty:
                headingList(headings)
            case .available:
                note(language.title("移動できる見出しがありません。", "No headings to navigate to.", "いどうできるみだしがありません。"))
            case .unavailable(.inputTooLarge):
                note(language.title("128 KiBを超える原稿では「原文の行へ移動…」を使ってください。",
                                    "For drafts larger than 128 KiB, use Go to Source Line….",
                                    "128 KiBをこえるげんこうでは「げんぶんのぎょうへいどう…」をつかってください。"))
            case .unavailable:
                note(language.title("見出しを一覧にできません。「原文の行へ移動…」を使えます。",
                                    "Headings couldn’t be listed. You can still use Go to Source Line….",
                                    "みだしをいちらんにできません。「げんぶんのぎょうへいどう…」をつかえます。"))
            case nil:
                if loading {
                    ProgressView(language.title("見出しを探しています…", "Finding headings…", "みだしをさがしています…"))
                } else {
                    note(language.title("見出しを確認できませんでした。", "Couldn’t verify the headings.", "みだしをかくにんできませんでした。"))
                }
            }
            if rejected {
                note(language.title("原稿の状態を確認できず、移動していません。", "Couldn’t verify the draft. The cursor was not moved.",
                                    "げんこうのじょうたいをかくにんできず、いどうしていません。"))
            }
            HStack {
                Spacer()
                Button(language.title("キャンセル", "Cancel", "きゃんせる")) { session.dismissHeadingJump(request.id) }
                    .keyboardShortcut(.cancelAction)
                if case .available(let headings) = result, !headings.isEmpty {
                    Button(language.title("移動", "Go", "いどう")) {
                        if let selectedID { move(to: selectedID) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedID == nil)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        .task(id: request.id) {
            let headings = await session.loadSourceHeadings(request.id)
            guard !Task.isCancelled, session.headingJumpRequest?.id == request.id else { return }
            if case .available(let items) = headings {
                let initialID = session.initialSourceHeadingID(request.id)
                selectedID = initialID ?? items.first?.id
                pendingInitialScrollID = initialID
            }
            result = headings
            loading = false
        }
    }

    private func headingList(_ headings: [WorkspaceSession.SourceHeading]) -> some View {
        ScrollViewReader { proxy in
            List(headings, selection: $selectedID) { heading in
                let rowLabel = language.title("\(heading.line)行目、見出しレベル\(heading.level)：\(heading.title)",
                                              "Line \(heading.line), heading level \(heading.level): \(heading.title)",
                                              "\(heading.line)ぎょうめ、みだしれべる\(heading.level)：\(heading.title)")
                HStack(spacing: 8) {
                    Text(verbatim: String(heading.line)).monospacedDigit().foregroundStyle(.secondary)
                    Text(verbatim: heading.title).lineLimit(1).padding(.leading, CGFloat(heading.level - 1) * 8)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: rowLabel))
                .id(heading.id)
                .tag(heading.id)
            }
            .contextMenu(forSelectionType: Int.self) { _ in } primaryAction: { ids in
                if let id = ids.first { move(to: id) }
            }
            .listStyle(.plain)
            .focused($isListFocused)
            .onAppear {
                isListFocused = true
                if let initialID = pendingInitialScrollID {
                    pendingInitialScrollID = nil
                    proxy.scrollTo(initialID)
                }
            }
        }
        .frame(height: 220)
    }

    private func note(_ message: String) -> some View {
        Text(verbatim: message).font(.callout).foregroundStyle(.secondary)
    }

    private func move(to id: Int) {
        rejected = !session.confirmHeadingJump(request.id, headingID: id)
    }
}
