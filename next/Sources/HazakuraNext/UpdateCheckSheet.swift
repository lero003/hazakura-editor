import AppKit
import HazakuraNextCore
import SwiftUI

private final class UpdateCheckRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if let url = request.url, ReleaseUpdateCheck.isAllowedRedirectURL(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

/// Explicit user-triggered GitHub Releases update checker using a one-shot ephemeral HTTPS session.
@MainActor
struct UpdateCheckSheet: View {
    let language: WorkspaceMenuLanguage
    let close: () -> Void

    private enum CheckState {
        case checking(UUID)
        case outcome(ReleaseUpdateCheck.Outcome)
        case failed(String)
    }

    @State private var state = CheckState.checking(UUID())
    @Environment(\.hazakuraTheme) private var theme

    private var currentVersionString: String {
        let shortVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "5.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let releaseVersion = Bundle.main.object(forInfoDictionaryKey: "HazakuraReleaseVersion") as? String
        let channel = Bundle.main.object(forInfoDictionaryKey: "HazakuraDirectReleaseChannel") as? String
        return ReleaseUpdateCheck.resolveCurrentVersion(
            shortVersion: shortVersion,
            build: build,
            releaseVersion: releaseVersion,
            channel: channel
        )
    }

    private var currentBuildString: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle")
                    .font(.title2)
                    .foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(language.title("アップデートを確認", "Check for Updates", "あっぷでーとをかくにん"))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(language.title(
                        "現在のバージョン：\(currentVersionString) (\(currentBuildString))",
                        "Current version: \(currentVersionString) (\(currentBuildString))",
                        "いまのばーじょん：\(currentVersionString) (\(currentBuildString))"
                    ))
                    .font(.caption)
                    .foregroundStyle(theme.mutedText)
                }
            }

            Divider()

            statusBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Text(language.title(
                "明示的に確認したときのみ api.github.com から公開リリース情報を取得します。原稿や端末情報は送信しません。",
                "Public release metadata is fetched from api.github.com only when you check. No manuscripts or device identifiers are sent.",
                "かくにんしたときだけ api.github.com からこうかいりりーすじょうほうをとります。げんこうやたんまつじょうほうはおくりません。"
            ))
            .font(.caption)
            .foregroundStyle(theme.mutedText)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Link(
                    language.title("GitHub Releases を開く", "Open GitHub Releases", "GitHub Releases をひらく"),
                    destination: ReleaseUpdateCheck.releasesPageURL
                )
                .font(.callout)

                Spacer()

                Button(language.title("再確認", "Check Again", "さいかくにん")) {
                    state = .checking(UUID())
                }
                .disabled(isChecking)

                Button(language.title("閉じる", "Close", "とじる"), action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 340)
        .task(id: checkingToken) {
            guard let token = checkingToken else { return }
            await performCheck(token: token)
        }
    }

    private var checkingToken: UUID? {
        if case let .checking(id) = state { return id }
        return nil
    }

    private var isChecking: Bool { checkingToken != nil }

    @ViewBuilder
    private var statusBody: some View {
        switch state {
        case .checking:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(language.title("最新リリースを確認しています…", "Checking GitHub Releases…", "さいしんりりーすをかくにんしています…"))
                    .font(.callout)
            }
            .padding(.top, 8)

        case .outcome(.upToDate(_, let latest)):
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    language.title("最新の状態です。", "You’re up to date.", "さいしんのじょうたいです。"),
                    systemImage: "checkmark.circle.fill"
                )
                .font(.body.weight(.medium))
                .foregroundStyle(theme.accent)

                if let latest {
                    Text(language.title(
                        "公開中の最新版：\(latest.tagName)",
                        "Latest published release: \(latest.tagName)",
                        "こうかいちゅうのさいしんばん：\(latest.tagName)"
                    ))
                    .font(.callout)
                    .foregroundStyle(theme.mutedText)
                }
            }
            .padding(.top, 6)

        case .outcome(.updateAvailable(_, let latest)):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(theme.accent)
                    Text(language.title(
                        "新しいバージョン \(latest.tagName) が利用できます。",
                        "Version \(latest.tagName) is available.",
                        "あたらしいばーじょん \(latest.tagName) があります。"
                    ))
                    .font(.body.weight(.semibold))
                }

                if !latest.releaseNotes.isEmpty {
                    ScrollView {
                        Text(verbatim: latest.releaseNotes)
                            .font(.callout)
                            .foregroundStyle(theme.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .background(theme.navigation.opacity(0.6), in: .rect(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(theme.border, lineWidth: 1)
                    }
                }

                Button(language.title(
                    "リリースページを開いてダウンロード…",
                    "Open Release Page to Download…",
                    "りりーすぺーじをひらく…"
                )) {
                    if ReleaseUpdateCheck.isAllowedReleaseURL(latest.htmlURL) {
                        NSWorkspace.shared.open(latest.htmlURL)
                    }
                }
                .buttonStyle(.borderedProminent)
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    language.title("確認できませんでした", "Couldn’t Check for Updates", "かくにんできませんでした"),
                    systemImage: "exclamationmark.triangle"
                )
                .font(.body.weight(.medium))
                .foregroundStyle(theme.warning)

                Text(verbatim: message)
                    .font(.callout)
                    .foregroundStyle(theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 6)
        }
    }

    private func performCheck(token: UUID) async {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil

        let redirectGuard = UpdateCheckRedirectGuard()
        let session = URLSession(configuration: config, delegate: redirectGuard, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: ReleaseUpdateCheck.apiEndpoint)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("HazakuraEditor/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled, case .checking(token) = state else { return }
            guard let http = response as? HTTPURLResponse else {
                state = .failed(language.title("無効な応答を受け取りました。", "Received an invalid response.", "むこうなおうとうでした。"))
                return
            }
            guard (200...299).contains(http.statusCode) else {
                let msg = language.title(
                    "GitHub からの応答（HTTP \(http.statusCode)）。時間をおいて再度お試しください。",
                    "GitHub returned HTTP \(http.statusCode). Please try again later or open Releases in your browser.",
                    "GitHub から HTTP \(http.statusCode) がかえりました。しばらくしてためしてください。"
                )
                state = .failed(msg)
                return
            }
            let outcome = try ReleaseUpdateCheck.evaluate(jsonData: data, currentVersion: currentVersionString)
            guard !Task.isCancelled, case .checking(token) = state else { return }
            state = .outcome(outcome)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, case .checking(token) = state else { return }
            state = .failed(language.title(
                "ネットワークに接続できないか、タイムアウトしました。オフライン環境では通常の編集を引き続き利用できます。",
                "Unable to connect or the request timed out. You can inspect Releases in your browser anytime.",
                "つながらないか たいむあうと しました。"
            ))
        }
    }
}
