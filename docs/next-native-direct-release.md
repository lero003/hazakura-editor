# Hazakura Editor 5 のGitHub直接配布

Hazakura Editor 5はGitHub Releasesで直接配布する。[5.0.0 RC 9の配布ページ](https://github.com/lero003/hazakura-editor/releases/tag/direct-v5.0.0-rc.9)に、署名・公証済みのDMGとチェックサムがある。公開対象はAppleシリコン搭載Mac、macOS 26以降。ここは直接配布の候補作成・受入手順で、既存の[App Store／TestFlight手順](next-native-testflight.md)とはビルド入口が異なる。既存App Store版の取扱いはオーナーの公開判断に含める。

## 配布版の構成

- RC 1のBundle IDは `dev.hazakura.editor.direct`、ファイル名 `Hazakura Editor (GitHub).app`。以後の更新でも同じIDと署名Teamを維持する。
- Sandbox、選択したファイルの読み書き、アプリスコープのブックマーク、手動アップデート確認用の送信通信（`com.apple.security.network.client`）の4権限を使う。モデル・推論サービス・プロファイル・App Group・デバッグ権限は同梱範囲外。HTTPS参照画像の取得と起動時の自動通信は行わず、ローカル画像・オフライン編集・原稿の保存と復旧には既存の境界を適用する。
- 設定・章順・ブックマーク・復旧・保存版履歴は直接配布版のコンテナで管理する。旧版の下書きは旧版で別名のMarkdown／テキストとして保存し、GitHub版で選んで開く。「未保存の原稿を復元…」と「保存版履歴」では、記録の内容を確認して個別に削除できる。自動バックアップはオプトインで、共通保存枠の範囲で1原稿につき最大30版。未保存本文と保存版履歴にはアプリ独自の暗号化を施さない。Macの保管時の保護にはmacOSのFileVaultを利用できる。[AppleのFileVaultガイド](https://support.apple.com/ja-jp/guide/mac-help/mh11785/mac)
- GitHub版に推敲機能は含まれない。アプリメニューまたは「Hazakura Editor について」の「アップデートを確認…」から明示操作時のみ `api.github.com` へ最新リリースを照会でき、案内された公式Releasesページをブラウザで開ける。更新はアプリを終了し、Finderで同じ名前のアプリを置き換える。原稿は更新前に保存する。
- アプリにテレメトリやクラッシュ報告の自動送信はない。GitHubからのダウンロード、macOSの署名検証、同期フォルダのサービスはそれぞれの提供元が処理する。

## 資格情報なしの検証

`main` の実施対象SHAを記録し、AppleシリコンMacで実行する。手元の編集を含めた静的確認にも使えるため、ここで出たSHAは署名済み候補の証跡に転用しない。

```sh
bash next/scripts/test-direct-release-bundle.sh
```

専用SwiftPM構成からarm64/macOS 26の実行ファイルを組み立てる。アドホック署名付きのアプリをDMGに収め、読み取り専用で開いて、バンドルID、文書関連付け、最小OS、同梱ファイル、プライバシー宣言、署名・権限を調べる。別ID、追加プロファイル、許可外権限、配布署名のないアプリを拒否するケースも実行する。CIはここまで実行する。静的検査のアプリは製品の起動時署名検査で拒否される。

## オーナーが候補を署名・公証する

確定したコミットのクリーンなチェックアウトで、同じSHAのNext Native CI、ロック済み資材、[公開前確認](release-pre-check.md)を確認する。Developer ID Application証明書と公証用のキーチェーンプロファイルはオーナーのMacで準備する。配布用プロファイルは不要な構成。秘密鍵やパスワードをコマンド行、ログ、GitHubに記録しない。新しいビルド番号は過去の直接配布版より大きくする。

```sh
# 確定した値で置き換える。OUTPUT_DIR は既存の専用ディレクトリ。
export HAZAKURA_DIRECT_TEAM_ID='<Team ID>'
export HAZAKURA_DIRECT_SIGNING_IDENTITY='Developer ID Application: <Name> (<Team ID>)'
export HAZAKURA_DIRECT_NOTARY_PROFILE='<Keychain profile name>'
version=5.0.0
build=1
revision="$(git rev-parse HEAD)"
# RC候補は --channel rc、正式版は --channel stable を指定する。
signed_dir="$(bash next/scripts/build-direct-release.sh --channel rc --developer-id "$version" "$build" "$OUTPUT_DIR")"

# このコマンドは署名済みアプリとDMGをAppleへ送信する。
bash next/scripts/notarize-direct-release.sh rc \
  "$signed_dir/Hazakura Editor (GitHub).app" "$version" "$build" "$revision" "$OUTPUT_DIR"
```

組立時に署名者・Team、Hardened Runtime、タイムスタンプ、権限の全件を照合する。公証スクリプトはアプリのZIPとDMGを別々に提出し、両方の結果とログが `Accepted` であることを確認する。アプリとDMGにチケットを付け、Gatekeeper評価と読み取り専用マウント後の再検査を通した最終DMGで `SHA256SUMS.txt` を作る。提出ID・公証ログ・ビルド情報は別のローカル記録に残る。警告がある場合は公開判定前に確認する。検査が失敗したときは署名や成果物を直し、macOSの保護機能を解除したり隔離属性を取り除いたりしない。[Appleのコード署名手順](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac/) · [公証手順](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

## 最終DMGの受け入れ

検証専用アカウント、別のMacまたはVMを使う。macOS 26および現在サポートする最新環境で、同じ最終DMGを通常どおりブラウザで取得する。隔離が付いた状態でFinderから開き、Applicationsへコピーして起動する。設定や原稿を持つ利用中のアカウントは試験対象から外す。

| 確認 | 合格の証拠 |
|---|---|
| 署名と導入 | 最終DMGから見えるアプリでID・版・Team・4権限を再照合。署名破損・別Team・追加権限を検証が拒否し、正規品は隔離付きで起動する。 |
| 原稿と復旧 | 合成UTF-8/BOM/CRLF原稿を開き、IME・Undo/Redo、2回の原本保存、再読込み・別名・コピー保存を確認。外部更新・移動・置換、アクセス拒否や保存失敗、クラッシュからの復旧、自動バックアップと履歴を確かめる。 |
| ファイルアクセス | Finderでファイルを開く、親を許可する、フォルダを再開する、失効時に再選択する。Google DriveとiCloud Driveは取得済み、同期直後、未取得・オフライン、外部更新を区別して記録。まずローカルと主要な実クラウド経路を通す。 |
| 表示と通信 | タブ・検索／置換・プレビュー・テーマ・言語・Reader／Book・HTML／PDF／EPUB・ローカル画像・OKFの通常操作を確認。原稿由来のスクリプト・フォーム・外部画像・範囲外参照が動作せず、HTTPS画像・AIの設定やメニューが出ないことを確かめる。初回・通常編集・復旧時のアプリ由来通信とmacOSの検証通信を区別する。 |
| 共存・更新 | 旧App Store版の原稿・復旧・設定を変えずに併用できる。GitHub版を同一ID・Teamの新しい版へ置き換え、設定、復旧、章順、履歴、ブックマークが残る。古い形式へ戻す試験は合成データとコピーで行う。 |

Apple審査用ビルドや開発版の結果は参考記録とする。原稿喪失・意図しない上書き・権限の拡大・無断通信・署名や公証の失敗・重大な既知の脆弱性があれば候補を止める。

## GitHubと公式サイトの掲載

オーナーがタグ、公開日、提供地域・配布条件、既存ストア利用者への告知を決める。公開GitHubの提供範囲には、App Storeの地域設定が引き継がれない。初回候補のタグは例として `direct-v5.0.0-rc.1`、安定版は `direct-v5.0.0`。既存タグと照合し、候補はprereleaseとして表示する。公開済み資産は新しい版・タグで更新する。版を変えて再ビルドした場合は署名からやり直す。

GitHubの非公開報告、変更不可リリース、`main` とタグのrulesetの利用可否をオーナーが確認する。アカウントの多要素認証、復旧コード、公開権限、署名鍵の保管も確認する。リリースの下書きに最終DMGとチェックサムを置き、再取得したDMGのSHA-256と配布検査を通してから公開を判断する。ハッシュは配布バイトの一致検査に使い、署名者の確認にはDeveloper ID・Team・公証・Gatekeeperを使う。[GitHubの変更不可リリース](https://docs.github.com/en/code-security/how-tos/secure-your-supply-chain/establish-provenance-and-integrity/prevent-release-changes)

リリースノートにはmacOS・CPU要件、変更点、AI・HTTPS画像・データ移行の範囲、DMG名・SHA-256・コミット・ビルド番号・開発者名・Team、公証済みであること、インストール・手動更新・旧版との共存、ライセンス・[サポート](https://hazakura.dev/hazakura-editor/support/)を記載する。利用者にはGitHubが自動生成するSource code ZIP/TARと区別できるよう、選ぶDMGのファイル名を案内する。公式サイトのボタンは公開した同じリリースへリンクする。

```sh
# DMGとSHA256SUMS.txtを同じディレクトリに置く。
shasum -a 256 -c SHA256SUMS.txt
codesign -dv --verbose=4 "/Applications/Hazakura Editor (GitHub).app" 2>&1
spctl --assess --type execute --verbose=4 "/Applications/Hazakura Editor (GitHub).app"
```

脆弱性と署名鍵・配布アカウントの事故対応は[セキュリティポリシー](../SECURITY.md)を参照。
