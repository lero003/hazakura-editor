# Hazakura Editor 5.0.0 — 実機QAとTestFlight準備

Status: 第二世代の限定テスト用。製品版の完成、TestFlight配信、第一世代からの交代を示さない。

## 今回の範囲

- 実機QAは別Bundle IDの `Hazakura Editor 5 Device QA`。Apple Silicon、macOS 26以降を対象に、同じネイティブ編集・保存・復旧・Reader・出力を試す。Local Assistは対応MacのApple Intelligence（System）のみ。Core AIのモデル管理・実配信・外部モデル、Agent Workbenchは含まない。[正式製品候補の完了基準](next-native-candidate-plan.md)とは別。
- TestFlight向けのバージョンは **5.0.0**、対象は**既存のmacOSアプリ**（Bundle ID `dev.hazakura.editor`）。同じMacへ入れると既存アプリを置き換え得る。最初のテストは専用アカウント・合成原稿だけで行い、日常環境ではインストールしない。設定・章順・復旧は第二世代専用の領域だけを使い、第一世代のデータを読み込んだり移行したりしない。必要な原稿は既存のものを別名保存してから明示的に選ぶ。Intel・最小OS上の実操作は合格を確認していない。

## 1. 別IDで実機確認する

```bash
bash next/scripts/run-dev.sh --build-device-qa
bin_dir="$(swift build --package-path next --show-bin-path)"
qa_app="$bin_dir/Hazakura Editor 5 Device QA.app"
swift next/scripts/verify-dev-bundles.swift --device-qa "$qa_app"
open "$qa_app"
```

別IDのアドホック署名アプリで、App Sandboxとユーザー選択項目の読み書きだけを付ける。配布署名やApple側の検証の代わりにはならない。まず[A1/S6a等の実機手順](next-native-acceptance.md)に沿って、次を優先し、[実機記録](next-native-acceptance-record.md)にアプリの種類・対象ソース・OS・結果を残す。

1. 内蔵サンプルで日本語IME、Undo、タブ切替・狭幅・フォーカスを確認。
2. 合成原稿を `⌘S` で新規保存し、追記、再保存、再オープン。ファイル単体選択と親フォルダ選択は別の合成原稿で試す。外部変更時は原本を上書きせず、比較・別名保存できることを確認。
3. 退避済みになった確定原文を強制終了後に復元。原本バイトと、元の第一世代データに変更がないことを確認。
4. Readerから原文に戻る、HTML/PDF/EPUBを閲覧アプリで開く、VoiceOverで主要操作・警告を確認。
5. 対応Macで合成原稿を選択し、編集メニューのSystem推敲を試す。差分・破棄・採用・1回のUndo・中止後の遅延結果の破棄を確認。利用不可なら推敲は未確認とし、編集・保存が使えることを確認。

**判定:** Apple Silicon/macOS 27.2.1で別IDのアプリを起動し、ネイティブウィンドウが生成されることを確認した。上の実操作、最小対応OS、対象パッケージのTestFlight受け入れは未実施。

## 2. 5.0.0のパッケージを準備する

先にアドホックの構造検査を再現できる。これは既存の製品と同じIDを含むため**起動・インストールせず**、上記の別ID版で操作する。構造検査用の番号はConnectに割り当てない。

```bash
bash next/scripts/test-testflight-bundle.sh
```

配布用には、オーナーが確認した未使用のビルド番号、既存アプリID用の有効なMac App Store配布プロビジョニングプロファイル、App Store用アプリ配布署名と同一Teamのインストーラ配布署名が必要。実値・プロファイル・証明書・署名鍵は追跡ファイルに入れない。開発版やDeveloper IDで代用しない。署名用の値をローカルで設定してから実行する。

```bash
# APPLE_SIGNING_IDENTITY / APPLE_INSTALLER_SIGNING_IDENTITY
# HAZAKURA_NEXT_APP_STORE_PROFILE をこのプロセスへ明示的に渡す。
bash next/scripts/build-testflight.sh --build-number "$BUILD_NUMBER" --output-dir "$EXISTING_OUTPUT_DIR"
```

同名のアプリ署名証明書が複数ある場合は、プロファイルに含まれる証明書のフィンガープリントを `HAZAKURA_NEXT_APP_SIGNING_CERT_SHA1` で指定する。配布モードは選んだプロファイルのID・Team・有効期限と署名を照合し、署名済みの `.pkg` とSHA-256をローカルに生成する。既存の成果物を上書きせず、版は5.0.0固定、ビルド番号は自動採番しない。Core AI/XPC、App Group、ネットワーク権限、開発用の実行物は同梱しない。正式プロファイル・署名を使って検証していない状態では、TestFlight用 `.pkg` の準備完了とは扱わない。

**90255の対策:** 5.0.0／build 176のローカルpkgで、アプリ内ディレクトリの `700` と `_CodeSignature/CodeResources` の `600` を確認した。作業領域は私有のまま、アプリ組立と署名だけで配布用のモードを使う。組立後のアプリ、pkgのBOM（アーカイブ内のモード）、展開後のアプリを検査し、一般ユーザーに読み取り・ディレクトリの通過権限がない項目があれば出力しない。テストでは一時的な未署名pkgで、正常なモードと同じ不良モードの拒否を確認する。

ローカルでは構造検査が通過し、build 176のコピーで権限だけ正した再梱包でも、BOM・展開後のモードと既存のアプリ署名を確認した。この再梱包にはインストーラ署名がなく、提出には使わない。build 176の旧pkgは再提出せず、Connectで未使用の番号を確認して修正後のスクリプトで署名済みpkgを作り直す。Apple側の受理とTestFlightから入れた実機は別に確認する。ローカルの署名済み成果物を手元の実機QAに使わず、別IDのQA版を使う。

## 3. アップロード前と後を分ける

- 作成した `.pkg` の版・ビルド・署名・展開した内容・SHA-256を確認し、対象コミットと記録する。プライバシー回答、暗号利用の申告、内部テストの説明、対象OSとデータ非移行の注意を既存のApp Store Connectレコードで確認する。[Apple：ビルドのアップロード](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)／[内部テスター](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/)。
- アップロードは別承認。Appleの処理後は版とビルド番号を照合し、内部テストだけに使う。TestFlightが配信した同じビルドで実機の保存・復旧・IME・権限・Systemを確認する。製品公開・世代交代は別判断。

## 4. UIブラッシュアップとの統合

このTestFlight準備版には、配布物の権限修正と、ワークスペース子フォルダの再選択なし閲覧を含む。一方、別ブランチ `second-gen-ui-brushup` の「開く」メニュー、編集面／プレビューの `Aa`、ライブプレビュー既定、未保存ドット、上部保存ボタンはまだ反映していない。TestFlightを再ビルドする前に、UI版を取り込むか、UI版へ配布修正を取り込むかを決め、同じソースからUIとパッケージの両方を確認する。異なるソースで先にUIを受け入れない。
