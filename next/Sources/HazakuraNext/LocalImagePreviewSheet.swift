import SwiftUI

struct LocalImagePreviewSheet: View {
    let report: WorkspaceSession.ImagePreviewReport
    let close: () -> Void

    private var language: WorkspaceMenuLanguage { report.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(language.title("画像のプレビュー", "Image Preview", "がぞうのぷれびゅー"))
                    .font(.title2)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: report.name)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(report.name)
            }
            Image(report.image, scale: 1,
                  label: Text(language.title("選んだ画像", "Selected image", "えらんだがぞう")))
                .resizable()
                .scaledToFit()
                .frame(width: 520, height: 320)
            Divider()
            Button(language.title("閉じる", "Close", "とじる"), action: close)
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 560)
    }
}
