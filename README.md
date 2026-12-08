<p align="center">
  <img src="next/Resources/HazakuraEditor.icon/Assets/hazakura-mark-color.svg" width="104" alt="葉桜の紋">
</p>

# Hazakura Editor

**Markdownで書き、本として読み、手元に保存する。**

Hazakura Editor は、Macで日本語の原稿を書くためのテキストエディタです。Markdownやプレーンテキストをそのまま開き、書いている途中でも、ページをめくって読者の目で読み返せます。

このリポジトリでは **Hazakura Editor 5** を開発しています。現行のアプリは SwiftUI・AppKit・TextKit 2 で実装しており、配布版の対象はAppleシリコン搭載のMac、macOS 26以降です。

## v5.0.0 RC 5を試す

[GitHubでv5.0.0 RC 5を開く](https://github.com/lero003/hazakura-editor/releases/tag/direct-v5.0.0-rc.5)。Appleシリコン搭載Mac（macOS 26以降）で、Assets の `HazakuraEditor-5.0.0-rc-build5-macos-arm64.dmg` を開き、`Hazakura Editor (GitHub).app` を「アプリケーション」にコピーしてください。Developer ID署名・Apple公証済みです。同じページに検証用の `SHA256SUMS.txt` があります。

RC 5は正式公開前の評価版です。まずコピーした原稿でお試しください。GitHub版の初回リリースにはAI推敲とHTTPS画像の取得を含みません。旧版の設定・履歴・復旧用の下書きは別に保管されます。必要な下書きは旧版でファイルに保存してから開いてください。

[開発版の使い方](next/README.md) · [検証・配布状況](docs/current-status.md) · [旧App Store版の案内](https://apps.apple.com/jp/app/hazakura-editor/id6778637880?mt=12)

## 原稿でできること

- **書く** — ファイルやフォルダを開き、複数の原稿をタブで編集できます。右にプレビューを並べたまま書くことも、ペインを閉じて本文に集中することもできます。
- **読む** — 「読書」で原稿をページ表示に切り替えられます。複数のMarkdown原稿は、章の順番を選んで一冊にまとめられます。
- **保存する** — 編集中に原本が変わっていたら、上書きする前に内容を確認できます。中断した下書きの復元や、設定から有効にできる自動バックアップもあります。
- **書き出す** — 原稿をHTML・PDF・EPUBに書き出せます。挿絵を含める方法や複数章の扱いは[開発版の使い方](next/README.md)を参照してください。

## 開発版を起動する

macOS 26以降のSDKとSwift 6.2以上を使います。リポジトリのルートで次を実行すると、開発用のアプリが起動します。

```sh
bash next/scripts/run-dev.sh
```

Swiftのテストは同じディレクトリから実行できます。

```sh
swift test --package-path next --no-parallel
```

## リポジトリの案内

| 探しているもの | 場所 |
| --- | --- |
| 現行アプリのソース | [画面と操作](next/Sources/HazakuraNext/) · [原稿・保存・復旧](next/Sources/HazakuraNextCore/) · [本文エディタ](next/Sources/HazakuraNextEditor/) |
| アイコン・配布リソース | [next/Resources](next/Resources/) |
| テスト・ビルド手順 | [Swiftテスト](next/Tests/) · [開発ガイド](next/README.md) · [GitHub直接配布](docs/next-native-direct-release.md) · [TestFlight用ビルド](docs/next-native-testflight.md) |
| 開発状況・設計 | [作業キュー](docs/current-work.md) · [信頼境界](docs/security-boundary.md) · [文書索引](docs/README.md) |
| 旧版の保守 | [Reactの画面](src/) · [Tauriの実装](src-tauri/) · [当時の開発・ビルド手順](https://github.com/lero003/hazakura-editor/blob/7ca0d45726159a28f166a39df7ea63208d3d1e75/README.md) |

## ライセンスと謝辞

[ライセンス](LICENSE) · [現行アプリのサードパーティ通知](next/Resources/THIRD_PARTY_NOTICES.md)
