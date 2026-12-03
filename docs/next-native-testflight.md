# Hazakura Editor 5.0.0 — 実機QAとTestFlight準備

Status: 第二世代の限定テスト用。製品版の完成、TestFlight配信、第一世代からの交代を示さない。

## build 200 の準備（2026-12-04）

5.0.0 の候補番号は200。エディタに第一世代のヘルプ入口、ローカルの診断情報、メニューのコマンド検索を追加した。既存IDの配布用プロファイルを使ってアプリとインストーラを署名し、スクリプトで署名・権限・BOMと展開後のモードを照合した。App Store Connect上の番号の利用状況、Appleの受理、内部テスターへの配信は別途確認する。

実機QA版と配布構成では、Markdown・テキストの代替エディタ登録と、選んだワークスペースを明示的に再開するためのアプリスコープのブックマークを有効にした。別IDの実機QA版で、通常終了後にメニューから再開し、合成原稿2件のタブと元の選択が戻ることを確認した。ポリシー・診断画面へのマウス移動と、コマンド検索からポリシーを開いた後の原稿への復帰も確認した。

「表示」→「開いている原稿を続けて読む…」では、読書順を確認した2〜8件を「本を書き出す」からPDFまたはEPUBにできる。PDFは章の先頭を新しいページに置く。

## 今回の範囲

- 実機QAは別Bundle IDの `Hazakura Editor 5 Device QA`。Apple Silicon、macOS 26以降を対象に、同じネイティブ編集・保存・復旧・Reader・出力を試す。Local Assistは対応MacのApple Intelligence（System）のみ。Core AIのモデル管理・実配信・外部モデル、Agent Workbenchは含まない。[正式製品候補の完了基準](next-native-candidate-plan.md)とは別。
- TestFlight向けのバージョンは **5.0.0**、対象は**既存のmacOSアプリ**（Bundle ID `dev.hazakura.editor`）。同じMacへ入れると既存アプリを置き換え得る。最初のテストは専用アカウント・合成原稿だけで行い、日常環境ではインストールしない。設定・章順・復旧は第二世代専用の領域だけを使い、第一世代のデータを読み込んだり移行したりしない。必要な原稿は既存のものを別名保存してから明示的に選ぶ。Intel・最小OS上の実操作は合格を確認していない。

## v5 内部テストへ進む条件

通常開発版の実装を止めず、パッケージ検査と隔離環境の準備を並行する。**最初に狙うのは、第一世代の署名チームと既存macOSアプリ枠を使った5.0.0の内部テスト**。これは準備方針であり、実行前にオーナーが対象レコード・利用可能な配布署名・未使用ビルド番号を確認する。同じTeamでも別Bundle IDなら別アプリ枠・別プロファイル・専用の起動／隔離経路が必要で、IDだけの変更では代用できない。

| ゲート | 次へ進める証跡 | 未確認時の扱い |
|---|---|---|
| 統合候補を固定 | `next-native-editor` の同じSHAでホストCIが成功。通常開発版の主要導線と、候補に含めない機能を明記 | CI失敗・原本保全・IME・復旧・権限の重大な未解決事項があれば署名候補に進めない |
| 別IDの実機QA | 専用アカウントで、保存・再読込、外部変更／差分、Undo、日本語IME、強制終了後の復旧を合成原稿で確認。画像・履歴・Reader／出力・Systemのうち配信対象に含める項目も確認 | 起動・静的検査だけで操作を合格にしない。開発版だけで有効な機能は、配布構成側に接続して検証するか対象外として明示する |
| 既存IDでの置換と切戻し | 日常利用とは別のMac／環境を確保。同一IDで既存アプリが置き換わり得ることを前提に、合成の旧版・旧設定／復旧・複製原稿で、上書きインストールの前後と第一世代へ戻す手順を確認 | 専用アカウントだけでは同じMacの `/Applications` にあるアプリ本体を分離できない。元の導入経路とファイルの退避を確保するまで既存ID版を入れない |
| 配布署名済み候補 | 既存Mac App Store用プロファイル・同一Teamのアプリ／インストーラ署名、App Sandbox、必要最小権限、pkgの内容・BOM・SHA-256・版／ビルドを照合 | 旧build 176とアドホック構造検査物は送信しない。Core AIおよびモデル配信の構成は別に検証する |
| Apple側の内部テスト | 別承認後にアップロードし、Appleの処理結果、同じビルド番号、配信先の内部テスター、TestFlightから入れた版の操作を別々に記録 | アップロード、配信、製品公開、第一世代からの交代はそれぞれ別判断 |

