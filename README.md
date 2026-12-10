<p align="center">
  <img src="src/assets/hazakura-mark.png" width="104" alt="葉桜の紋">
</p>

# Hazakura Editor

**Markdownで書き、本として読み、ローカルAIで整える。**

Hazakura Editor は Mac 向けの Markdown・テキストエディタです。原稿を開いて書き、プレビューや読書表示で読み返し、差分を確認して保存できます。このリポジトリで Tauri・React・Rust 版を保守します。[日本の Mac App Store](https://apps.apple.com/jp/app/hazakura-editor/id6778637880?mt=12) · [GitHub Releases](https://github.com/lero003/hazakura-editor/releases)

## Swift 版を使っていた方へ

以前ここで配布した Swift 製「Hazakura Editor (GitHub).app」の開発は、独立製品 [Hazakura Editor X](https://github.com/lero003/hazakura-editor-x) に移りました。今後の DMG は [X の Releases](https://github.com/lero003/hazakura-editor-x/releases) で配布します。旧 RC の更新確認は引き続きこのリポジトリを開くため、X の公開後は新しい配布ページから手動でインストールしてください。

保存済みの Markdown とテキストは、どちらの製品でもそのまま開けます。未保存の下書きや復旧したい原稿は作成したアプリでファイルに保存してから、X で選んで開いてください。設定と復旧データは各アプリが個別に管理します。

## 開発

```sh
npm ci
npm run dev
```

Developer ビルドは `npm run build:developer-preview`、ストア向けの手順は [App Store 配布ガイド](docs/app-store-build.md) を参照してください。App Store と TestFlight は既存のアプリ枠を使います。

[現状](docs/current-status.md) · [変更履歴](CHANGELOG.md) · [ロードマップ](docs/roadmap.md) · [開発資料](docs/README.md) · [セキュリティ](SECURITY.md) · [ライセンス](LICENSE) · [第三者表示](THIRD_PARTY_NOTICES.md)
