# セキュリティポリシー

Hazakura Editorは、利用者が選択した原稿を端末上で編集するアプリです。原稿・HTML・画像・OKFは信頼されない入力として扱います。原稿や復旧データの喪失、選択範囲外の読み書き、無断通信、任意コード実行、偽の署名・配布物に関する問題を受け付けます。製品の境界は[信頼境界](docs/security-boundary.md)に記載しています。

## 報告対象

Tauri 版の Hazakura Editor とこのリポジトリの配布物が対象です。入手元と版・ビルド番号を添えてください。Swift 製の独立製品に関する報告は [Hazakura Editor X のポリシー](https://github.com/lero003/hazakura-editor-x/security/policy) を参照してください。

## 報告方法

リポジトリの「Security」タブに「Report a vulnerability」が表示される場合は、GitHubの非公開報告を利用してください。表示されない場合は、`support@hazakura.dev` に非公開でお知らせください。版とビルド、入手元、macOSの版、操作と影響が分かると調査できます。原稿の本文、個人情報、鍵、認証情報は共有せず、再現に必要な場合は合成原稿を使ってください。公開Issueに機密情報や未修正の詳細を投稿しないでください。[GitHubの非公開報告手順](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately)

## 配布に関する問題への対応

利用停止や修正版への更新が必要な場合は公式サイトとリリースノートで案内します。修正版は新しい版・タグで公開します。署名鍵や公証資格情報が侵害された場合は配布を止め、影響を確認し、Appleへの失効相談とGitHubの認証情報の失効・更新を行います。GitHubの配布元が影響を受けている場合は[公式サイト](https://hazakura.dev/hazakura-editor/)でも状況をお知らせします。