既存IDでは同じサンドボックスコンテナを共有し得る。第二世代用の設定・復旧の分離は「旧データを読まない／書かない」設計であって、別コンテナやOSによるアクセス許可を保証するものではない。TestFlightの自動更新を切り、第一世代を再導入する手段を先に確保する。旧TestFlightビルドは利用可能な場合だけ切戻し手段に使う。合成シードと原稿コピーで[世代間分離のM1](next-native-acceptance.md#m1-generation-isolation)を実行するまでは、原稿の互換性や切戻しは合格としない。[Apple：TestFlightでの導入と以前のビルド](https://testflight.apple.com/)

## 1. 別IDで実機確認する

```bash
bash next/scripts/run-dev.sh --build-device-qa
bin_dir="$(swift build --package-path next --show-bin-path)"
qa_app="$bin_dir/Hazakura Editor 5 Device QA.app"
swift next/scripts/verify-dev-bundles.swift --device-qa "$qa_app"
open "$qa_app"
```

別IDのアドホック署名アプリで、App Sandbox、ユーザー選択項目の読み書き、明示再開用ブックマーク、HTTPS画像用クライアント権限を付ける。配布署名やApple側の検証の代わりにはならない。まず[A1/S6a等の実機手順](next-native-acceptance.md)に沿って、次を優先し、[実機記録](next-native-acceptance-record.md)にアプリの種類・対象ソース・OS・結果を残す。

1. 内蔵サンプルで日本語IME、Undo、タブ切替・狭幅・フォーカスを確認。
2. 合成原稿を `⌘S` で新規保存し、追記、再保存、再オープン。ファイル単体選択と親フォルダ選択は別の合成原稿で試す。外部変更時は原本を上書きせず、比較・別名保存できることを確認。
3. 退避済みになった確定原文を強制終了後に復元。原本バイトと、元の第一世代データに変更がないことを確認。
4. [W8の保存版を記録・比較・復元](next-native-acceptance.md#w8-saved-version-history)し、Undoと明示保存の前後を確認。Readerから原文に戻り、HTML/PDF/EPUBを閲覧アプリで開く。VoiceOverで主要操作・警告を確認。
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

同名のアプリ署名証明書が複数ある場合は、プロファイルに含まれる証明書のフィンガープリントを `HAZAKURA_NEXT_APP_SIGNING_CERT_SHA1` で指定する。配布モードは選んだプロファイルのID・Team・有効期限と署名を照合し、署名済みの `.pkg` とSHA-256をローカルに生成する。既存の成果物を上書きせず、版は5.0.0固定、ビルド番号は自動採番しない。エディタ本体には、利用者が設定で許可したHTTPS画像を読み込むためのネットワーククライアント権限を付ける。Core AI/XPC、App Group、開発用の実行物は同梱しない。正式プロファイル・署名を使って検証していない状態では、TestFlight用 `.pkg` の準備完了とは扱わない。

**90255の対策:** 5.0.0／build 176のローカルpkgで、アプリ内ディレクトリの `700` と `_CodeSignature/CodeResources` の `600` を確認した。作業領域は私有のまま、アプリ組立と署名だけで配布用のモードを使う。組立後のアプリ、pkgのBOM（アーカイブ内のモード）、展開後のアプリを検査し、一般ユーザーに読み取り・ディレクトリの通過権限がない項目があれば出力しない。テストでは一時的な未署名pkgで、正常なモードと同じ不良モードの拒否を確認する。

ローカルでは構造検査が通過し、build 176のコピーで権限だけ正した再梱包でも、BOM・展開後のモードと既存のアプリ署名を確認した。この再梱包にはインストーラ署名がなく、提出には使わない。build 176の旧pkgは再提出せず、Connectで未使用の番号を確認して修正後のスクリプトで署名済みpkgを作り直す。Apple側の受理とTestFlightから入れた実機は別に確認する。ローカルの署名済み成果物を手元の実機QAに使わず、別IDのQA版を使う。

## 3. アップロード前と後を分ける

- 作成した `.pkg` の版・ビルド・署名・展開した内容・SHA-256を確認し、対象コミットと記録する。プライバシー回答、暗号利用の申告、内部テストの説明、対象OSとデータ非移行の注意を既存のApp Store Connectレコードで確認する。[Apple：ビルドのアップロード](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)／[内部テスター](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/)。
- アップロードは別承認。Appleの処理後は版とビルド番号を照合し、内部テストだけに使う。TestFlightが配信した同じビルドで実機の保存・復旧・IME・権限・Systemを確認する。製品公開・世代交代は別判断。

## 4. UIブラッシュアップとの統合

TestFlight再ビルドは `next-native-editor` の固定SHAを基準にし、UIとパッケージを同じソースから確認する。v5候補とDevice QAは、検証した各レーンのサンドボックスホームに、クラッシュ復旧とは別の `HazakuraSecondGenerationV5SavedVersionHistory` を使う。履歴の初期化だけでは領域を書き込まず、第一世代や通常開発版の履歴は参照しない。合成試験では別々の領域と原本・復旧の不変を照合し、[W8](next-native-acceptance.md#w8-saved-version-history)の実ピッカー・記録・比較・復元は別ID QAと配信された候補を区別して記録する。現行の限定テスト構成ではワークスペースの明示再開を有効にし、推敲には対応MacのSystemを使う。
