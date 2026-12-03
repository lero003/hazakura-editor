import Foundation
import HazakuraNextCore
import SwiftUI

@MainActor
struct CoreAIModelManagementView: View {
    let management: CoreAIModelManagement
    let language: WorkspaceMenuLanguage
    let close: () -> Void

    @State private var pendingRemovalOffer: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(language.title("Core AIモデルの管理", "Core AI Model Management", "Core AIもでるのかんり"))
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: "Gemma 4 E4B v2")
                .font(.headline)
            Text(language.title(
                "「状態を確認」は読み取り専用です。「モデルを取得」を選ぶと、必要に応じてAppleからこのアプリ指定のモデルをダウンロードします。",
                "Check Status is read-only. Choose Download Model to get this app’s designated model from Apple if needed.",
                "「じょうたいをたしかめる」は、よみとりせんようです。「もでるをとりこむ」をえらぶと、ひつようなときだけ Apple からこのあぷりのもでるをだうんろーどします。"
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            report(language.title("状態の照会", "Status Check", "じょうたいのかくにん"), message: statusMessage)
            if let result = management.result {
                let message = mutationMessage(result)
                report(message.title, message: message.detail)
            }
            modelActions
            if let external = management.external {
                Divider()
                CoreAIExternalModelManagementView(management: external, language: language)
                    .disabled(management.isBusy)
            }
            Divider()
            footer
        }
        .padding(20)
        .frame(width: 500)
        .alert(
            language.title("モデルを削除しますか？", "Remove the Model?", "もでるをけしますか？"),
            isPresented: showsRemoval, presenting: pendingRemovalOffer
        ) { offer in
            Button(language.title("キャンセル", "Cancel", "とりけす"), role: .cancel) {
                pendingRemovalOffer = nil
            }
            .keyboardShortcut(.defaultAction)
            Button(language.title("削除", "Remove", "けす"), role: .destructive) {
                // The alert carries the exact offer the user saw, never the controller's latest offer.
                management.remove(offer: offer)
            }
        } message: { _ in
            Text(language.title(
                "このMacからモデルの削除を依頼します。原稿は変更しません。",
                "This requests removal of the model from this Mac. Your documents won’t change.",
                "このMacからもでるをけすようにたのみます。げんこうはかわりません。"
            ))
        }
    }

    private var showsRemoval: Binding<Bool> {
        Binding(get: { pendingRemovalOffer != nil }, set: { if !$0 { pendingRemovalOffer = nil } })
    }

    private var modelActions: some View {
        HStack {
            Button(language.title("状態を確認", "Check Status", "じょうたいをたしかめる")) {
                management.inspect()
            }
            .disabled(!management.canInspect)
            Button(language.title("モデルを取得", "Download Model", "もでるをとりこむ")) {
                management.acquire()
            }
            .disabled(!management.canAcquire)
            Button(language.title("モデルを削除…", "Remove Model…", "もでるをけす…")) {
                guard pendingRemovalOffer == nil, let offer = management.removalOffer else { return }
                pendingRemovalOffer = offer
            }
            .disabled(management.removalOffer == nil)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if management.isBusy {
                Text(language.title(
                    "待機をやめたり画面を閉じたりしても、macOS側の処理は続くことがあります。",
                    "macOS may keep working after you stop waiting or close this sheet.",
                    "まつのをやめたり、がめんをとじたりしても、Macのしょりはつづくことがあります。"
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if management.isBusy {
                    ProgressView(language.title("応答を待っています…", "Waiting for a reply…", "へんじをまっています…"))
                        .controlSize(.small)
                }
                Spacer()
                if management.isBusy {
                    Button(language.title("待機をやめる", "Stop Waiting", "まつのをやめる")) {
                        management.stopWaiting()
                    }
                }
                Button(language.title("閉じる", "Close", "とじる")) {
                    pendingRemovalOffer = nil
                    close()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func report(_ title: String, message: String) -> some View {
        GroupBox {
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(title).accessibilityAddTraits(.isHeader)
        }
    }

    private var statusMessage: String {
        if management.observationFailed {
            return language.title("状態を照会できませんでした。", "The status check failed.", "じょうたいをたしかめられませんでした。")
        }
        switch management.observation {
        case nil:
            return language.title(
                "取得や削除の前に「状態を確認」を選んでください。",
                "Use Check Status before downloading or removing the model.",
                "とりこんだりけしたりするまえに「じょうたいをたしかめる」をえらんでください。"
            )
        case .unsupported: return unsupportedMessage
        case .unconfigured: return unconfiguredMessage
        case .busy: return busyMessage
        case .notLocallyReported:
            return language.title("このMacにモデルがあるという報告はありません。", "No local model was reported.", "このMacにもでるがあるというほうこくはありません。")
        case .expectedVersionReported: return expectedVersionMessage
        case .versionMismatch:
            return language.title("このアプリが想定する版とは異なる版が報告されました。", "A different model version was reported.", "このあぷりがつかうはんとは、ちがうはんがほうこくされました。")
        case .staleOrObsolete:
            return language.title("古い版、または配布が終了した版と報告されました。", "The reported model is outdated or obsolete.", "ふるいはんか、はいふがおわったはんとほうこくされました。")
        case .indeterminate:
            return language.title("このMacでのモデルの状態は不明です。", "The local model status is unknown.", "このMacのもでるのじょうたいはわかりません。")
        case .cancelled:
            return language.title("状態の照会は取り消されました。", "The status check was canceled.", "じょうたいのかくにんをとりけしました。")
        }
    }

    private func mutationMessage(_ result: CoreAIModelManagement.Result) -> (title: String, detail: String) {
        switch result {
        case .mutation(let action, let outcome):
            (mutationTitle(action), outcomeMessage(outcome))
        case .mutationNotSent(let action):
            (mutationTitle(action), language.title("依頼は送信されませんでした。", "The request was not sent.", "いらいはおくられませんでした。"))
        }
    }

    private func mutationTitle(_ action: AssistCoreAIXPCMessage.ManagedMutation) -> String {
        switch action {
        case .acquire: language.title("取得の結果", "Download Result", "とりこみのけっか")
        case .remove: language.title("削除の結果", "Removal Result", "けしたけっか")
        }
    }

    private func outcomeMessage(_ outcome: AssistCoreAIXPCMessage.ManagedMutationOutcome) -> String {
        switch outcome {
        case .unsupported: unsupportedMessage
        case .unconfigured: unconfiguredMessage
        case .busy: busyMessage
        case .cancelledBeforeStart:
            language.title("処理を開始する前に取り消されました。", "Canceled before the operation started.", "しょりをはじめるまえにとりけしました。")
        case .expectedVersionReported: expectedVersionMessage
        case .notLocallyConfirmed:
            language.title("このMacにモデルがあることを確認できず、削除は依頼されませんでした。", "The local model could not be confirmed, so removal was not requested.", "このMacにもでるがあるかたしかめられず、けすいらいはしませんでした。")
        case .versionMismatch:
            language.title("想定する版とは異なるため、削除は依頼されませんでした。", "The model version did not match, so removal was not requested.", "つかうはんとちがうため、けすいらいはしませんでした。")
        case .noLongerReported:
            language.title("このMacにモデルがあるという報告はなくなりました。", "The model is no longer reported on this Mac.", "このMacにもでるがあるというほうこくはなくなりました。")
        case .outcomeUnconfirmed:
            language.title(
                "結果を確認できませんでした。「状態を確認」で読み取り専用の再照会ができます。操作は自動でやり直しません。",
                "The outcome couldn’t be confirmed. Use Check Status to recheck without making changes. The operation is not retried automatically.",
                "けっかはたしかめられませんでした。「じょうたいをたしかめる」で、なにもかえずにもういちどしらべられます。そうさはかってにやりなおしません。"
            )
        }
    }

    private var expectedVersionMessage: String {
        language.title(
            "想定する版がこのMacにあるとの報告です。モデルの検証や読み込み許可を示すものではありません。",
            "The expected version is reported on this Mac. This does not verify the model or authorize loading it.",
            "このMacにつかうはんがあるとのほうこくです。もでるのなかみをたしかめたわけではなく、よみこみをゆるすものでもありません。"
        )
    }

    private var unsupportedMessage: String {
        language.title("このMacではモデル管理に対応していません。", "Model management isn’t supported on this Mac.", "このMacではもでるをかんりできません。")
    }

    private var unconfiguredMessage: String {
        language.title("このアプリではモデル管理が設定されていません。", "Model management isn’t configured in this build.", "このあぷりではもでるをかんりするせっていがされていません。")
    }

    private var busyMessage: String {
        language.title("Core AIは処理中です。時間をおいて「状態を確認」を選んでください。", "Core AI is busy. Use Check Status again later.", "Core AIはしょりちゅうです。すこしまってから「じょうたいをたしかめる」をえらんでください。")
    }
}
