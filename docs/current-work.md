# Current Work

Status: Operational
Scope: 現行の作業キューと、候補・検証の記録
Authority: High（着手順。実装・公開状態は current-status）
Last reviewed: 2026-12-01（第二世代の比較基準と着手順）

## Active Queue

**Hazakura Editor 5の配布優先はGitHub直接配布。** [直接配布の受け入れ](next-native-direct-release.md)に従い、署名・公証済みビルドをブラウザから取得し、隔離付き初回起動、保存・復旧・旧版との共存・更新を実機で確認する。App Store既存版と内部TestFlightの処理はオーナーの別判断。下の統合開発・AIの項目は、直接配布の初回公開条件には含めない。

> **注記（Lモード）:** 第二世代の現行 L モードは現在、左右余白の確保と書体・サイズ切替のみを行っており、本来の WYSIWYG モードとしてはまだ機能していません。WYSIWYG としての再設計・改善は今後の独立タスクとして扱います。

**目標は、日常の主要操作が一通り成立し、UI/UXを横断レビューできる通常の統合開発 `.app`。** [統合ビルドの完了条件](next-native-candidate-plan.md#integrated-development-build)で区切る。第一世代との全機能一致は求めない。通常操作を止める制限は、権限・実体と版の照合・外部競合・原稿と復旧・IMEを維持したまま、操作が成立する経路に置き換える。確認は、上書き先の意図が曖昧な場合や競合など、利用者の判断が必要なときに限る。

| 優先 | 統合開発版で通す主要操作 |
|---|---|
| 1 | 原稿を開く → 編集 → 同じ原本に `⌘S` → 必要なら別名保存・比較・復旧。ローカルと実クラウドを分けて確認する。 |
| 2 | 通常の編集面からLocal Assist／Core AIへ明示依頼 → 差分確認 → 採用・破棄・Undo。構成に必要な署名・モデルの照合は維持する。 |
| 3 | 画像参照を入れてプレビューし、Markdownの基本操作を同じ編集面で使う。 |
| 4 | 保存版をバックアップとして残す → Non-Git Diffで比較 → 必要なら未保存の編集として戻す。L ModeとReaderで読み返し、編集へ戻る。 |
| 横断 | 試作由来の選択範囲・上限・確認を、日常操作を阻むものから見直す。重大な阻害がない特殊ケース・追加性能調整・補助試験・資料精緻化は後工程。 |

[ファイルアクセスP0](next-native-file-access-p0.md)の合成検証はこれ以上の前提にせず、[実機確認票](next-native-p0-owner-check.md)のローカル2経路とGoogle Driveを先に観測する。iCloud Drive、実ピッカー・IME・媒体・実モデルも実機項目として記録し、結果を待つ間に通常版の統合を進める。ただしデータ喪失・意図しない上書き・復旧不能は先に直す。macOS TestFlight 5.0.0の正式受け入れ、署名・Apple送信・配信・公開・移行は別判断。[PR #71](https://github.com/lero003/hazakura-editor/pull/71) の統合後は、`main` の `next/` で第二世代を開発する。[Git と作業ディレクトリ](../AGENTS.md#git-と作業ディレクトリ)に従う。

**次の作業:** 通常開発版でローカルの `⌘O` → 編集 → 同じ原本への `⌘S` 2回 → 開き直しを通す。別ID版の検証で代用しない。Core AIは、ホストで検証した固定パックの読み取り専用FDを送り、専用サービスで再照合してワーカーへ渡す送受信経路を準備した。[サービス起動口](../next/Sources/HazakuraNextCoreAIService/CoreAIServiceMain.swift)は署名・同一チーム・両バンドルの設定と専用作業領域を照合した場合だけ受信へ進む。ホストは構成済みマネージャーを受け取れば明示管理と転送を同じ実行枠で扱う。次はApple側を含む対応構成を確かめ、管理マネージャーを安全に供給する経路を決める。ステージ容量と期限は実モデルの受け入れで確認する。未構成版はCore AIを利用不可のままにし、通常の編集・保存と対応MacでのSystemは切り離す。

### これまでの統合準備と証拠（着手順ではない）

1. **ビルド・CIを回復する。** PRと対象SHAを照合し、失敗・取消・待機を区別する。横断本文検索画面のIR生成停止は、`2b596d77` の[ホストNext Native](https://github.com/lero003/hazakura-editor/actions/runs/46973979063)で既存の全試験・静的バンドル検証まで通過した。その後 `4866df30` の[ホストNext Native](https://github.com/lero003/hazakura-editor/actions/runs/46977246086)で、合成モデル比較が残りのAppKit試験と同時にタイムアウトした。プローブ全体を独立プロセスに分離し、`0121e80a` の[pushジョブ](https://github.com/lero003/hazakura-editor/actions/runs/46981079628)は全段成功した。同じSHAの[PRジョブ](https://github.com/lero003/hazakura-editor/actions/runs/46981093089)で合成XPCの期限ケースがピアでの受信を観測できず失敗した。匿名接続を使う6スイートを別プロセスで直列化し、全件通過をローカルで確認した。`bc837127` の[pushジョブ](https://github.com/lero003/hazakura-editor/actions/runs/46986521557)で、匿名XPC分離を含む全段のホスト成功を確認した。PRジョブは別判定。`9b0ea375` の[pushジョブ](https://github.com/lero003/hazakura-editor/actions/runs/47004562164)で保存版履歴の並行記録試験が `.lockContended`。同じコードの `310cce18` の[PRジョブ](https://github.com/lero003/hazakura-editor/actions/runs/47005368772)は成功。保存版履歴の並行記録1試験だけを残りの試験群から分離する。製品のロック期限、2ストア・8書込みの試験内並行、照合条件、別の実ロック競合試験は維持する。ローカルでは対象の実行が1回で、分割の合計1,609件に欠落がないことを確認した。`108d9319` の[PRジョブ](https://github.com/lero003/hazakura-editor/actions/runs/47007158981)は分割後に成功。`f415fef8` の[PRジョブ](https://github.com/lero003/hazakura-editor/actions/runs/47010426224)では、残りの試験群でAssistのシート待機と実行期限判定が失敗した。製品の期限を変更する前に試験負荷と時計を切り分ける。ローカルとホスト、pushとPRの結果を分けて記録する。

   `1b0b6523` では [PRのNext Native](https://github.com/lero003/hazakura-editor/actions/runs/47034118163)は成功し、同じSHAの [pushジョブ](https://github.com/lero003/hazakura-editor/actions/runs/47034111360)は残りのSwift試験で失敗した。`AssistCoreAIXPCExecutionTests` の切断が中断ではなくタイムアウトになり、`AssistReviewHandoffTests` はシートの待機が期限を超えた。再現した2スイートをそれぞれ別プロセスで直列実行し、残りから同じフィルタで除く。試験の期限・判定・製品は変更しない。ローカルでは各4件と28件が通過し、分割後の全体1,665件を確認した。ホストでの分離後の結果は別判定。
   `6ccb14b5` の[pushジョブ](https://github.com/lero003/hazakura-editor/actions/runs/47065580029)では、残りの並行試験中にCore AIワーカーの停止試験2ケースが返信後の子プロセスのPIDを観測できなかった。[同一SHAのPRジョブ](https://github.com/lero003/hazakura-editor/actions/runs/47065587685)は成功。原因は断定せず、実際に子プロセスを使う同スイートを別プロセスで直列実行する。既存の締切・再回収の照合・製品コードは変更しない。

2. **大きな機能差を埋め、通常アプリへ接続する。** [第一世代との監査](reviews/native-ui/first-gen-parity.md)を見て、明示選択したローカル画像の閲覧は、ファイルメニューから読み取り専用表示へ接続。[W5](next-native-acceptance.md#w5-local-image-preview)で実ピッカーを別途確認する。通常版の「画像参照を挿入…」で同じ親フォルダの画像への相対参照を適用できる。[W6](next-native-acceptance.md#w6-local-image-insertion)で実ピッカー、Undo・IME・明示保存を確認する。右プレビューでは独立した画像段落から、利用者が選び直した同じ親・同じ名前の画像1枚だけを表示する。[W7](next-native-acceptance.md#w7-workspace-image-preview)で実ピッカーを確認する。原稿の表示や解析だけでファイルは読まない。右プレビューから開いた単一原稿Readerでは、スクロールとページ／見開きの同じ箇所だけに表示済みの図版1枚を引き継ぐ。[W10](next-native-acceptance.md#w10-reader-workspace-image)で実操作を確認する。右プレビューで「図版を含めてHTMLを書き出す…」を選んだ場合だけ、表示済みの1枚を新しいHTMLに埋め込む。[W11](next-native-acceptance.md#w11-html-workspace-figure)でオフライン表示と失効を確認する。「図版を含めてPDFを書き出す…」は、同じ図版をページ内に収め、[W12](next-native-acceptance.md#w12-pdf-workspace-figure)で確認する。「図版を含めてEPUBを書き出す…」は、単一原稿の該当箇所だけに図版1枚を入れ、表紙とは独立して扱う。[W13](next-native-acceptance.md#w13-epub-workspace-figure)で閲覧アプリを確認する。Bookと直接開くReaderの図版は引き続き代替テキスト。通常版の「保存版履歴…」で確認済みの保存版を記録し、現在の確定本文と読み取り専用で比較する。引継ぎできなかった版は、利用者が確認して同じ選択場所の別実体として探せる。[W8](next-native-acceptance.md#w8-saved-version-history)で実操作を確認する。同じ原稿の変更を比較した場合だけ、確認して保存版を未保存の編集として反映し、Undoで戻せる。履歴の自動記録・削除は別作業。Markdownの基本編集支援では、通常の編集メニューから1行の選択を太字・斜体・インラインコードにできる。「リストを続ける（Markdown）」は単純な項目行の末尾への明示挿入に限定し、Returnは変えない。[W9](next-native-acceptance.md#w9-markdown-bold)で実操作を確認する。リストの字下げはカーソル行の半角スペース2つ単位を明示変更する。TabやReturn、自動の入れ子判定は変更しない。外部変更は「ファイル」→「原本の変更を確認」で、開いている原本1件を再選択なしで確認し、その時点の版と比較できる。[S1](next-native-acceptance.md#s1-check-original-disk)で実操作を確認する。自動再読込は行わない。比較からの再開と、Readerから書き出しまでの繋がりも優先する。Local Assistは通常版でSystemの自然な推敲と短縮プリセットを同じ差分・採用経路に接続。自由指示は、入力シートを開く前に対象を固定し、確定指示と元編集面を照合して生成する。前案への追加指示は別作業。Core AIはサービスの明示取得直前の再照会を追加し、実接続・配布・実モデルの前提を欠く箇所は条件を緩めずに記録する。
3. **統合確認とv5準備を並行する。** 開発・回帰試験・パッケージ確認は変更先を分け、同じSHAへ統合して判断する。[v5内部テストのゲート](next-native-testflight.md#v5-内部テストへ進む条件)に沿って、資格情報なしで組立・拒否経路を検証し、別IDの実機QAを先に行う。既存アプリ枠・未使用ビルド番号・原稿と旧環境の保全を確かめるまで配布用署名やアップロードに進まない。 保存／復旧・外部変更／比較、画像を含む執筆→読書→出力、生成→確認→採用→Undoを通常アプリで確認する。[オーナー用レビュー版 `ea9abb2a`](next-native-candidate-plan.md#integrated-review-build-ea9abb2a)に通常版・別ID QA版と[専用の合成原稿](next-native-acceptance.md#integrated-review-fixtures)を用意した。対応するホストCIと、通常版／別ID QAの実操作は別に記録する。データ喪失・無断上書き・IME破損・復旧不能・権限の問題は即時対応し、細かなフォーカス、表示、追加最適化は後のUI/UX工程で扱う。

### 実装・予備確認の記録（現行の着手順ではない）

> **2026-12-02 の進捗** — 通常開発版で前回のフォルダ・編集用タブと同じディスク版の位置を再開し、選択したワークスペースでは⌘Pの名前検索に加え、⇧⌘Fで保存版を横断検索して、原稿ごとに最大64件の一致から移動先を選べる。以前の別IDでの画面確認はフォルダ再開のみ。タブ・位置・名前検索・本文検索のGUI、両世代の実機比較と配布構成は未測定。[実装と検証](current-status.md#第二世代--macosネイティブ再構築)・[W1の手順](next-native-acceptance.md#w1-recent-workspace)。直下の一覧は件数にかかわらず取得する。[非表示項目の多い合成フォルダ](next-native-acceptance.md#w1-folder-list-budgets)で一覧の末尾と更新を実機で確認する。[W3](next-native-acceptance.md#w3-workspace-source-search)では最初の抜粋で同名原稿を、件数メニューの抜粋で同じ行の離れた一致を見分けられるか確認する。10 MiB原稿単体の末尾一致と、複数長編で総読取り予算32 MiBに達する場合は別に記録する。[コアの補助計測](next-native-candidate-plan.md#long-workspace-search-measurement)では4件中3件が結果になり、残る1件は部分結果として除外された。次は両世代の実画面で表示と本文移動を測る。

1. **第二世代：統合後の比較基準を固定し、日常操作を回復する。** 開発対象は `main` の `next/`。正式実機受け入れや配信の完了とは区別する。
   - **長編を分割せず扱う（追加優先）:** 短段落の10 MiB原稿で、保存後の再読込と、保存しなかった次の版を別セッションで復旧する経路まで自動確認。実機比較には世代ごとに分けた[長編セット](next-native-acceptance.md#long-manuscript-fixtures)を使用する。単一Readerは整形上限時に原文を切らずに読む。[10 MiBの改行・段落結合](next-native-candidate-plan.md#long-structural-input-measurement)は事前判定部分のみ計測済み。次は[長編実機手順](next-native-acceptance.md#s1-long-manuscript)で、通常開発版のIME・改行入力・末尾への移動と複数の長編を開いた場合の応答・メモリ・保存待ちを測る。整形は自動追随（128 KiB）と明示Reader（256 KiB）を分けた。位置復帰・取消・組版は実画面で確認し、Bookは表示中のフォルダを初期範囲に、明示切替で同じワークスペース内の別フォルダからも最大100章を選んで1章ずつ読める。各章はファイル10 MiBまで、整形上限後は条件内なら読み取り専用の原文に切り替わる。[長い章から別の章へ移動する手順](next-native-acceptance.md#r1-long-workspace-chapter)と[実機手順](next-native-acceptance.md#r1-workspace-book)で直下の一括選択・並べ替え・末尾への移動とは分け、複数フォルダでは同名章・選択を残す絞り込み・一致候補の一括追加（100章と101章）・部分一覧・失敗からの復帰を確認する。絞り込みの未確定入力中は一括追加・読書開始を行わず、変換後の操作と分けて受け入れる。読書中の「章の選択に戻る」は、選択順と絞り込みが残り、新しい順番で読み直せることを実画面で確認する。HTML単体・単一原稿のEPUBはそれぞれ入力256 KiBまで。[HTML](next-native-acceptance.md#r2-long-html)と[EPUB](next-native-acceptance.md#r2-long-epub)で末尾、上限超過時の非書込み、各閲覧アプリを分けて確認する。単一原稿のPDFは入力128 KiB・最大24ページ。[長めのPDF](next-native-acceptance.md#r2-long-pdf)で17ページ目以降の読み順・余白と超過時の非書込みを確認する。複数原稿のEPUBは別予算。[形式ごとの入力超過](next-native-acceptance.md#r2-export-admission)では事前の案内とパネルが出ないことを確認する。
   1. **先に予備確認。** 両世代の版・ビルド／SHAとレーンを固定し、隔離アカウントの合成原稿で、IME・原本保存・競合・復旧・子孫フォルダの権限を[実機手順](next-native-acceptance.md)から確認する。データ保全の不合格を先に直す。別IDのSandbox Previewでは起動・初期描画に加え、[W4](next-native-acceptance.md#w4-system-document-open)の `open -a` による複数オープンと部分失敗を補助確認済み。10 MiBと1バイト超過を混ぜた起動は、[長編の補助確認](next-native-acceptance.md#w4-long-document-preview-smoke)として容量案内・後続タブ・読書表示への入口を画面で確認した。通常開発版の編集・保存・復旧とは別記録。基本の比較用8ファイルと、同名原稿・旧文字コードを含む[再開用8ファイル](next-native-acceptance.md#workspace-resume-fixtures)は生成時の照合を済ませた。隔離アカウントで両アプリを操作する予備確認は未実施。[同名原稿の再開→名前検索→保存→競合比較](next-native-acceptance.md#daily-resume-save-conflict)を最初の横断確認の一つにする。90255の再署名・Apple受理・配信後の実機結果は[別手順](next-native-testflight.md)に残し、アップロードは別承認。
   2. **日常の再開を続ける。** [W1](next-native-acceptance.md#w1-recent-workspace)の再開、[W2](next-native-acceptance.md#w2-quick-open)の名前検索（省略入力・通常一致の優先順位、既存タブに戻った際の外部変更の案内と比較を含む）、[W3](next-native-acceptance.md#w3-workspace-source-search)の本文検索と移動を別々に確認する。W3で同じ原本に外部変更があり、編集中の本文と違って移動できない場合は、選択時のディスク版との比較へ進む。読み取り専用で開く検証版では、W2/W3の既存タブへの再選択と、W3の一致位置をタブ満杯の状態で確認する。[W4](next-native-acceptance.md#w4-system-document-open)の補助確認では別IDのSandbox Previewで `open -a` の複数読込みと既存の読み取り専用タブへの復帰を確認した。次は通常開発版のFinder／Dock／`open -a` で、起動前後・複数選択・編集中タブの維持を確認する。同じ実体に外部変更があり、最初に開けたタブへ戻る場合は、既存のディスク版比較へ再選択なしで進める。複数選択の部分失敗では失敗案内を優先する。[同名タブの補足表示](next-native-acceptance.md#e1-same-name-tabs)は、別IDのSandbox Save Previewで上のタブ列と左ペインの親名表示を画面確認した。[選択タブの表示](next-native-acceptance.md#e1-tab-strip-visibility)も同じ検証版で8タブの再選択を両方向で画面確認した。通常開発版で狭幅・集中表示・VoiceOverと実キーを確認する。[タブ数・原稿容量の補助計測](next-native-candidate-plan.md#tab-load-baseline)では、開き済み編集面の切替より一括初期化と保持に負荷があった。一括再開時に未選択の編集面を初回選択まで作らない方式を実装した。[8タブの非表示比較](next-native-candidate-plan.md#tab-resume-comparison)では、初回の負荷が未訪問タブの初選択へ移った。実画面では再開直後・初選択・再切替を分け、フォーカス・選択・スクロール・Undo・未保存本文を確認する。並べ替えた同名タブは[W1の編集用タブ再開](next-native-acceptance.md#w1-workspace-tabs)で、順序と選択に加え、再開後に片方だけ保存されることを確認する。開発版の上限は32タブ。長い原稿を多数開いたときのメモリ使用量と切替時間は実機で計測する。文字コードを指定したShift-JIS／EUC-JPの編集用タブは、同じディスク版に限りその指定で再開する。外部更新された旧文字コード原稿は件数を案内し、再指定で開ける。タブの空きがなく読んでいない原稿は別の理由として案内し、空きを作って再開を選び直せる。[W1](next-native-acceptance.md#w1-workspace-tabs)で実際の終了・再開・満杯からの再試行・保存を分けて確認する。別IDのSandbox Previewで[10 MiB原稿を1件・2件渡した起動時のRSS](next-native-candidate-plan.md#long-pair-preview-rss)を補助計測した。通常開発版での複数タブの編集・切替・保存待ちは別に測る。[S3](next-native-acceptance.md#s3-sidebar-return-to-draft)では左ペインの原稿行から同じ編集用タブへ戻る操作、満杯時の行の選択可否、外部追記を読んだ版との比較、差し替えの保護を確認する。編集中の原本を `⌘O` で選び直した場合、同じファイルなら満杯でも元のタブへ戻る。[S1](next-native-acceptance.md#s1-return-to-open-original)で既存の編集面の選択・Undo・フォーカスと、別実体・新規ファイルの案内を確認する。[中央の編集面へのドロップ](next-native-acceptance.md#s1-generic-text)でも、満杯時の既存原本への復帰と未オープン原稿の案内を分ける。同じ実体に外部変更があれば、選択時に読み取った版を使うので、比較のための再選択は不要。
   3. **保存と閉じる操作をつなぐ。** 選択中の未保存タブの「保存して閉じる」を実装。[E4の追加確認](next-native-acceptance.md#e4-save-and-close)で通常保存と同じ版照合、取消・外部更新・後続入力、閉じた後のフォーカスを確認する。既存のコピー保存と分けて[別名で保存](next-native-acceptance.md#s1-save-as)を追加した。[原本保存の競合通知](next-native-acceptance.md#s1-original-save)からも同じ別名保存に進める。同じ原本は通知から再選択なしで比較できる。実機では別実体を明示選択する場合と分ける。実機では次の `⌘S` の保存先と、選択・スクロール・Undoの維持を確認する。未保存変更がないときの赤ボタン・`⇧⌘W` とDockからの再表示は[別のE4手順](next-native-acceptance.md#e4-dock-reopen)で確認する。未保存原稿が1件なら[ウィンドウを保存して閉じる](next-native-acceptance.md#e4-window-save-and-close)と[`⌘Q` で保存して終了](next-native-acceptance.md#e4-save-and-quit)に対応した。[複数原稿の一括保存](next-native-acceptance.md#e4-save-all-before-exit)も実装した。途中の取消・競合や後続編集では作業を閉じず、確認済みの保存と残りの復旧を保つ。先行の新規保存後、後続原本の外部変更で競合した回を合成確認済み。全件成功時は保存前のタブ選択へ戻す。次は隔離アカウントの合成原稿で、先行の保存パネルから競合タブへ戻る操作と、成功時の終了・Dockからの復帰を第一世代と比較し、タブ選択と本文のフォーカス・位置を分けて記録する。
      - **次の実装は操作の意味を揃える。** `⇧⌘S` は第一世代と同じ「別名で保存」に割り当てた。コピー保存は別操作のまま。初回保存・別名保存とも、外部移動で空いた別の編集タブの保存先には書き込まない。[S1の保存先の重複確認](next-native-acceptance.md#s1-held-save-destination)は実機未測定。`⌘W` は選択タブ、`⇧⌘W` はウィンドウに割り当てた。保存先と閉じる対象・取消・IME・復旧を実機で確認する。競合後に同じファイルの最新版を別タブで編集する導線を追加した。手元の原稿と復旧を維持し、比較で開く読み取り専用版とは分ける。[S1の追加確認](next-native-acceptance.md#s1-edit-latest-after-conflict)で両タブの保存先、IME、フォーカス、原本が置換された場合を確認する。
   4. **Non-Git Diffの比較対象を広げる。** 原本の3版比較とは別に、開いている2タブの読み取り専用比較を追加した。「ファイル」とツールバーの「その他の操作」の両方から選べる。[S2の手順](next-native-acceptance.md#s2-tab-comparison)で方向・同名・未保存本文・取消・VoiceOverを確認する。10 MiBの同一本文は行差分を作れなくても一致を判定する。異なる長編の行差分予算は据え置き、実画面で一致と上限の案内を区別する。バックアップ履歴と差分の採用・復元は別の設計とする。
   5. **原文の検索結果を続けて見る。** 同じ版の結果を `⌘G`／`⇧⌘G` で移動できるようにした。1件でも同じ位置へ戻れる。検索シートから結果を選んだ場合は本文へフォーカスを戻すが、前後移動ではフォーカスを奪わない。一覧は先頭64件のまま、前後移動は65件目以降にも進み、実際の最初・最後で折り返す。[10 MiBの追加検索](next-native-candidate-plan.md#long-repeat-find-measurement)では離れた一致への処理を短縮した。実画面では検索・移動・0件の応答を分けて確認する。編集後に同じタブで `⌘F` を開き直すと前回の検索語だけを再利用できる。同じ版で別の語の検索を完了せずに閉じたときは、直前の一致から前後移動を続けられる。別のタブを見て同じ版に戻った場合も、最後に一致を選んだ原稿だけで前後移動を再開できる。タブ切替前に始めた追加検索は取り消す。[E3の追加確認](next-native-acceptance.md#e3-repeat-find)で、シートの開き直しなしに選択範囲とフォーカスを保てるかを確認する。原文検索のReturnは検索欄だけで扱う。置換を表示していなければ、検索後に検索欄のReturnで最初の一致へ戻れる。検索欄・置換欄・結果ボタンからの実際のReturn／Esc、フォーカス、IME入力はE3で確認する。一覧は64件のまま、編集用タブでは全件を確認できた場合に1,024件まで一括置換できる。[E3a](next-native-acceptance.md#e3a-replacement-limits)で総件数の表示・上限超過時の案内・Undoを確認する。検索シートの結果・置換／削除・失敗案内は日／英／かなに対応し、同名の原稿名にはタブと同じ補足を使う。[E3](next-native-acceptance.md#e3-repeat-find)で表示と読み上げを確認する。インライン化と検索条件の追加は別判断。
   6. **編集画面で見出しをたどる。** 「表示」メニューから原文の見出しへ直接移動できる。一覧は現在の節を初期選択し、移動を確定するまでは本文の位置を変えない。[E2](next-native-acceptance.md#e2-source-heading-jump)で初期行の表示・キー操作・フォーカスを確認する。128 KiBや解析の複雑さの上限に達する回は、行移動・原文検索で作業を続けられるかも記録する。[行移動](next-native-acceptance.md#e2-line-jump-focus)では、行番号欄に未確定入力がある間は移動・取消を行わず、移動を確定した場合だけ本文のフォーカスを要求する。Returnは行番号欄の送信、Escはレスポンダーの取消として扱う。[10 MiB原稿の位置計算](next-native-candidate-plan.md#long-line-jump-measurement)は `NSString` 由来の合成本文で短縮を確認した。実キー・IME、末尾／範囲外の操作応答、クリックなしの入力再開は未測定。常設Outlineと階層変更は、この導線の受け入れに支障があるかを見て別に判断する。[R1の読書画面からの原文復帰](next-native-acceptance.md#r1-reader-source-focus)では同じタブ／別タブとも本文へフォーカスを戻す。変換中の拒否は合成確認済み。クリックなしの入力再開と実IMEは通常開発版で確認する。
   7. **書き出したファイルを見つける。** 成功通知のファイル名と「Finderで表示」を追加した。各出力形式での明示選択・取消・既存名の拒否を[R2](next-native-acceptance.md#r2-show-in-finder)で確認する。[EPUBの書誌](next-native-acceptance.md#r2-epub-metadata)では変換中と変換後のEsc／Return、表紙の維持、出力先の表示を分ける。複数原稿のPDFとは分ける。
   8. **復元・救出・削除を選んだ言語で区別する。** 復旧の入口と復元画面を日／英／かなに揃えた。[S4・S5](next-native-acceptance.md#s4-recovery-language)で、記録がない回・全文保存・削除の取消・VoiceOverを分けて確認する。[タブ満杯時](next-native-acceptance.md#s4-recovery-copy)は「別のタブに開く」が無効になる理由と、原稿を閉じずに全文を保存できることを案内する。上限と復旧・削除の条件は変更していない。[復旧ストアが満杯のときの初回保存](next-native-acceptance.md#s4-full-recovery-first-save)では、元記録を照合できた未編集の復元原稿と、編集後に新しい版を退避できない場合を分けて確認する。
   9. 以後は[第二世代ロードマップ](roadmap.md#日常利用から世代交代まで)を参照し、[製品候補の必須条件](next-native-candidate-plan.md)を満たしてから候補を固定する。正式実機受け入れ、署名・配布・世代交代はオーナーが別々に判断する。
2. **第一世代：テーマ候補の受け入れ（別レーン、変更なし）。** 既存の実機確認を継続する。候補の状態は[現状](current-status.md)、手順は[実機スモーク](smoke-checklist.md)を参照。候補作成・出荷判定は別扱い。

[比較監査](reviews/native-ui/first-gen-parity.md)の全項目を統合ビルドの必須実装にはしない。正式受け入れでは、同じ合成原稿・同じ目的で比較し、保存・競合・復旧・日本語IME・権限の失敗と、安全に回避できない日常操作の詰まりを切り分ける。境界に届く回は、表示／移動／書込みを分け、操作数・待ち時間・作業状態の維持・代替手段を記録してから修正範囲を決める。合成テストや別IDの補助GUIを両世代の実機結果に数えない。統合前のダッシュボードは[当時の記録](archive/pr-71-dashboard/README.md)として参照できる。

書き出し・終了時保護・Reader位置の段階的リファクタは第二世代の作業キューから外す。旧 `second-generation-design` ブランチ、[ドラフトPR #70](https://github.com/lero003/hazakura-editor/pull/70)、既存の未コミット作業は保持し、新レーンへそのまま移さない。ロードマップへの掲載は無人作業の承認ではなく、以下の記録や旧作業表は新規着手キューではない。

## 現行候補 — v3.4.1 江戸彼岸の情景（2026-10-22）

江戸彼岸を three.js の風景（夜明けの空・草原・一本の江戸彼岸・舞う花弁）へ刷新した。
木は骨格から起こし、花は 5 弁のスプライトを枝先へインスタンスで置く。
情景は 1 枚の canvas に描き、ポスト（深度・ブルーム・グレーディング）で仕上げる。
書く面は中央が明るい霞のグラデーションで、右の木と下の草原が透ける。
読む面（`--surface-paper-solid`）は不透明のまま。

- three.js 0.186.1 を追加（動的 import、江戸彼岸のときだけ別チャンク 736.58 kB / gzip 186.86 kB）。
  main の増分は約 10 kB。**依存追加はこの版の新しい事実**で、v3.4 の「依存追加なし」は v3.4.0 まで。
- 既定で有効。`?edohigan3d=0` / `VITE_HAZAKURA_EDOHIGAN_SCENE=0` で従来の CSS 版へ戻る。
  WebGL2 不可の環境も自動で CSS 版へフォールバックする。
- 強度・品質段・reduced-motion・非表示停止は既存の ambient 予算系を流用。
- frontend 338 files / 3,154 tests・typecheck・`npm run build:vite` が成功。
  前回の隔離 WKWebView で 1 canvas・ページ rAF 約75fps・off で canvas 0・本文カラムのコントラスト 8.5:1 を確認。
- 追補（同日）: 木・花・影の光の向きを 1 つに統一し、桜の横皮目・根張り・
  花の形で抜く影へ。影の四角い粒と外周の直線を消し、逆光の縁を太陽側へ揃えた。
- 追補2（同日）: 木を遠く右三分の一へ（位置 -6→-12、スケール 1.22→1.10、幹 0.98→0.90）、
  視線を上げて空を広く。色は褪せたフィルムへ。本文カラムに読みの霞を重ね、
  文字の局所コントラスト（近傍背景からの推定）は 1 パーセンタイル 3.95→5.09:1。
- 追補3（同日）: 管の裏向き・断面のねじれ、枝と花の接点のずれ、resize 後のブルーム幅、
  影カメラの角度、静止表示の resize / 強度 / テクスチャ更新を修正。
  frontend 341 files / 3,168 tests・scripts 31件・typecheck・Vite が成功。
  隔離 WKWebView は明示時刻の描画・console error なしを確認。今回は rAF が届かず fps 再測定未成立。
- 追補4（同日）: 実アプリ3ペイン向けに、編集面を上端0.58〜下端0.56の縦の紙へ、
  プレビューを0.5 + blur 12pxの濃い透過ガラスへ。マウス追従のカメラ parallax と
  光条・ブルーム・被写界深度の強化。局所コントラスト（近傍背景からの推定）は
  編集面 3.88→4.60、プレビュー 5.9〜6.4。frontend 341 files / 3,172 tests。
- 追補5（同日）: 花の深度を別描画してピントを合わせ、間引きの片寄り・末枝・花の輪郭を修正。
  太陽近傍へ光条を絞り、Previewは本文の明るさを保って余白の霞を薄くした。
  frontend 341 files / 3,175 tests・scripts 31件・typecheck・Vite が成功。
  隔離 WKWebView の情景描画は通常37.5/強75.3回/秒。計測と新実装の実機受入は分ける。
- **未確認:** 実アプリ（Tauri の `asset:` 経由のテクスチャ）、Intel GPU、Retina、
  `backdrop-filter` の実機負荷、IME/VoiceOver、本文右端の局所コントラストの正式な AA 判定。
- 記録は [v3.4.1](releases/3.4.1-edohigan-scene.md)。

## 現行候補 — v3.4テーマ演出ブラッシュアップ（2026-10-21）

v3.3は審査提出済みとのオーナー報告を受け、テーマ刷新S0〜S10と直近の調整はv3.4.0として扱う。
提出済みv3.3のbuild/source対応とApple側の審査状態は独立未照合。過去のv3.3候補証跡は保持する。
版・pkg・残る受け入れの入口は[v3.4記録](releases/3.4.0-theme-atmosphere.md)。

`v3.4.0` はローカルのソースチェックポイント。GitHub側のタグ/Release公開は別作業とし、
予定のReleaseはソースのみとする。実機未確認項目は残す。[Release本文案](releases/3.4.0-source-tag.release.md)。

### 追加 — 紙面の深度と前景（S10、2026-10-21）

S9で紙の外へ逃がした演出を紙の内側へ戻し、3テーマの「平坦な面」を減らした。
対象は presentation 層のみで、Markdown source・保存形式・書き出し・境界は変えていない。

- 共通: `.cm-editor` に `--edge-hi/lo` の1pxの縁を入れ、紙の厚みを全テーマへ揃えた
- 深海: 紙面の水中光グラデーションと3つの光だまり、読む面/プレビューの深度、ツールバーの水面光。
  UI手前の左右に大きなボケ粒を置き、中央のテキストカラムはmaskで外す
- 江戸彼岸: 花弁を通常14・強22へ増やし、サイズと濃さを一段上げた。枝は根元を軸に±0.9°で揺れ、
  紙には暖色の朝の光。花弁の中央カラムはmaskのまま
- CRT: 文字の蛍光ブルーム（1px芯+14px）、走査線0.30→0.24、ガラス面の3px周期RGBグリル、
  紙面の管ヒートスポット、読む面/プレビューの階調、ハムバー芯0.16
- 文字色・紙の不透明度は変えず、読む面のtext-shadow除去契約を維持する
- 追加レビューでプレビュー光の上書き、CRTの非アクティブ時と花弁の裏返りの停止漏れを修正。
  修正後はfrontend **332 files / 3,116 tests**・scripts 31件、Rust 515成功 / 4 ignored、
  型検査・fmt・両lane Vite・surface 137件が成功。隔離WKWebViewで背景光・紙色・停止を追試した
- commit済みclean sourceからS10入り署名pkgを再生成し、署名・payload一致を確認。
  版/build/hash/source状態はignoredの候補記録を照合する。App Store uploadは未実施
- 未確認: 実CodeMirror/IME/Retina/VoiceOver、署名候補GUI
- 変更と見送りは[計画S10](theme-atmosphere-brushup-plan.md)、取得条件と残条件は
  [S10レビュー記録](reviews/2026-10-21-s10-theme-depth-review.md)を参照

### 追加調整 — 演出の到達範囲とコントラスト（2026-10-19 オーナー指摘）

オーナー指摘の3点（左のワークスペースだけ演出が効く／中央の編集面が明るくコントラストが甘い／
「読む」を押した後の本エリアのコントラストが甘い）を [計画のS9](theme-atmosphere-brushup-plan.md) として調整した。

- 面全体を明るくするCSS合成を避けた。夜光のオーロラは
  `screen`/`soft-light` → `color`、深海は水流とビネットを紙の後ろへ移動、
  CRT のハムバーと焼き付きは暗い帯・暗い染みへ（明るいのは 1px の芯のみ）
- `--chrome-bar-surface` を新設し、江戸彼岸・深海・CRT のツールバーと status bar を 0.9 の半透明へ
  （`--chrome-surface` はネイティブ窓/palette の契約なので不透明のまま）
- 江戸彼岸のアンビエントを `inset: 0` にし、枝花と花弁を窓全体へ広げた
- 読む面（プレビュー・電子書籍・読書）は不透明の紙 `--surface-paper-solid`、
  書き面（編集）は 0.95 で演出をわずかに残す
- 追試で共通ebook/page-sheetの参照漏れを修正。深海補助文字は実測した明部に合わせて `#80b1c6`へ調整した。
- 比較用背景による静的パレット、深海の白下地、CSS合成・積層・江戸彼岸の全画面化を回帰検査。
  仮置き色をshader上限とは扱わず、前景粒子/CRTマスクを含む全状態AAは主張しない。
- 最終frontend 330 files / 3,094 tests・scripts 31件、Rust 515成功 / 4 ignored、fmt・両lane Vite・surface 137件が成功
- 訂正: 紙の乗算について「比は悪化しない」としていた説明は誤り（sRGB 空間の乗算では
  明色の紙に暗い文字を載せる場合に比が下がり得る）。計画書の記述を直した
- 隔離WKWebViewで7テーマ、深海/CRTの実boot後、紙面の白黒下地差0とchromeのalpha 0.9を確認。
  実CodeMirror・署名候補GUI・IME/VoiceOver・Retinaは未確認。詳細は[追試記録](reviews/2026-10-19-theme-regression-review.md)。

7テーマの演出を「増やす」のではなく、光・素材・運動・光学として作り込む計画を
[テーマ演出ブラッシュアップ計画](theme-atmosphere-brushup-plan.md) に固定し、S0〜S8を実装した。
対象は `src/styles/*` と ambient / overlay / boot の presentation 層のみで、Markdown source・
保存形式・書き出し内容・境界（実行・path・AI）は変更していない。紙面/組版CSSはL Mode・読書面にも適用される。依存追加もない。

- **S0 計測・安全基盤:** `prefers-reduced-motion` を購読し、実行中に設定が変わった時点で両シェーダーの
  rAF を止めて再開できるようにした。時間は `dt` 積算へ変更（タブ復帰で水・走査線が別時刻へ飛ぶ不具合と、
  WKWebView の復帰で保留コールバックが落ちると再開しない不具合を修正）。実測フレーム時間から
  DPR と描画間隔を選ぶ品質段、`?atmoStats=1` の dev 専用 HUD
- **S1 光モデルと素材:** `--edge-hi/lo` を全7テーマへ定義し、`--shadow-sm/md/lg` の先頭へ合成（影の形は不変）。
  紙の目（同梱 128×128 タイル・乗算）を読み面へ。タイル最小値を合成した最悪ケースでも AA を満たすことを
  `themeContrast.test.ts` で固定し、`prefers-contrast: more` では素材を無効化
- **S2 日本語組版:** 読み面（プレビュー・読書・L Mode）へ `palt`・`text-spacing-trim`・
  `hanging-punctuation`・`line-break: strict`。編集面は禁則のみ（IME とカーソル位置の実機確認が先）。
  明色テーマの `-webkit-font-smoothing: antialiased` と `optimizeLegibility` を外した
- **S3 切替と時間:** テーマ切替の直後だけ 200ms のクロスフェード（面・文字・罫線・影を同時に）。
  reduced-motion はグローバルガードで即時。グラデ背景と canvas はスナップのまま（View Transitions は見送り）
- **S4 江戸彼岸:** 花弁を 3 段の transform（落下 Y / 横揺れ＋回転 / 裏返り）と共通の風 1 つへ。
  終端速度の `linear()` 近似、3 深度の空気遠近、枝の落ち影、非整数比の周期。
  静かなテーマの既存契約（rAF を使わない・CSS で reduced-motion に追従）は維持
- **S5 夜光・曙光:** 46〜52 個の DOM 粒子（`will-change` 付き）を canvas 1 枚へ。粒ごとの奥行き・
  明滅・共通の風・ポインタ視差。dramatic が「遅く」なっていた強度の意味を反転。オーロラを 2 層視差へ
- **S6 深海:** 流速場を `waterFlowField.ts` へ抽出し dt 正規化（60/30fps で粘性が変わらない）。
  Beer–Lambert の水色、1 点から放射する光柱＋水面の波紋、疑似ブルーム、フィルミック寄りのトーンマップ、
  ±0.5/255 のディザ。`waterShader.ts` に GLSL を集約し、起動演出と同じ関数・同じ光源・同じトーンマップに揃えた
- **S7 CRT:** 前景の CSS グラデ（4px 周期）をやめ、デバイス px の 3.0px ピッチを持つマスク層
  （`CrtMaskOverlay`）へ。ハムバー・焼き付き・ビネット・±3% の明滅を 1 系統に。本文の `opacity` 明滅を
  削除し、ポインタ連動の色収差を 500ms間隔・47秒周期のドリフトへ。ランダムグリッチは稀に
- **S8 出来事の言い換え:** 保存 ✓ をテーマの素材反応へ（江戸彼岸=花弁が置かれる / 夜光=星が瞬く /
  曙光=埃が光を受ける / 深海=圧力波 / CRT=蛍光体と同期バー）。light / dark は既定のまま

検証は typecheck、`npm test` **327 files / 3,048 tests**、`npm run build:vite`、
`npm run smoke:app-store-surface`（137件）、`git diff --check` が成功。
計画の進捗表と各スライスの受入は [計画書](theme-atmosphere-brushup-plan.md) を正本にする。

**追試:** 復帰・強度追従・60Hzの品質回復・CRT二系統の走査線・低モーション時の保存✓を修正。
frontend 3,067件・scripts 31件、Rust 515成功 / 4 ignored、surface 137件が成功。
隔離WKWebViewで3 shaderの実コンパイル/27描画と7テーマ代表画面を確認。
署名候補GUI・Retina・実CodeMirror/IME・200%文字・VoiceOverは未確認。
[調整・検証範囲・次の確認](reviews/2026-10-19-theme-regression-review.md)を参照。
**見送り:** 流速場の GPU 化、深海の粒スプライト化、CRT の電源 ON/OFF 演出、View Transitions。

## 品質 — v3.3依存削減・内部整理の横断確認（2026-10-18）

全範囲を再レビューし、PDF/EPUB準備完了直後の取消が古い要求を復活させる競合を修正した。
保留していたL Modeの不可視文字も、文書切替後に表示が変わることを再現し、両経路で抑制へ統一。
回帰5件をred→green。frontend 2,927件・scripts 31件・Rust 515成功 / 4 ignored、型検査・fmt・
両lane Vite・surface 137件、native HTTP 55項目・PDF 20 fixtures、実helper supervisor 47件が成功。
隔離Store形状sandboxでL Mode切替、書き出し3形式の実保存・取消・再開始、メニュー、分離窓テーマを確認。
原稿8ファイルのdigestは不変。署名候補のGUI・Intel/macOS 26・IME/VoiceOver・TestFlightは別ゲート。
production npm監査0件。devの既知high 1件とCargo許容warning 8件は残し、依存更新は混ぜていない。
[確認範囲・修正・残条件](reviews/2026-10-18-v3.3-regression-review.md)を次の入口とする。
clean source `daf6d7ff` からbuild 167署名pkgを作成し、署名・universal構成・権限・payload一致を確認。
既知のproductbuild警告4行を保持。upload・TestFlightは未実施で、詳細はignoredの候補記録を参照する。

## 品質 — 文字コードを指定した読み直しの失敗（2026-10-18）

未編集のUTF-8日本語原稿をEUC-JPで読み直すと、読み取り失敗を保存衝突として表示する不具合を再現・修正。
読み取りエラーは閉じて別の文字コードを試せ、本文・保存状態・既存の本物の保存エラーを維持する。
メニューに文字化けへの対処と次回保存形式の違いを明記した。UI統合3件を加え、frontend 2,922件・scripts 31件、
Rust 515成功 / 4 ignored、型検査・fmt・両lane Vite・surface 137件が成功。
隔離Developer診断アプリで失敗→エラー解除→UTF-8再試行、未保存時の無効化・Undo、元byte維持を確認。
ブラウザの実UI部品でも三言語の解除・再試行とdirty保護を再確認。
追加のStore形状ad-hoc sandboxでも三言語の読み直し、legacy保存のbyte一致、保存失敗からの復帰、
本物の保存衝突と未保存原稿の保持を確認。署名配布候補の実操作は別ゲート。
pkg情報はignoredの `docs/internal/app-store-candidates/latest.json`、[確認手順と証跡](smoke-checklist.md#v33-文字コードを指定した読み直し)で照合する。

## 基準候補 — v3.3依存削減の追加（2026-10-17）

source候補は3.3.0。前候補を触って問題なしとのオーナー報告を受け、削減をもう一段進めた。
macOS両architectureの保守的なCargo runtime/build集合は今回254→247件、基準 `25f21528` の301件から54件減。
npmは182件（runtime到達32件）を維持。取得集合・コンパイル経路・配布容量は別の尺度で扱う。

同じrfd backendへnative dialogを直接集約してplugin 3件を除去し、main窓限定IPC・選択scopeを維持した。
破棄・モデル操作の確認は明示的に非同期で待ち、取消・重複操作・古い対象への確定を拒否する。
日本語codecはmacOS iconvと限定的な互換処理へ委譲し、4件をmacOS製品経路から外した。
encoding_rsはmacOSの比較testと非macOS fallbackに残し、UTF-8のSIMD検証も維持する。
App Store生成物からAgent専用CSS、両laneから不要なpackage metadataを外した。残存package版は更新していない。

frontend 2,904件・scripts 31件、Rust 515 pass / 4 ignored、明示実行の全3-byte値33,554,432件比較、
Python 6件、型検査、surface 134件、両lane Vite・隔離arm64 native buildが通過。
Developerでnative選択、Shift-JIS/EUC-JP保存と旧codecのbyte一致、取消、workspace検索を確認した。
診断用ad-hoc sandboxのStore形状でも両legacyの選択・保存、取消、L Mode/Reader表示を確認。
正式な配布候補の受け入れではない。
UTF-8の測定時間は旧経路と同程度だが、大きなlegacy原稿の処理は遅くなる。
採否・測定条件・残ゲートは[10月17日の追加記録](reviews/2026-10-17-dependency-reduction.md)を参照する。

[PR #59](https://github.com/lero003/hazakura-editor/pull/59)の固定HEAD `049813ea` は外部レビューで指摘なし。同SHAの[Quality CI](https://github.com/lero003/hazakura-editor/actions/runs/39020682669)もfrontend・native成功。
clean source `049813ea` から3.3.0/build 164の署名pkgを作成し、ローカル署名・同梱物・digestを確認した。
当時のpathとhashはignoredの候補ディレクトリ内 `HazakuraEditor-3.3.0-build164.json` を参照。
`latest.json` は後続候補を指すためbuild 164の照合には使わない。build 163は保持している。
次は同一署名候補のIME・VoiceOver・Intel・macOS 26のGUI・大きなlegacy workspace・sandbox外部PDF取込を受け入れる。
macOS 26.6.2/Apple SiliconのCIでcodec比較は成功したが、GUI・TestFlight・upload・公開は未確認。
今回4変更を個別撤回して両targetの解決・noticeを照合した。
撤回後のnative compile・runtime・全UI操作は未実施。旧6変更の撤回試験とは区別する。
[全体の変更・前回の個別撤回](releases/3.3.0-dependency-autonomy.md)を保持し、受け入れ後は見直しメモ・縦書きへ戻る。

## 品質 — 挙動を変えないリファクタリング・スライス（2026-10-17）

v3.3依存削減の受け入れ候補（`049813ea` / build 164）のbasisを変えずに、未参照コード削除・
Tauri購読の共通フック化・lMode循環import解消・プレビュー重複統合・分離窓の共通化・
未使用検出の有効化・コマンド表のモジュール抽出・Reference Compare面と章レビュー処理の
切り出し・書き出しプロローグの一本化・EditorPaneヘルパ分離・互換バレル廃止・
テストのファイル読み取り共通化・WorkspaceSidebar配線の一本化を小さなcommitで積んだ。Rust側は
helper transportの共有化、menu/core_ai_modelsの分割、invoke/権限の静的テスト追加。
依存宣言・保存形式・境界・文言は変更していない。

実装時はfrontend 2,912件 / 313 files、scripts 31件、型検査、両lane Vite buildと境界検査が通過。
2026-10-18の外部レビューでは固定範囲 `2c8cf98d..e50cc551` に新規の実行時不具合の指摘なし。
説明・完了状態・検証記録と末尾空行を訂正した。型検査、両lane Vite、surface 137件、scripts 31件は再検証成功。
Rustは相補的な2回で全519件を網羅（515 pass / 4 ignored、PTY4件も成功）。
frontend全体の再実行は2,910 pass / 2 fail（初回importの20秒timeoutと後続mock回数不一致）。
当該7件は上限120秒で成功し、基準 `2c8cf98d` でも最初のimportに約32.06秒を要した。
標準設定の全件再実行成功とは区別する。実機確認（メニューバー、分離窓テーマ、IME/L Mode、Reader等）は未実施。
H2は8/10箇所を移行済み。保留・見送り理由とレビュー結果は
[レビュー依頼文](reviews/2026-10-17-refactor-slices-review-request.md)に記載する。
build 164のsourceは `049813ea` のまま。後続pkgのsource・build・hashは
ignoredの `docs/internal/app-store-candidates/latest.json` で照合し、新source候補の実機確認へ進む。

統合前HEAD `78867c32` の[Quality CI](https://github.com/lero003/hazakura-editor/actions/runs/39067820195)は
frontend・nativeとも成功。標準設定のfrontend 2,912件、scripts 31件、Rust 515 pass / 4 ignored、
全3-byte値比較も成功しており、上記のローカル再実行の制約と分けて記録する。

## 公開済み — v3.2.1ワークスペース一覧更新

2026-10-14にオーナーがテスト問題なし・App Store公開済みと報告。
変更と当時の検証は[3.2.1の記録](releases/3.2.1-workspace-refresh.md)を参照する。
公開build/sourceの対応と個別試験の全項目は、この作業では独立照合していない。

## 基盤 — v3.2.0依存関係更新と品質強化（2026-09-26の記録）

v3.1はApple審査を通過して公開済み（オーナー報告）。下のv3.1節は当時の
source・候補・未完了ゲートの履歴であり、現在の公開状態を示すものではない。
v3.2.0ではnpm/Rustの依存関係更新を主題とした。通常の互換更新とメジャー更新を
個別に検証し、最終的には同一候補のmacOS実機受け入れで判断する。
具体的な更新対象・例外・受け入れ項目は
[v3.2依存受け入れドラフト](releases/3.2.0-dependency-acceptance-draft.md)。
CodeMirror長文日本語/L Mode、HTTPS画像、ウィンドウ表示、Diff→Apply→Undoを
優先する。署名済みTestFlight/Apple審査/公開はsourceテストと分けて記録する。
2026-09-25の候補はnpm/Rust全テスト、監査、両配布プレビューとad-hoc sandboxの
静的smokeを通過。隔離Developerアプリの長文日本語・L Mode・保存・Reader実操作は
一部通過し、長文EPUB/PDF出力とHTTPS画像の表示・EPUB同梱も確認。
Reader復帰の初回位置だけ追加確認中。結果と残ゲートは上記ドラフトに記録。

2026-09-26の品質強化では、保存・外部変更監視・開き直し・バックアップ一覧の
遅延応答による状態上書きを再現して修正。AppShell、EditorPane、PDF/HTML/EPUBの
責務を分離し、Assist停止を待たないメニュー終了と、停止待ち中の編集を見落とす終了も修正した。
frontend 2,783件、scripts 31件、Rust 483件pass / 3 ignored、型検査、Vite、
App Store surface 134件、ローカルApp Store ad-hocプレビューbuild・静的sandbox smokeが通過。
変更と検証は[品質強化・整理の記録](releases/3.2.0-quality-hardening.md)を参照。
source候補は`main`へ統合・push済み。追加のUI競合修正`2ee96b16`までローカルで確認。
旧作業ブランチは削除し、
旧依存更新PR 4件は重複更新として閉じた。外部レビュー対象とCI・残ゲートは
[v3.2外部レビュー依頼](reviews/2026-09-26-v3.2-external-review-brief.md)に集約する。
`5ba2a9a6`の[Quality CI](https://github.com/lero003/hazakura-editor/actions/runs/36234798000)は
frontend・nativeとも成功。後続CIのL Mode Escape競合を修正し、
[最新CI](https://github.com/lero003/hazakura-editor/actions/workflows/quality.yml?query=branch%3Amain)を確認する。
TestFlight配信成功はオーナー報告。配信build/sourceの照合と実機受け入れは別ゲート。

オーナーの簡単な実機テストでは問題なしとの報告あり。修正後候補については、
TestFlight上の実機IME・VoiceOver、L Modeの出入り、書き出しの章・リンク・画像、
終了時のAssist停止と未保存確認を上記マトリクスに沿って受け入れる。

## v3.2後の方向 — メモと縦書き（2026-09-26、方針採用）

採用の記録。現行方針は[ロードマップ](roadmap.md#メモと縦書き)、
具体例と受け入れ条件は[計画詳細](post-v3.1-writing-completion-draft.md)に置く。

## 3.1配布モデル切替 — 12B実機タイムアウト後のE4B v2候補（2026-09-24、source検証済み）

オーナーはbuild 155の16 GB Macで、Hazakuraの12Bがタイムアウトして生成できないと報告。
Osaurusでは12Bが軽快に動くとも報告しており、12B一般の性能限界とは断定しない。
HazakuraのCore AI変換・推論経路とMLX系実行経路の比較は別調査に残す。

build 157のApp Store source catalogはE4B v2 `hazakura-coreai-gemma4-e4b-v2`を明示取得対象にする。
12Bは新規取得・選択を終了する。既存の検証記録がある12Bは削除のみ可能にし、前版で12Bを
選択していた場合はSystemへ戻す。旧packを黙って削除しない。英語HelpとApp Review Notesの
モデル名・容量はE4B v2に合わせる。**build 156の署名済みpkgは12B catalogなので審査候補から外す。**
Rust 482件pass / 3件ignored、frontend 2721件、scripts 31件、型検査、Vite、
App Store surface 134件、Rust fmtと英語metadata文字数検査が通過した。
clean source `adda8bbf`から3.1.0 build 157の署名済みpkgをローカル作成。
App/extensionのbuild番号157、アプリ・pkg署名、同梱notice、SHA-256を確認し、
`latest.json`は`sourceDirty: false`。Appleへの送信・TestFlight配信・実機受入ではない。
E4B v2の16 GB実機での取得→検証→短い例文→通常/streaming生成、AOT、権利・noticeの確認は
まだ終わっていない。同じbuild 157をTestFlightで受け入れてから審査へ進む。

## 3.1英語掲載と審査候補（2026-09-24、ローカル署名確認済み）

build 155はオーナー報告でTestFlight配信済み。機能の実機受入はオーナーが155で進める。
英語Helpに残っていた「配信モデルなし」「外部フォルダ不可」の旧説明と提出準備用の表示を直し、
en-US掲載文・審査Notesを現行の12B catalogとモデル別可用性に合わせた。
Helpの実Markdownテスト23件、frontend 2720件・scripts 31件、型検査、Vite、
App Store surface 134件、英語metadata検査14 self-testsを通過。

clean source `3e4ea538`から3.1.0 build 156の署名済みpkgを作成した。
App/extensionのbuild番号156、アプリ・pkg署名、同梱notice、SHA-256を確認し、
`latest.json`は`sourceDirty: false`。これはAppleへの送信・TestFlight導入・実機受入・
審査通過ではない。後続のE4B切替により156を審査候補から外した。
公式サイトは今回は現状のまま。公開Privacyの
任意リモート画像とCore AIの説明は実装と食い違うため、掲載前に訂正が必要。

## 3.1出荷前仕上げ — モデルの待機状態と操作案内（2026-09-24、source検証済み）

`d930267d`固定の外部レビューで挙がった4点を反映。Background Assetsが取得済みになり、
ファイルの検証へ入る時点で`Verifying`を画面に通知し、不定進捗と編集継続の案内を表示する。
途中通知と最終確定の両方で操作世代を照合し、古い取得の結果で現在の状態を上書きしない。
検証中には「ダウンロードのキャンセル」を出さない。ハッシュ計算を止めて途中通知と古い操作の
抑止を確認するRust回帰テストを追加した。

「削除して再取得」の確認文は対象が選択中かで分け、選択中ならApple Intelligenceへ選択が
切り替わり、再取得後に利用者が「使う」で選び直すことを明示する。取得済みモデルの操作は
「更新を確認して取得」とし、新版があればダウンロードする説明を添えた。Local Assistの
モデル一覧では選択できない理由と取得進捗を短く表示し、読み上げ名にも含める。モデルの
自動選択・自動適用は加えていない。「短い例文で試す」の文書非使用経路も維持する。

frontend 2719件・scripts 31件、Rust 480件pass / 3件ignored、App Store surface 134件、
Rust fmt、ローカル`npm run build`のApp Storeプレビューが通過。実Background Assetsの
SHA-256所要時間、署名済みTestFlightの表示、VoiceOverでの読み上げは未確認。
**build 154の署名済みpkgは今回の仕上げを含まない。** 次の署名済み候補で12Bの取得→検証→
選択、再取得、更新、Local Assist一覧の読み上げまで受け入れる。

## 3.1外部レビュー追補 — pause先行の取得再接続（2026-09-24、source検証済み）

`fa678ba2`からの追加レビューで、再起動直後にdelegateのpause通知が先着すると、後続の
progress / finished通知を拒否して取得が一時停止表示に残るP2を確認した。native bridgeは
delegateから観測したpauseとユーザーの明示的な取消を分け、前者の再開通知から現行manifestの
最新版ensureへ再接続する。pause後にfinishedだけ届く順序も扱う。明示的な取消・削除後は
遅延通知とsnapshotからの再接続を抑止し、ユーザーの再試行で解除する。旧version通知と古い
ensure completionの拒否は維持する。

native回帰テストはpause→progress→finished、pause→began→finished、pause→finished、
明示的な取消後の遅延通知・completion拒否、再試行と旧version拒否を確認した。
最初のケースは修正前に失敗し、修正後に
通過。Rust 477件pass / 3件ignored、Rust fmt、ローカル`npm run build`のApp Storeプレビューも
通過。実Background Assetsの通知順と署名済みTestFlightは未確認。**build 154の署名済みpkgは
この修正と上記のモデル別可用性変更を含まない。** 次の署名済み候補で12B取得中の再起動、
一時停止→再開、取消後の遅延通知、複数画面の初回probe、Apple Intelligence OFFでの
Local Assist、外部フォルダの通常・streaming生成を受け入れる。

## 3.1外部レビュー追補 — Local Assistのモデル別可用性（2026-09-24、source検証済み）

Apple Intelligence OFF時の`disabled`はSystemモデルの可用性であり、Local Assist全体を
無効にする条件ではない。既存のnative経路は選択されたCore AIモデルを別probeで読み込む。
今回、アシスト設定からモデル管理へ進める導線、Systemモデルが無効な時のモデル別案内、
選択モデルのID・状態・pack version変更時の再probeを追加した。未選択モデルのDL進捗は
再probeしない。ダウンロードだけでモデル選択やLocal Assistの有効化は行わず、ユーザーが
Local Assistを選び再起動し、モデル管理で利用可能なCore AIモデルを選ぶ。macOS 27以降の
Apple Silicon Macで選択モデルのprobeが成功した場合だけ生成操作を使えるようにする。
Systemモデルに戻してApple IntelligenceがOFFなら`disabled`に戻る。

frontend 2716件・scripts 31件、型検査、Vite build、App Store surface 134件、
ローカル`npm run build`を通した。
Apple Intelligenceを実際にOFFにした署名済みTestFlightでの
12B取得・選択・通常/streaming生成・System復帰は未実施。**build 154のpkgはこの追補を含まない。**

## 3.1外部レビュー追補 — 取得再開とprobe待機（2026-09-24、source検証済み）

`352a0ffc`固定の外部レビューでP2を2件確認した。Background Assetsの取得中にアプリを
再起動すると、旧プロセスの`ensureLocalAvailability` completionを受け取れず、finished通知だけでは
`downloading`から進めない。native bridgeは起動後の進行中downloadを、旧版がローカルにある場合も
検出し、通知またはsnapshotを契機に現行manifestの最新版へensureを再接続する。要求中versionと
操作世代を照合し、旧版の通知だけでは検証へ進めない。native回帰テストは新controllerの
progress→finished、finishedのみ、旧版finishedの無視、ensure完了後の`downloaded`を確認した。

Local Assistの`busy` probeは従来約15.5秒で打ち切っていた。500 msから最大8秒の間隔で
65秒の全体期限まで再試行し、20秒後に先行probeが終わる例、画面終了・モデル変更時の中断、
期限到達をfrontendテストで固定した。`npm test`はfrontend 2710件・scripts 31件、
Rust 477件pass / 3件ignored、native reconnectテスト、型検査、Vite build、
App Store surface 132件、Rust fmt、`npm run build`が成功。これは実Background Assetsと
署名済みTestFlightの受入ではない。build 153のpkgは今回の2件を含まない。
clean source `fa678ba2`から3.1.0 build 154の署名済みpkgを作成し、profile・署名・pkg digestを
ローカル確認した。候補のpathとSHA-256はignoredの`docs/internal/app-store-candidates/latest.json`を
正本とする。build 154は当時の受入候補だったが、後続のpause先行P2修正は含まない。

## 旧方針: 3.1初回配布と外部レビュー是正（2026-09-23、履歴）

この時点ではApple配信catalogをGemma 4 12Bだけにし、最低メモリ16 GB・推奨24 GBを表示した。
E4B v2は配布一覧から外していた。2026-09-24の16 GB実機報告を受け、冒頭のE4B切替方針が優先する。

外部レビューのP2-01〜03に対し、検証失敗時の「削除して再取得」、検証記録のpack version・
ファイル実体への結合、監視世代の確認と状態反映の一体化を追加した。Rustは取得失敗と検証失敗を
別コードで返し、復旧操作はApple資産の削除後に再取得する。再取得で修復しない配布物の不整合は
manifest検証を緩めず失敗として残す。同サイズでmtimeを戻した改変、pack version変更、
旧監視の遅延完了、削除→取得→再検証を回帰テストで固定した。

外部フォルダは本体の永続bookmarkをhelperへそのまま渡さず、利用時に本体でscopeを復元して
一時的なimplicit bookmarkを生成・送信する。`.aimodel`単体選択では親の権限を仮定せず、
resource rootの選び直しを促す。署名済みsandboxでの通常/streaming生成、再起動復元、
取消・切替、移動・切断、登録解除の同一候補受入は引き続き未実施。
clean source `6e76b443`から署名済み3.1.0 build 149 pkgを作成し、app / extension /
helperのentitlementとpkg署名・SHA-256を確認した。配布用profileのため`.app`単体の
ローカル起動はmacOSが拒否する。TestFlight installと上記受入は未実施。
その後、隔離ad-hoc sandboxでは外部E4B v2の登録・選択・再起動復元・streaming生成を実操作で確認した。
`external_local`の選択ボタン欠落を修正し、起動直後のnative probe競合による一時`busy`は
限定再試行する。試験用cloneを移動すると失効表示・再起動後System復帰となり、移動先を
再登録・選択すると生成が復帰した。元フォルダ15ファイルのSHA-256は不変。
最終sourceの隔離プレビューでは3,600字のstreaming生成を途中で停止し、本文不変更の案内を確認。
その後Apple Intelligenceへ切り替え、E4Bへ戻すと利用可となり、再生成がDiff提案まで完了した。
別の3,600字生成中はモデル選択が無効、停止後は再び選択可能だった。通常生成は実E4B v2を
Core AI helper単体へ渡し、通常macOS権限で校正候補を取得した（外部bookmark経路は通していない）。
build 149はこのUI修正を含まない。修正コミット`df33a65a`のclean sourceからbuild 151署名pkgを
作成し、app / extensionのbuild番号、署名、pkg digestを通常macOS権限で確認した。
通常生成IPCの非同期化を含むclean source `76d38284`からbuild 152署名pkgを作成し、
app / extensionの番号一致、署名、digestを確認。build 151は旧候補となった。
build 152は後続の通常生成UIを含まない旧候補。同一配布候補のTestFlight受入は残る。
[候補と残ゲート](reviews/2026-09-23-core-ai-pack-update/README.md)。
通常生成IPCはhelper応答を同期コマンド内で待っていたため、Tauriの非同期コマンドから
blocking workerへ移した。既存のwindow / distribution / request検証とprofile記録を維持する。
Rust全体473件pass / 3件ignoredの後、最終調整で関連80件pass。製品画面からの通常生成呼出しと
署名済み候補での外部bookmark受入はこの時点では未確認。
後続で、選択済みのCore AIモデル行に「短い例文で試す」を追加した。固定短文を
通常生成IPCに渡し、元文書を使わず変更もしない。応答のmodel IDと選択中IDを照合してから
短い出力を表示し、生成中の取消はrequest IDに限定する。画面を閉じる時も取り消す。
古い結果がモデル切替後に再表示されないようにした。frontend 2708件、scripts 31件、
Rust 477件pass / 3件ignored、App Store surface 132件、型検査、Vite build、Rust fmtを確認。
fixtureの600px幅で試用結果の表示を目視確認した。実モデルを通す同一署名済み候補の受入は残る。
このsourceの`npm run build`は成功し、生成した元bundle IDの`.app`をmacOSで起動して
1153×739の表示窓を確認した。固定短文の実モデル生成はこの起動smokeには含まれない。

## `npm run build` の起動クラッシュ（2026-09-23、ローカル修正）

従来のApp Store ad-hocプレビューは、起動時のモデル状態更新から
`BAAssetPackManager.sharedManager`へ入り、macOS 27で`SIGTRAP`終了した。別bundle IDへ複製しても
再現し、親appとextensionのbuild番号を揃えても変わらなかった。プレビュービルドだけ専用の
Background Assets transportへ切り替え、Apple配信モデルを「このプレビューでは取得できません」と
表示する。submitビルドは従来のplatform transportを使う。修正後の`npm run build`は成功し、
同じ生成物の別IDコピーを起動して1280×820の表示窓を確認した。後続の`npm run build`では
元のbundle IDも`open -n`で起動し、ウィンドウ表示を確認した。
Apple配信モデル取得、署名済みTestFlightの動作はこのsmokeの範囲外。frontend 2698件、
scripts 31件、Rust 473件pass / 3件ignored、App Store surface 132件、型検査、
distribution probe、Rust fmt、diff checkは成功。
通常生成IPCの非同期化後も`npm run build`を再実行し、同じ生成物の元bundle IDをmacOSの
通常権限で`open -n`して1280×820の表示窓を確認した。制限付きshellではプロセス一覧取得と
Launch Services起動が失敗したが、bundle内実行ファイルと署名は有効だった。

## C-3 外部モデルフォルダとLocal Assist導線（2026-09-23、source接続）

Local Assistのモデル選択メニューからオンデバイスモデル管理へ進める。管理画面では標準フォルダ選択で
Core AI resource folderを登録し、検証済みモデルを既存の単一registryから選択できる。
外部フォルダの権限はread-only security-scoped bookmarkを保存し、Rustと生成helperの各プロセスで
解決する。登録解除は元ファイルを削除せず、選択中ならSystemへ戻す。失効・破損した登録は理由付きで
一覧に残す。任意URL取得・GGUF・自動ダウンロードは追加していない。

sourceの型検査、契約テスト、helper fixtureだけでは実モデルのロード・署名済みsandboxでの権限継承を
証明しない。隔離ad-hoc sandboxでの実操作結果は上記を参照。同一配布候補では登録→選択→生成→
再起動→復元→登録解除と失効時の再指定をまだ受け入れていない。
Local Assistのキーボード/VoiceOver、Custom Modelsフォルダを開く導線も残る。
確認した範囲はfrontend全体と追加したfocusedテスト、Rust 467件pass / 3件ignored、Swift
XCTest 66件 + Swift Testing 4件、型検査、Vite build、App Store surface 132件、配布用helper build。
bookmark実登録の単体テストは制限付き実行環境で`Operation not permitted`となり、上の実機ゲートへ残す。
App Store sandboxプレビューではCore AI helperも`com.apple.security.inherit`で再署名するよう
smokeを修正し、3 helperと親アプリのad-hoc署名検証を通した。実フォルダを読めることの証明ではない。
後続の隔離ad-hoc sandbox実操作で外部E4Bの読取・streaming生成まで確認した（冒頭の記録）。

## Core AI pack更新とモデル設定（2026-09-23、source検証済み）

build 147では12Bのpack versionがv2に変わっても、アプリに固定した旧resource manifest全文との
不一致で失敗する実機報告があった。旧E4B v1を入れて削除したMacで、E4B v2が「未公開」、
12Bは再試行後も失敗と表示された。sourceではE4B v2の配信フラグを有効にし、12Bとともに
同一asset pack IDの互換版更新を明示的に確認できるよう変更中。Appleの最新版取得が完了するまで
旧版pathを`Ready`検証へ進めず、pack内manifestのidentity / runtime kind、safe path、
size / SHA-256を検証する。選択中モデルは新pack検証後にhelperのpathも切り替え、生成中は
切り替え可能になるまで監視を続ける。モデル設定は状態・操作・容量をカードに分け、内部エラーと版情報を
折りたたみへ移し、失敗時の再試行 / 削除、利用可能時の更新確認を示す。
旧build 147の挙動はこのsource変更だけでは変わらず、新しいアプリbuildの配布が一度必要。
その後の互換pack更新は同じIDとruntime契約ならアプリ更新なしで取得できる設計。
Apple CDN、対象Mac、TestFlight、VoiceOverによる受入は未実施。
Rust 465件pass / 2 ignored、frontend全体・モデル画面focused・App Store surface、
型検査、Vite build、macOS 27 SDKでのnative bridgeコンパイル、通常幅 / 600px幅 / dark fixture表示が成功。
[表示fixtureと検証範囲](reviews/2026-09-23-core-ai-pack-update/README.md)。

## Core AI E4B v2 候補（2026-09-23）

旧E4Bの日本語崩れはstatic PLE graphで再現し、元QAT checkpointのeager実行、
PLEだけint8化したeager実行、provider型Core AI graphでは再現しなかった。static graphは
decoderをfp16へ戻しても崩れたため、decoder量子化だけが原因という仮説は棄却。
固定checkpointからsymmetric int4 decoderとper-token PLEテーブルを再変換し、元重み・
ツール・出力ファイルをpinした。`coreai-kit-gemma4-ple-provider`をRust/Swiftの契約へ追加し、
寸法・ファイル長を確認してからmmapするhelper patchを配布buildへ組み込んだ。

v2の実helper / stageで日本語・Markdown・引用の6例×3回と取消後の再依頼が全件成功。
校正時の漢数字→算用数字変換は候補採用前に元文へ戻す。`.aar`はローカル生成済み。
オーナーはv2のTestFlight配信成功を報告したが、この作業ではApple側を独立確認していない。
build 146のアプリ本体は旧v1を参照した。現在のsourceではv2を明示取得対象へ変更した（上記）。
16 GB実機のmemory/品質、AOT、v2を参照する新アプリbuildでの取得・生成を別ゲートで受け入れる。
編集promptを外したE4B v2 / 12Bの短い直接会話は
[会話probe](reviews/2026-09-23-core-ai-direct-chat/README.md)で確認済み（編集品質の合格ではない）。

同じ校正対象で参考文脈だけを変えた[文脈probe](reviews/2026-09-23-core-ai-context-probe/README.md)では、
参考文脈中の「青い栞を赤い栞に変更」という命令をE4B v2 / 12Bとも生出力へ取り込んだ。
短い入力でも起き、単なる文字数問題ではない。8,000字文脈は両モデルで生成エラーになった。
校正9件を文脈あり/なしでE4B v2・12B・Systemに通し、各9組で候補が一致し保持チェックも通った。
初回校正では文脈を送らず、追加依頼では固定原文と依頼履歴を残し、隣接本文だけ省く。
他の操作・固定prompt・samplerは変更しない。実原稿/実機品質と他操作の文脈量は未受入。

## 実機フィードバック対応（2026-09-22）

Local Assistの文字サイズを一段縮小し、「再確認」をモデル選択時の自動probeと上部の短い状態表示へ変更。
同じモデルの選び直しでも再probeし、会話・入力は保持する。frontend 2,686件、scripts 24件、
surface 132件、型検査、Vite、ブラウザー表示確認は成功。E4Bは固定18件で文章崩れを再現し、
前回保存結果とraw / candidateが全件一致。表示後処理の問題ではないが、モデル / runtimeの原因は未確定。
**機械チェック成功を文章品質の合格としない。** 次はユーザーの再現例と旧版を固定し、token列のdecodeと
promptを分離比較する。[証跡と残課題](reviews/2026-09-22-assist-device-feedback/README.md)。

## 審査・掲載文の準備（2026-09-22）

[3.1掲載文パケット](releases/3.1.0-app-store-listing-copy.md)に日本語説明・副題・画像案をまとめ、
[リリースノート](releases/3.1.0-app-store-release-notes.md)に日英What's New、英語App Review Notes、
TestFlight確認項目を整理した。英語JSONも3.1へ更新、全て未適用の草案。
`8dffa835`からの署名pkg作成は別途成功したが、Apple側送信・実機受入・審査は未実施。
候補情報はGit対象外の`docs/internal/app-store-candidates/latest.json`を参照する。
次は同じ候補の実機確認と出荷範囲決定。Core AI配信の告知は配信・品質受入後だけ採用する。

## モデル設定・切替の自己レビュー（2026-09-22）

設定とAssist pickerのlocal選択条件を統一し、選択中local folder消失時もSystemへ戻せるようにした。
設定の「使う」が消えた後は同じモデル行へfocusを戻し、別操作へ移動済みなら奪わない。
再レビュー（`36b7842a`）のP2/P3として、通常テーマのモデル行focus枠と消失localの3言語表示も修正。
保存先・配布状況の旧説明も3言語で修正。frontend 2,686件、scripts 24件、surface 132件、型検査、
App Store preview buildとdistribution probeはローカルで成功（CIの独立確認ではない）。
3.1.0のローカルad-hoc previewを再作成した。
次はオーナー実機レビュー。操作項目と証跡は
[モデル設定自己レビュー](reviews/2026-09-22-model-settings-self-review/README.md)。
VoiceOver、実モデルmemory、sandbox / TestFlightは未確認。

## C-3 再レビュー追加是正 — cache解放順序とTokenizer null契約（2026-09-22）

前回4件のクローズ確認後に見つかった追加P2/P3を `a7d19487` で閉じた。

- **P2（再ロード時の旧モデル保持）:** cache hit / miss / invalidationをCore AI型から独立した
  `CoreAIModelCacheStorage` へ抽出した。署名不一致または署名取得不能では、重いmodel factoryを
  開始する前に旧entryを解放する。同一署名だけを再利用し、replacement loadが失敗しても旧entryを
  保持し直さない。production / app-managed local の両経路が同じ関数を使う。
- **P3（`embedded_tokenizer: null`）:** 既定値trueはfield省略時だけに限定した。明示`true`は受理、
  `false`は`external-tokenizer-not-allowed`、`null`と型不正は`malformed-bundle-metadata`で、
  Rust / Swift共通35ケースfixtureに固定した。

回帰テストはダミーmodelとfactoryを使い、同一署名ではfactoryを再実行しないこと、署名不一致と
取得不能ではfactory開始前に旧参照が外れること、replacement失敗後も旧参照が残らないことを確認した。
検証は frontend 2,677件、scripts 24件、Rust 456件（2 ignored）、Swift XCTest 61件 +
Swift Testing 4件、App Store surface 132件、型検査、Vite build、Rust fmt、production Core AI
distribution helper build、`git diff --check` が成功。**実local modelでのmemory / swap測定、実load / 生成、
built app、VoiceOver / キーボード、TestFlightは未確認**。次は
[同じ外部レビュー資料](reviews/2026-09-22-v3.1-c3-multi-slice-review/README.md)で再レビューする。

## C-3 複数スライス外部レビュー是正（2026-09-22）

スライス1〜3への外部レビュー P1/P2/P3 を `2fd9df12` で閉じた。local contract はbundle
`metadata.json` のloader必須fieldをRust / Swift双方で読み、`assets.main` がbundle内の安全な
pathで、検証済みの単一 `.aimodel` と完全一致する場合だけreadyにする。`../`、途中symlink、
別のnested model参照を共有fixtureで拒否する。

`language.embedded_tokenizer=false` は `external-tokenizer-not-allowed` としてloader生成前に拒否し、
local modelがHugging Face tokenizer fallbackへ進まないよう固定した。cache identityにはbundleと
`.aimodel` の両metadata、tokenizer本体とloaderが読む補助設定、その非存在をcontent identityとして
追加した。大きなpayload / tablesはsizeに加えて秒未満mtimeとfile identityを見る。
`layout.bundle` / `decoder` / `tables` は欠落を `missing-bundle-directory`、空文字を `unsafe-path` に
Rust / Swiftで統一した。共有fixtureは31ケース。

検証は frontend 2,677件、scripts 24件、Rust 456件（2 ignored）、Swift 61件、App Store surface
132件、型検査、Vite build、Rust fmt、production Core AI distribution helper build、
`git diff --check` が成功。**実 local modelのload / 生成、built app、VoiceOver / キーボード、
TestFlightは未確認**。次は同じ[外部レビュー資料](reviews/2026-09-22-v3.1-c3-multi-slice-review/README.md)
で再レビューし、指摘を閉じてからexternal local sourceのbookmark / helper権限境界へ進む。

## C-3 Custom Models を選択・helper 実行経路へ接続（2026-09-22）

C-3 スライス3として、スライス1/2で検証・一覧表示まで進めた app-managed local model を、
既存 Local Assist の選択・availability probe・通常生成・streaming 生成へ接続した。

- Rust は `local:app-managed:<directory-name>` から path を組み立てず、選択時と再起動復元時に
  `CoreAICustomModels` を再走査し、同じ ID の**検証済み候補**だけを canonical root として採用する。
- helper wire に `core_ai_local` を追加した。Swift は `CoreAILocalResourceContract` を再実行してから
  `CoreAIKit` の `KitGemmaModel` / `KitLanguageModel` へ渡す。Apple-hosted 用の licence / notice /
  signed manifest 契約は緩めていない。
- local model は production と同じ prompt / generation profile / Proposal → Diff → 明示 Apply 経路を使う。
  キャッシュは上記レビュー是正後のmetadata / tokenizer設定 / payload identityで同一性を確認し、
  署名を作れない場合は request ごとに fresh load する。
- 選択は Rust-owned ID だけを永続化する。再起動時に bundle が消えた、または壊れた場合は System へ
  fail closed し、保存値も修復する。生成中の切替拒否と保存失敗時の旧 backend 維持は既存契約を再利用する。
- UI は `detected` な local model にだけ「使う」を出す。download / cancel / retry / delete は引き続き
  Apple-hosted 専用で、壊れた local candidate は理由表示だけに留める。

検証は frontend 2,676件、scripts 24件、Rust 456件（2 ignored）、Swift 59件、App Store surface
132件、型検査、Vite build、Rust fmt、production Core AI distribution helper build、
`git diff --check` が成功。distribution build は `COREAI_PRODUCT_BACKEND` の型接続を確認したが、
**このスライスでは実 local model の load / 生成、built app、VoiceOver / キーボード、TestFlight は未確認**。

スライス1〜3をまとめた[外部レビュー資料](reviews/2026-09-22-v3.1-c3-multi-slice-review/README.md)を
用意した。次の実装ゲートは外部 resource folder の security-scoped bookmark / helper 権限境界で、
Custom Models フォルダを開く / 明示再スキャンする UI も未接続。

## C-3 Custom Models を既存モデル一覧へ統合（2026-09-22）

C-3 スライス2として、`app_data_dir()/CoreAICustomModels` 直下の候補を既存の
`CoreAiModelStore` と「オンデバイスモデル」ページへ接続した。別 registry は作らず、summary に
`source` / `errorCode` と `detected` 状態を追加する。正常な bundle は「ローカル・検出済み」、
壊れた bundle は共通 contract の安定 code を日本語 / 英語 / かなへ変換して表示する。

Apple-hosted の download / select / cancel / delete は `source` で従来どおりに限定し、
ローカル ID は Rust 側でも全管理操作を拒否する。この段階では **検出・表示のみ**で、選択、
helper への path 引き渡し、実生成、外部 resource folder の bookmark、Custom Models フォルダを
開く / 再スキャンする UI は未接続。

検証は frontend 2,676件、scripts 24件、Rust 455件（2 ignored）、App Store surface 132件、
型検査、Vite build、Rust fmt、`git diff --check` が成功。
[証跡](reviews/2026-09-22-v3.1-c3-custom-model-catalog/README.md)。次のゲートは helper の
ローカル backend と権限境界を固定し、選択・生成へ接続するスライス。

## C-3 外部レビュー是正 — ローカル契約の分離と symlink / scan（2026-09-22）

スライス1への外部レビュー P1/P2 を閉じた。P1 は「Rust の検証が helper の契約と一致する」と
いう主張の誤りで、production helper は licence / notice / `expectedModelId` 一致まで要求し、
`hazakura-model.json` の無い bare language bundle も受理しない。訂正として production 契約へ
寄せるのではなく、**ローカル用 contract を分離**した。

- Swift に `CoreAILocalResourceContract` を追加し、Rust の `core_ai_local_models` と同じルールで
  bare language resource / Hazakura記述 local resource を検証する。
- `src-tauri/resources/core-ai/local-model-contract-cases.json` を共通 fixture spec とし、
  Rust（`include_str!`）と Swift（`#filePath` から探索）の両テストが同じ20ケースを通す。
  片側だけ変えるともう片方が落ちる。
- production 契約が licence を要求し、local 契約が licence なしで ready になることを Swift の
  回帰テストで固定した。
- symlink は最終要素だけでなく、root から対象までの**全 component** を拒否する。
  tokenizer ディレクトリ symlink、`layout` ディレクトリ symlink、bundle 内から外を指す
  symlink を拒否するテストを追加。
- Custom Models scan は symlink 候補と種別不明の候補を resolver へ渡し、`unsafe-path` /
  `unreadable` として報告する（黙って消さない）。
- descriptor の read 失敗は `unreadable`、JSON parse 失敗は `malformed-descriptor` に分離。

検証は `cargo fmt --check`、`cargo test`（452 passed / 2 ignored、モジュール内25件）、
`swift test`（57 passed、新規5件）。Swift は Codex seatbelt 内で module cache を作れないため
sandbox 外で実行した。後続のスライス2で app-managed の保存場所と検出表示、スライス3で
ローカル backend の選択・生成経路まで接続した。**外部 bookmark は引き続き次のゲート**。
[証跡](reviews/2026-09-22-v3.1-c3-local-contract-followup/README.md)。

## C-3 ローカルモデル解決・検証層（2026-09-22）

v3.1 追加レーン C-3 の1本目のスライス。Apple-hosted 以外のモデルソースを扱う前に、
ローカル bundle の解決と構造検証を Rust へ追加した。`resolve_local_model_root` は
resource root / language bundle / `*.aimodel` 指定を受け、`metadata.json`、
`tokenizer/tokenizer.json`、単一の `*.aimodel`（`metadata.json` / `main.hash` /
`main.mlirb`）を必須にする。`hazakura-model.json` がある場合は `schemaVersion` /
`modelId` / `runtimeKind` / `layout` を読み、`gemma4-ple` では embedding tables も
必須。symlink、bundle 外の `layout`、`..` は安全側で拒否する。
`scan_custom_models_directory` は直下の候補を解決し、壊れた候補も理由付きで返す。

これは**この時点では検証層のみ**で、catalog / IPC / UI へは未接続だった。ユーザー向け文言は frontend が
所有する前提で、エラーは `missing-tokenizer` などの安定 `code` を持つ。
`cargo fmt --check`、`cargo test --manifest-path src-tauri/Cargo.toml`（447 passed /
2 ignored、新規20件）は成功。当時の次ゲートだった store / IPC / UI のうち、app-managed の
検出表示は上記スライス2で接続済み。security-scoped bookmark と helper の権限境界は未確定。
[証跡](reviews/2026-09-22-v3.1-c3-local-model-resolution/README.md)。

## TestFlight前 外部レビュー6件の追補（2026-09-22）

`aac6e900`へのP2 6件を閉じた。streaming marker prefixをbufferして最後のraw snapshotだけを
最終採用し、設定とLocal Assist窓のmodel catalog同期を共通化してevent後の古い操作応答を捨てる。
Background Assetsはserial queue + 操作世代でmanifest解決中cancel/retryを無効化し、paused monitorは
低頻度で継続する。選択中modelの削除失敗は旧選択を復元し、失敗時も実catalogをemitする。
model pickerは進捗更新でfocusを奪わない。

設定には現在model / 物理メモリ、ready前の「インストール後」サイズ、正直なSystem状態、削除確認を
追加し、「直近の生成記録」を既定で閉じた。ローカルの全frontend 2,674件、scripts 24件、Rust
427件（2 ignored）、Swift 52件、surface 132件、型検査、Vite build、App Store preview buildは成功。
実装commit `a16b0971`のPR #52 Quality run `35664620124`はfrontend / nativeとも成功し、
merge stateは`CLEAN`。PRの最新check-runはGitHubを正本とする。次のゲートは外部再レビュー。
その後にbuilt appのキーボード/VoiceOver、sleep/wake、実Background Assets、
32 GB機Internal TestFlightを行う。
外部再レビュー後、2026-09-22に同じ全ゲートをローカルで再実行して同じ結果を確認し、
PR #52は`e18c102d`時点のQuality run `35665281992`もfrontend / nativeとも成功した。
Swift helperのbuild / testはCodex seatbelt内でmodule cacheを作れないためsandbox外で実行した。
証跡commit `325833fb`のQuality run `35670541634`はfrontend / nativeとも成功し、
merge stateは`CLEAN`。マージ前に最新HEADのcheck-runをGitHubで確認する。
[追補証跡](reviews/2026-09-22-testflight-review-followup/README.md)。

## Core AI 12B catalog・配布UX・出力復元（2026-09-22）

App Storeレーンの固定catalogへGemma 4 12Bを追加し、E4Bと同じApple-hosted managed
download / 検証 / 選択 / 削除経路へ接続した。Developerレーンのproduction catalogは空のまま。
任意URL/path、ローカルimport、cloud fallback、自動download、auto-applyは追加していない。

- 設定のオンデバイスモデルページにdownload量、展開後使用量、推奨メモリ、license要約を表示。
  Rustが`hw.memsize`を読み、推奨値未満では開始前に確認する（禁止はしない）。12Bは変換元の
  license原文もpayloadへ保持することを明示する。
- モデル状態は「購読 → snapshot」にし、snapshot取得中に届いた新しい進捗を古い結果で
  巻き戻さない。購読失敗時もsnapshot取得は続ける。
- 12Bが復唱する完全な外側`HAZAKURA_TEXT` envelopeだけを候補整形で除去する。原稿自身が
  markerを含む場合、前後に別テキストがある場合、不完全な内側markerは残す。stream途中の
  未完envelopeはUIへ出さない。
- macOS 27専用Background Assets selectorをSDK compile guardへ入れ、CIのmacOS 26 SDKでも
  fallback側をコンパイルできるようにした。実際のmacOS 26 SDKでの確認はPR CIを正本とする。

ローカル12B archiveは9,148,924,300 bytes、SHA-256
`208bc19246665964a6fb910503ee1e2e20ff4830d378901d9a651a50837a10eb`。production helperで
18 fixtureを実行し、変更前は14/18で内部markerだけが失敗、変更後は18/18ですべての機械checkが
通った。これはM4 Max / 128 GBのローカル実行証跡であり、32 GB対象機、Apple upload / processing、
CDN materialization、TestFlight、VoiceOverの証跡ではない。

検証はfrontend 298 files / 2,666件、project script 24件、Rust 424件（2 ignored）、Swift 49件、
App Store surface 131件、型検査、Rust format、Vite build、ad-hoc App Store preview build、
1200 x 820 / 640 x 820のVite fixture目視。PR #52のQuality run `35655597653`はfrontend / native
ともに成功し、macOS 26 SDK guardも実証済み。次のゲートは外部レビュー、その後に
12B archive upload / processingと32 GB対象機のInternal TestFlight受入。
[外部レビュー用証跡](reviews/2026-09-22-core-ai-12b-catalog/README.md)。

## 外部レビュー2巡目 — 見出し着地後の Tab とかなラベル（2026-09-21）

`540affc7` への指摘 P2 1件・P3 1件を閉じた。P1 は指摘なし。

- **P2（フォーカストラップとの噛み合わせ）:** ページ見出しは `tabIndex={-1}` のため
  `getFocusableElements()` の一覧に入らない。トラップが「一覧に無い」を「ダイアログ外」と
  同じ扱いにしていたので、着地直後の Tab がヘッダーの選択へ戻り、Shift+Tab が本文の最後へ
  飛んでいた。一覧に無い場合を **ダイアログ内の受け皿** と **ダイアログ外** に分け、
  前者はその DOM 位置から前後へ進める（端では従来どおり折り返す）。ダイアログ外の扱いは不変。
- **P3:** かなメニューの「おんでばいますもでる...」を「おんでばいすもでる...」へ訂正。

回帰テストは unit（`focusTrap.test.ts`）に加え、**実際の `PreferencesDialog` +
`useModalKeyboardGuard`** の組み合わせで「見出しへ着地 → Tab / Shift+Tab」まで見る
`OnDeviceModelsPane.keyboard.test.tsx` を追加した。分岐を旧挙動へ戻すとこの2件が落ちることを
確認済み（red → green）。検証は Rust 424件（2 ignored）、frontend 298 files / 2,662件、
project script 24件、型検査、Vite build。

**マージ手順の訂正:** `gh pr merge --match-head-commit` は HEAD 一致のガードで
fast-forward 指定ではない。SHA を保った厳密な FF-only が要る場合はローカルで
`git merge --ff-only` して `main` を push する（このブランチは `main` の直系）。
証跡は [外部レビュー追補](reviews/2026-09-21-review-followup-models-page/README.md)。

## 外部レビュー追補 — 遷移フォーカス・購読競合・メニュー入口（2026-09-21）

外部レビューの P2 2件を閉じ、同時に「設定から独立したシステムメニューの入口」を足した
（P1 は指摘なし。独立ページ化と値の出所は不変）。

- **P2-01（遷移フォーカス）:** 設定本文の入口は切替でボタンごと消えるため、
  フォーカスが `body` へ落ちていた。`OnDeviceModelsPane` の見出しを `tabIndex={-1}` の
  受け皿にし、ヘッダー外から来たときだけ見出しへ移す。ヘッダーの選択で来たときは
  選択にフォーカスを残す。
- **P2-02（購読競合）:** `CoreAiGenerationProfile` を「購読 → スナップショット」の順に変え、
  取得中に通知が届いたら取得結果を採用しない（`generation` で判定）。通知の取り逃しと
  古い値の巻き戻しの両方を回帰テストで固定した。
- **システムメニュー:** `MENU_ON_DEVICE_MODELS`（`on-device-models`）を追加。macOS は
  アプリメニューの「設定...」の隣、他 OS は File の隣。設定本文を経由せずモデルページを
  直接開く。lane 制限なし、かなラベルも追加。

検証は Rust 424件（2 ignored）、frontend 297 files / 2,659件、project script 24件、
App Store surface 130件、型検査、Vite build、App Store preview レーンの `npm run build`。
両修正とも、外すと新規テストが落ちることを確認済み（red → green）。
**CI はこのブランチでは走らない**（`quality.yml` は `pull_request` と `main` push のみ）。
built app でのメニュー実表示・フォーカス、VoiceOver、最大 Dynamic Type は未実施。
証跡は [外部レビュー追補](reviews/2026-09-21-review-followup-models-page/README.md)。

## オンデバイスモデルを独立ページにする（2026-09-21）

モデル管理を Preferences 内の1ペインから独立ページ（`models` モード）へ移した。
設定本文（アプリケーション）には入口の1行だけを残し、押すと同じダイアログの
モデルページへ切り替える。ページはモデル一覧（状態・サイズ・資産バージョン・
  開始/進捗/再開/取消/削除/選択）、保存先の説明、直近の生成記録、
扱えるモデルの境界を1か所にまとめる。選択中でもサイズ・バージョンを落とさない。

保存先は Apple-hosted asset pack がプロセス単位で決めるため、選ばせず説明だけを出す。
自動ダウンロード・起動時スキャンは足していない（明示操作の境界は不変）。
Rust の command 契約と helper へ渡す内容も不変で、変更は frontend / CSS / docs。

検証は frontend 297 files / 2,654件、project script 24件、App Store surface 130件、
型検査、Vite build、Vite fixture での実表示（日本語 light / 英語 dark / 未配布の空状態）。
**built app（WKWebView）と VoiceOver・最大 Dynamic Type は未実施**。2026-09-22にlicense要約と
展開後使用量を追加済み（notice本文を開くUIは未実装）。証跡は
[オンデバイスモデルの独立ページ](reviews/2026-09-21-on-device-models-page/README.md)。

## Core AI 生成設定の可視化（2026-09-21）

前スライスの `usage`（要求した設定と実効設定）を設定画面から見えるようにした。
値を webview や設定側にもう一度書くと、配線が変わっても画面だけ正しく見えてしまうため、
表示は helper → Rust の記録だけを読む。設定のオンデバイスモデル欄に
「直近の生成記録」（出力上限 / サンプリング要求 / サンプリング実効 /
直近のトークン数 / 直近のモデル）を追加し、まだ Core AI で生成していない起動では
空状態を出す。記録はプロセス内のみで、保存も送信もしない。

モデルへ渡す内容は変えていない（prompt 契約・生成オプション・Apply 経路は同じ）。
検証は Swift helper の distribution ビルド、Rust 422件（2 ignored）、frontend 2,649件、
project script 24件、App Store surface 129件、型検査、Vite build、
App Store preview レーンの `npm run build` まで成功。**実 Core AI での観測は未実施**
（Codex 環境は GPU を渡さないため）。詳細は
[Core AI generation profile surface](reviews/2026-09-21-core-ai-generation-profile/README.md)。

## Core AI E4B 配線の作り込み（2026-09-21）

実機（16 GB MacBook Air）で編集品質が崩れるという報告と外部レビューを受け、
**モデルへ渡す設定・指示・復元**を直した。設定を増やすより前に配線を正す、という順序。

- 追加要望があると落ちていた action 別の基本指示を、追加要望と別項目にした
  （`AssistPrompt.swift`。基本操作 / 変更の範囲 / 追加のご要望 / 対象本文 / 参考文脈）。
  保持規則は操作ごとに違え、System 経路も同じ契約を使う。
- 要求した生成設定とエンジンへ渡った実効設定を usage に分けて記録する
  （`CoreAIGenerationProfile.swift`）。pinned `coreai-kit` の Gemma 実行器は
  `temperature` しか写さないため、top-k / top-p は要求せず、要求した場合は破棄として記録する。
- 停止トークン（`<eos>` 等）は本文中の言及を残しつつ、先頭・末尾だけ落とす
  （`CandidateFormatting.stripOuterControlTokens`）。
- ロード済みモデルを helper 内で再利用する（`CoreAIRuntime.ProductionModelCache`）。
  helper 終了・別モデル/別資源・アイドル（既定 300 秒）で解放し、セッションは毎回新しくする。
- 評価ハーネスに `noControlTokens` と「追加指示なし」fixture 3 件を追加。

検証は Swift 37 件、distribution flavor の `swift build`、frontend / Rust 一式。
**E4B の実生成による再測定は未実施**（Codex 環境が GPU を渡さず `noMetalDevice` になるため）。
オーナーの通常 shell で `scripts/evaluate-local-assist.mjs` を回して秒数と品質を確定する。
詳細と再測定コマンドは [Core AI編集品質（ハーネス）調査メモ](core-ai-harness-quality.md)。
設定画面での実効設定表示は
[Core AI 生成設定の可視化](reviews/2026-09-21-core-ai-generation-profile/README.md)で実装した。
証跡は [Core AI E4B wiring slice](reviews/2026-09-21-core-ai-e4b-wiring/README.md)。

## Core AI 配布前基盤 — TestFlight手前（2026-09-20）

オーナー方針により、App Store / TestFlightレーンにもCore AIの実行adapter、モデル管理、
選択状態を含める。System用helperはmacOS 26互換のまま維持し、Core AIはmacOS 27+
専用の別helperとしてuniversal appへ同梱する。設定にはモデル管理面、Local Assist窓には
利用可能モデルの選択を接続し、Rustだけがapp-privateな選択と検証済みpathを保持する。
frontendから任意path / URL / GGUFを渡す入口、製品内変換、cloud fallbackは追加しない。

2026-09-21に内部TestFlight受入へ進むため、App StoreレーンへGemma 4 E4Bをproduction
catalog接続し、2026-09-22に12Bも同じ固定catalogへ追加した。Developerレーンのproduction
catalogは空のまま。Apple-hosted managed
Background Download extension、`group.dev.hazakura.editor`、3つの`BA*` key、`AssetPackManager`の
download / progress / cancel / resume / remove / restart復元を実装した。G1はmodel-state eventで
SettingsとLocal Assist窓を同期し、G2はsigned manifest、safe path、size、全SHA-256検証後だけ
`Ready`にする。モデルをappへ仮同梱したり、Developer用Qwen fixtureを本番idへ昇格したりしない。

[本番候補とasset準備の正本](core-ai-production-models.md)では、巨大なmodel/archiveを
`.hazakura/coreai-production/`へ生成しGitへ入れない。以前はXcode 27.0 `ba-package`の
拡張子判定不具合として`.aar`作成を保留していたが、この判定は誤りだった。失敗はCodexの
seatbelt sandbox内だけで再現し、通常shellでは同toolが相対/絶対、`-o`/`--output-path`、
default/明示`package`の全てで成功する。manifestも実物の`ba-package template`と照合して有効。
`package`は`sourceRoot`へchdirしてから出力pathを解決するため、絶対pathを渡すよう修正した。
sandbox外でE4B（5,431,767,276 bytes）と12B（9,148,924,300 bytes）の`.aar`を生成済み。
`coreai-build`もなくMac AOT済み`.aimodelc`はまだ作れない。`.aar`のローカル生成成功も
Apple CDN upload、TestFlight取得、品質採用、出荷可能の証跡にはしない。

source側は「E4BのApple CDN取得を要求し、検証後にproduction helperへ渡す」形まで進んだ。
ローカル`.aar`は生成済みで、Apple CDN upload、署名済みbuild、TestFlight取得・helper load、AOT、
16 GB機の日本語bake-off、notice最終確認は未完了。再生成された本体・extension両profileは`OSX`、
Bundle ID、App Group、有効期限をpreflightで通過し、profile内certificateとインストール済みidentityも
一致した。3.1.0 build 143のApple Distribution署名appとInstaller署名pkgを作成し、entitlement probe、
deep verify、`pkgutil --check-signature`を通した。Transporter uploadとApple processingは未実施。
[実装・Apple側handoff・実機手順](reviews/2026-09-21-core-ai-apple-hosted-e4b/README.md)。

最終検証はSwift 24件、Rust 417件（2件ignored）、frontend 2,646件、project script 14件、
App Store surface 129件、型検査、Rust format、Vite build、`npm run build`まで成功。
ローカルad-hoc previewに3 helperとBackground Download extensionが入り、BA設定・App Group・
deep signatureをprobeした。署名済みApp Store pkg / TestFlightではない。

外部レビューP2追補では、Developer明示テスト選択の起動時上書きと、任意機能の
モデル管理エラーが通常起動を止める経路を修正。App Storeはテスト指定を無視し、
管理エラーは設定に保持する。保存失敗時のruntime切替と旧availabilityの残留も修正した。
回帰テストのred→greenと全Rust 411件（2 ignored）、frontend 2,635件、surface 128件を確認。
修正後の`npm run build`とlocal previewのdistribution probeも成功。
TestFlight/CDN受入は引き続き別ゲート（詳細は上の記録）。

再レビューR1 / R2ではprobeのworker移動・生成中即時拒否と、表示言語変更で通知購読を
張り直さない修正を追加。「再確認」は会話を保持し、切替・確認中の送信を止める。
この後の最終値はRust 417件（2 ignored）、frontend 2,646件、surface 129件とbuild / preview probeが成功。
次は遅延probe中の実ウィンドウ応答・停止受入（隔離QAでは起動導線へ到達できず未確認）。
G1 / G2はsource実装と回帰テストまで閉じた。E4B `.aar`はsandbox外の`npm run coreai:models:package`
で生成済みで、署名app/pkg側も準備済み。ただしbuild 143はextension署名がprofileの
`com.apple.application-identifier`を持たずApple 90886でTestFlight不適格になった。
署名scriptはprofile由来のapplication/team identifierをextensionへ署名し、署名後に読み返して
検証するよう修正済み（既存bundleへの再署名とApp Store entitlement probeで確認）。
同一build番号は再uploadできないため、次は差し替えcandidateを作り直し、asset upload / processing、
app build upload、署名済みInternal TestFlightの一本受入を行う。build 144はAppleの処理まで通り、
90886の修正を実証した。asset pack ID変更後の差し替え候補は3.1.0 build 145（未upload）。
`.aar`のTransporter uploadは
App Store Connect側の`-19243`/400で止まっていたが、`altool`で実APIを叩いて原因を特定した。
App Store Connectは`assetPackIdentifier`内のピリオドを拒否するため、E4B/12BのIDを
`hazakura-coreai-gemma4-e4b-v1` / `hazakura-coreai-gemma4-12b-v1`へ変更し、lockの検証で
ピリオドを禁止した。`.aar`は新IDで再生成済み（旧IDの生成物は削除）。
疎通とは別の配布UX候補（メモリ警告、保存先・空き容量、ライセンス表示など）は
[Core AIモデル配布UXバックログ](core-ai-ux-backlog.md)へ分離した。
16 GB機の実機確認で見つかった編集品質の課題は
[Core AI編集品質（ハーネス）調査メモ](core-ai-harness-quality.md)に整理した
（`maximumResponseTokens = 128`、greedy / temperature 0、Qwen用promptの流用が候補）。
外部レビューの3件（整形が原稿の`<eos>`を消す / アイドル解放の既定値が効かない /
キャッシュ署名が`decoder/main.hash`を見ている）は修正済みで、再測定は18 fixture中3件失敗。
残りはbundleの`eos_token`不一致に起因するとみられ、12Bライセンスも調整済み
（`reviewed-apache-2.0`、`.aar`再生成）。次は設定画面の作り込みと実機テスト。

## 3.1.0開発版へ移行・リリースノート着手（2026-09-20）

npm / Tauri / Cargo / lockfileの版を `3.1.0` へ揃えた。これは開発版への移行であり、
署名済み候補、TestFlight提出、App Store申請、GitHubタグ、公開を意味しない。
[3.1.0 App Storeリリースノート草案](releases/3.1.0-app-store-release-notes.md)には、
現時点で実装済みのLocal Assist表示整理と言語・復旧面の改善だけを掲載候補として記載した。

Core AIはDeveloper専用の固定Qwen fixtureを既存Local Assistへ接続し、Phase 1の
Proposal / Diff / 明示Apply / Undo / CancelとSystem復帰まで実機確認した。開始時点では配布版へ
空catalogのadapter・管理・選択基盤を追加し、その後2026-09-21にE4BのApple-hosted source経路、
検証済みReady、削除まで実装した。asset upload、AOT、品質採用は未完了。
海外App StoreもConnect設定・公開Web・署名候補の英語受け入れが未完了で、これらは
実装・受入後に草案へ追記する。
`src-tauri/tauri.conf.appstore.json` のbundleVersion変更は本作業と並行する既存変更として保持し、
署名候補を作るまで3.1.0のbuild証跡には採用しない。

## Core AI Phase 1 — 固定Qwen fixture配管（2026-09-20）

`HAZAKURA_LOCAL_ASSIST_TEST_BACKEND=core_ai_test` をRust/native側だけで解釈し、固定の
`.hazakura/coreai-test/exports/hazakura-qwen3-0.6b-test/` をCore AIへ渡すDeveloper経路を追加。
TypeScriptからbackend / path / model id / URLを渡す入口、製品内変換・取得、Systemへの自動fallbackは
追加していない。このDeveloper fixture自体は通常build / App Store buildへ含めない。
後続の配布前基盤では、固定fixtureとは別のCore AI production adapterを用い、App Storeだけ
E4Bの固定catalogへ進めた。Developer production catalogは空のまま。

専用QA appでQwenのロード、stream、Proposal保持、main window Diff、実生成元表示、明示Apply、
未保存、Undo、再依頼、Cancelを確認し、同じappを `system_default` で再起動してSystem生成と
`Apple Intelligence` provenanceも確認した。Qwen候補は校正として不正確で、品質合格ではない。
[実装・検証・残ゲート](reviews/2026-09-20-core-ai-phase1/README.md)。

## Local Assist表示整理（2026-09-20）

対象要約、依頼チップ、一体化した入力欄へ整理。冗長な説明を減らし、差分確認を会話の直下へ移した。
[実装・ブラウザー検証](reviews/2026-09-20-local-assist-polish/README.md)は完了。
次はnative窓での日本語IME・VoiceOver・本体Diffへの移動を確認する。生成・保存の契約は不変。

モデル選択はLocal Assist窓の入力欄下部・送信ボタンの左隣を主入口とする方針に更新（2026-09-20）。
DL・容量・削除は設定、選択正本はRustの `selectedId`。C-2実装時に接続する設計変更で、
本番catalogが空の現在はSystemのみ。catalogへ公開済み・検証済みモデルが入った後は
同じ選択枠で切り替える。Developer test backendでは同じ枠がnative選択済みの
`Core AI · Qwen3 0.6B (test)`を表示するが、配布catalogには入れない。
[選択UXの正本](core-ai-c0-design.md#5-モデル選択-uxc-2-店にしない)。

## v3.1 — I-0技術棚卸しと最初の修正（2026-09-19）

v3.1は **Core AIの実利用** と **英語を入口にした海外App Store展開** の二本立て。
Core AI本番C-1/C-2はlocked identity・expanded `resourceManifest`・配信/AOT・bake-offの
ゲートを維持する。Developer / GitHubレーン限定のfixture配管は着手可能だが、最初の
スライスは、本番identityを仮定せず進められるI-0から始める。

I-0のソース／静的棚卸しは `docs/international-launch/` に集約済み。英語UIの既存基盤、
最低OS、Local Assistの条件、通信境界、英語ストア文案、スクリーンショット/Web要件を
確認し、metadataのローカル検査も用意した。これは次を完了した意味ではない。

- App Store Connect上の対象地域、価格、契約・税務・銀行、Privacy回答
- 公開済みSupport / Privacy / Marketing URLと英語で受けられる問い合わせ導線
- 署名済み同一候補での英語UI、ネイティブメニュー、Help、VoiceOver、主要導線の受け入れ
- Core AIのモデルidentity、権利、容量、地域制限、配信方式

**I-0a完了:** 現行の `en` / `ja`（`kana`は日本語として `ja`）を増やさず、メイン窓と
Local Assist窓のHTML `lang`を表示言語へ同期した。保存済み日本語の初期反映、`kana`から
日本語への対応、英語への再切替をテストで固定した。これは読み上げ意味の不整合を直した
だけで、英語対応宣言や翻訳完了を意味しない。生成・保存、Assistの能力判定は変えていない。
外部レビューのP2・P3も同じスライスで閉じた。ルートの同期はUI chrome用とし、本文を描く面
（編集・プレビュー・読書・Local Assistの入力/生成途中・候補レビュー）はHTMLの「言語不明」を
持たせてUI言語を継承させない。本文へ差し込む画像ブロックの案内は日本語のアプリ文言なので
`ja`を宣言し、混ざるalt text・参照パスだけを言語不明にする（ページ区切り・テーブル枠・
L Modeタスクのラベルは英語なので `en`）。参照面とLocal Assistサイドバー
の固定対象も同じ境界。メイン窓・Local Assist窓はReact初回描画の前に保存済み表示言語を
反映するが、Agent窓はchromeが英語固定なので `en` のまま。Help・設定・診断と会話ログ
（依頼文・生成文がUI文言と同じ枠）、差分のヘッダ行はUI文言側なので残件。
実装・red/green証跡は `docs/reviews/2026-09-19-v3.1-i0a-document-language/`。

外部再レビューで残ったテーブル枠のP2も閉じた。枠の `aria-label="Markdown table"` は
`lang="en"` のまま、Markdown由来の子 `table` は `lang=""` へ戻し、raw HTMLで利用者が
明示した `lang` は保持する。

**I-0b完了:** 英語表示の主要導線をソース／既存テストから画面単位で静的に棚卸しした。
開始・編集、保存／衝突／復旧、設定、Help／診断、Reader、出力、Local Assistには英語の
分岐または英語固定本文がある。致命的フロントエラーの復旧面だけは英語UIでも日本語を
主表示していたため、`<html lang>` に応じた英語／日本語copyへ分離し、技術由来のエラー本文は
`lang=""` にした。外部レビューで見つかったfalsyなthrow値の取りこぼしも、エラー発生状態と
catch値を分離して閉じ、再レビューはP0 / P1 / P2 / P3なし。証跡は
`docs/reviews/2026-09-20-v3.1-i0b-english-major-flow-static-audit/`。

macOS bundleの言語宣言は、主要英語導線の静的／実表示監査と署名候補のInfo.plist確認後まで
保留する。宣言だけを増やさず、I-0のオーナー判断が閉じてからI-1へ進む。

**俯瞰レビュー追補（2026-09-20）:** H31-01の保存言語取得例外をen fallbackで閉じ、
H31-02の表の祖先lang継承をラッパー挿入前に保持した。入れ子・明示空文字も回帰固定。
詳細と検証は [修正記録](reviews/2026-09-20-v3.1-overview-followup/README.md)。
Core AIは[単体テスト用Qwen3-0.6B](core-ai-test-model.md)を準備し、実ロード・生成を確認。
日本語校正の結果は不正確で品質合格ではない。C-1/C-2製品接続は未実装、v3.1の二本立ては維持する。

**次のスライス:** 画像ブロック（remote／workspace外許可／load-failed）の英語復旧案内を閉じ、
専用テスト環境のbuilt appで英語起動→設定→保存／衝突→Reader→出力を
小さく分けて実表示確認する。nativeメニュー、Help、VoiceOver、署名候補は別ゲートのまま。
Core AIはE4BのApple-hosted source経路まで接続済み。未download・未検証の`selectedId`は
引き続き受理しない。ローカル`.aar`は生成済みで、次の配布ゲートはApple processing、
署名済みTestFlight受入。

## 3.0.3 — スクロールバー修正版を実機確認して申請（2026-09-18）

公開済み 3.0 系に対する不具合修正版として `3.0.3` を用意した。中身は編集面の
スクロールバー 3 件（右端で効かない／一気に最下部まで引くと少し戻る／離すと
キャレットの行へ吸い寄せられる。次の節と追補2）と、
追加レビューで見つかった編集ロックの抜け・1件置換の取りこぼし（下の節）だけで、
新機能は足していない。

- 版数: npm / Tauri / Cargo / package-lock / Cargo.lock を `3.0.3` に揃えた。
- 提出文案: `docs/releases/3.0.3-app-store-release-notes.md`（掲載用短文・詳細・
  TestFlight/審査で見る項目・提出用メモ）。`docs/releases/README.md` の索引と
  `README.md` / `docs/current-status.md` / `docs/handoff.md` / `docs/roadmap.md` /
  `docs/app-store-build.md` の現行版表記も 3.0.3 へ。
- 境界は不変: source 正本、明示操作、外部クラウドAIへ送らない、auto-save なし。

検証: `npm run typecheck` / `npm test` / `npm run build:vite` / `cargo fmt --check` /
`cargo test` / `npm run smoke:app-store-surface`。

実機と申請: オーナーが 3.0.3 候補を実機（WKWebView）で確認し、問題なしと報告
（2026-09-18）。その報告で申請する。署名済み App Store pkg は build 140 を作成済み
（`docs/app-store-build.md` の手順）。pkg のパスと SHA-256 の正本は
`docs/internal/app-store-candidates/latest.json` だが、この候補では未更新のまま
2.9.0 / build 125 を指している。

## 編集エリアのスクロールバーが右端で効かない（2026-09-17）

実機報告: 編集エリアのスクロールバーをマウスでドラッグしてもスクロールできない。
原因はドラッグ処理ではなく**つかむ場所**で、CSS の当たり判定が 4px だけ重なっていた。

- 通常の右ペイン表示時は `editor | 6px resizer | right pane` の3列（`useSidePaneResize`）。
- `.pane-resizer::before` が左右へ 4px 張り出していたため、**編集ペインの右端4px**を
  リサイザが持っていた。スクロールバーはペインの右端にあるので、そこでつかむと
  `mousedown` がスクロールバーに届かず、リサイザの `setPointerCapture` に食われる。
  縦にドラッグしても何も起きず、横に振るとペイン幅が変わる。
- ツリー側（`tree | 6px resizer | editor`）も同じ条件。
- `EditorPane` の v0.34 対策（スクロールバー mousedown での blur / mouseup での復帰）は
  `view.scrollDOM` 自身にイベントが来たときだけ働くので、今回は無関係だった。

直し: `.pane-resizer::before` の張り出しを**右だけ**に（`left: 0; right: -4px`）。
つかむ幅は表示6px + 右4px = 10px を確保する（修正前は左右へ張り出して 14px だったので
4px 狭くなる。実測でリサイザ操作は成立するため、スクロールバーを潰してまで 14px を
維持する理由はない）。左隣は必ず「右端にスクロールバーを持つスクロール面」なので、
左へ張り出さないのが正しい。コメントも実態に合わせて直した。
`src/styles/workspaceCss.test.ts` が左への張り出しを、`useSidePaneResize.test.tsx` が
6px のリサイザ列を固定する。

検証: `npm run typecheck` / `npm test` / `npm run build:vite`。
ブラウザ実測（`docs/reviews/2026-09-17-scrollbar-drag`）で、右端2pxからの縦ドラッグが
scroll 179→1441 になり、リサイザ単体（6px 列）も従来どおり動くことを確認した。
同種の当たり判定が他に無いことも、**fixture で到達できる主要面について**総当たりで
検査した（書く/プレビュー・L Mode・書き出し・差分は conflicts 0。アプリ全体の検査では
ないので、未計測面は同 review pack の `scan-scroll-edges.js` と README に列挙している）。
実機受入: オーナーが WKWebView で確認し問題なし（2026-09-18）。ネイティブで
重なり幅を厳密に測るのは別で、ヘッドレスの Chromium ではオーバーレイの
当たり判定を再現できないため未計測のまま。

## 追補 — 一気に最下部まで引くと少し上に戻る（2026-09-17）

実機の追加報告。原因は 2 つ重なっていた（実測と手順は
`reviews/2026-09-17-scrollbar-drag/README.md` の「追補」節）。

1. 編集→プレビューの同期ガードが**固定 80ms**で、ドラッグが続く間に切れ、
   キューに残ったプレビューの古い比率が本文の `scrollTop` を書き戻していた
   （`usePreviewScrollSync`）。プレビュー側は v0.34 で自己延長に直してあったが、
   編集側が取り残されていた。→ preview 側と同じ「連続イベントで自己延長（150ms）」に
   揃え、rAF 待ちの間に相手が書き込んでいたら降りる再チェックを両方向へ追加。
2. CodeMirror が行の高さを測り直して総高さが伸びるため、ネイティブのドラッグが
   終わった位置（その時点の最大）が末尾より上に残る。→ トラック下端で終わった
   ドラッグだけ、再計測が止むまで最大 8 フレーム底へ寄せ直す（`EditorPane`）。

回帰テストは `usePreviewScrollSync.test.ts`（ガードの自己延長）と
`EditorPane.test.tsx`（最下部での寄せ直し）。どちらも修正前の実装で落ちることを確認した。
実機受入: 同じくオーナーが WKWebView で確認し問題なし（2026-09-18）。

## 追補2 — 離すとキャレットの行へ吸い寄せられる（2026-09-18）

実機の追加報告: 編集面のスクロールバーをドラッグすると、**キャレットのある行へ
吸い寄せられる**ことがある（プレビュー側では起きない）。手順と実測は
`reviews/2026-09-17-scrollbar-drag/README.md` の「追補2」節。

in-app browser（Chromium）の fixture では再現しなかった。ネイティブドラッグ中の
`.cm-scroller` への JS 書き込みは 0 件（`?traceScroll=1`）で、離した位置のまま止まる。
書き換え経路はコード上 2 つで、どちらも v0.34 の「ドラッグ中は blur、mouseup で復帰」が
初めて動かすものだった。

1. CodeMirror `observers.focus` の「scrollTop が 0 なら直前に観測した位置へ戻す」。
2. Safari 26 系で `preventScroll` が効かないときの、フォーカス時のキャレット移動。

直し: mouseup でフォーカスを戻す直前にドラッグ位置を控え、復帰後に**1 フレームだけ**
取り戻す（`holdDraggedScrollTop`）。ユーザー自身の新しい操作
（ホイール・クリック・キー入力）があれば、その時点で降りる。末尾寄せ直し（前節）とは
役割を分けてあり、トラック下端で終わったドラッグの扱いは変えていない。

検証: `npm run typecheck` / `npm test`（288ファイル・2,565件）/ `npm run build:vite`。
`EditorPane.test.tsx` の新テスト2件（保持 / 新しい操作で降りる）は、保持の呼び出しを
外すと前者が `expected 500 to be 300` で落ちる。
実機受入: オーナーが WKWebView で確認し問題なし（2026-09-18）。Chromium では
フォーカス時のキャレット移動を再現できないため、ブラウザ側の証跡は当たり判定の幾何に留まる。

## 追加レビュー対応 — 編集ロックと置換、スクロールの境界（2026-09-18）

外部レビュー（固定 SHA `281a4863`）の指摘に対する修正。優先度の高い編集ロックから着手した。

### R1（P1）編集ロック中の置換が本文だけを書き換えていた

Local Assist の生成ロックは `EditorView.editable.of(!readOnly)` しか設定しておらず、
これは DOM からの直接編集を止めるだけで `dispatch({ changes })` は止めない。
自作の `replaceCurrent` / `replaceAll` にも検査が無く、ロック中でも CodeMirror の本文だけが
変わり、親の `handleEditorChange` が正本の更新を拒否するため**画面と保存対象が食い違う**
状態になり得た。

- `EditorState.readOnly.of(readOnly)` を `EditorView.editable` と一緒に設定（初期構築・更新の両方）。
- `replaceCurrent` / `replaceAll` の入口で `readOnly` / `state.readOnly` / IME 合成を検査。
- Tab インデントは読み取り専用ではイベントを奪わない（ブラウザのフォーカス移動に任せる）。
- 画像貼り付けは非同期完了の**適用直前**に `state.readOnly` を再検査。
- 検索は使えるまま、置換ボタンと置換 Enter をロック中は無効化（`replaceLocked` を
  `useAppShellController` → `AppDocumentFeedback` → `FindReplaceBar` へ通す）。

回帰テスト: `EditorPane.test.tsx`（ロック中は本文も onChange も変わらない／編集可能時は従来どおり）。

### R2（P2）つまみ中央を握って末尾へ運ぶと補正から漏れていた

「末尾まで引いた」の判定がポインタの絶対位置だったため、つまみの中央を握ると
ポインタはトラック下端よりつまみ半分ぶん上で止まり、補正が起動しなかった。
ドラッグ開始時のつかみ位置（つまみ内の相対位置）から「つまみが下端へ届くポインタ Y」を
計算する方式へ変更。高さの伸びが mouseup 後に複数フレーム続くケースも追従する。

回帰テスト: `EditorPane.test.tsx`（つまみ中央で末尾・ポインタが端を越える・中央で離す・
複数フレームの伸び）。ブラウザ実測も再取得（下の review pack）。

### R3（P2）ガード中に反対ペインを操作すると最後のスクロールを捨てていた

同期ガード中は反対ペインの scroll を一律に捨てていたため、150ms 以内にユーザーが
操作先を切り替えると最後の位置が残った。JS が書いたエコーとユーザー操作を分けるため、
ホイール / ポインタ / キー入力の入口でその向きの所有権を手放す
（`usePreviewScrollSync.releaseEditorGuard` / `releasePreviewGuard`、
`EditorPane.onScrollGestureStart`、`SidePane.onPreviewScrollGestureStart`）。
編集側の延長は「同期先への書き込み差分 10px 以上」から切り離し、操作が続く限り延長する。

回帰テスト: `usePreviewScrollSync.test.ts`（操作の受け渡し 2 方向・差分 10px 未満でも延長）。

### R4（P2）1件置換で次の一致を飛ばしていた

置換後に番号を 1 つ進めていたため、置換で当該一致が消えると次の一致が繰り上がり、
さらに次へ進んで 1 件飛ばしていた。置換後の位置から一致を選び直す
（`useFindReplaceState.selectMatchAfter`）。置換語に検索語が残る場合も、置換そのものの
中の一致へ留まらず、置換の後ろへ進む。末尾を置換したら先頭へ循環する。

回帰テスト: `useFindReplaceState.test.ts`（消える／置換語に残る／末尾→先頭）、
`useFindReplaceActions.test.ts`（位置ベースの選択・ロック中は何もしない・拒否時は進めない）。

検証: `npm run typecheck` / `npm test`（287ファイル・2,535件）/ `npm run build:vite`。
いずれも R1〜R4 の修正前実装で新テストが落ちることを確認してから通した。
実機受入: オーナーが WKWebView で確認し問題なし（2026-09-18）。

## 再レビュー対応 — ロックの残り入口と同期の競合（2026-09-18）

固定 SHA `8f560695` への再レビュー（P1×1・P2×3）に対する修正。

### R1継続（P1）自作コマンドの編集ロック検査漏れ

`replaceCurrent` / `replaceAll` / Tab / 画像貼り付けに続き、残っていた入口を塞いだ。
共通ヘルパー `features/editor/editorEditability.ts` の `canEditView(view)` を追加し、

- `lMode/taskWidget.ts`: `dispatchTaskToggle` をロック中は何もしない。ウィジェットは
  `aria-disabled` + フォーカス対象外にし、ロック切替時（compartment の reconfigure）に
  既存 DOM の属性も更新する
- `lMode/tableEditing.ts`: 行追加 / セル内改行 / パイプ挿入 / 選択行削除（doc を変える 4 つ）
- `useSlashMenu.ts`: `runCommand` の実行直前で検査し、ロック中はメニューを閉じる。
  `EditorPane` から `enabled: !readOnly` を渡して開かせない

回帰テスト: `taskWidget.test.ts` / `tableEditing.test.ts` / `useSlashMenu.test.ts`（いずれも
ロック中は本文が変わらないこと、ロック解除後は従来どおり動くこと）。

### R3継続（P2）予約済み rAF が所有権を奪い返す／プレビュー側のキー配線漏れ

`releaseEditorGuard` / `releasePreviewGuard` で、その向きの予約済み rAF を取り消し、
世代番号（`previewSyncGenerationRef` / `editorSyncGenerationRef`）で古い通知を失効させた。
プレビュー側の入力入口に `keydown` を追加（PageDown / PageUp / Space / 矢印 / Home / End。
入力欄・IME 合成・リンク操作は対象外）。

回帰テスト: `usePreviewScrollSync.test.ts`（旧予約が遅れて動いても新しい操作が勝つ）。

### R4継続（P2）次一致の選択が既存の番号補正と競合

置換後の選択要求を ref から state へ変え、**一致一覧が置換後の内容へ更新されてから**
解決するようにした（同じ語への置換は source が変わらないので即時解決）。
未処理の要求がある間は `useFindMatchIndexSync` の件数丸めを抑止し、同じ index を
2 か所から書かないようにした。同じ語への置換では本文を変更しない（dirty / Undo を作らない）。

回帰テスト: `useFindReplaceController.test.ts`（3件以上の末尾→先頭、同一語置換、
置換語内の一致スキップ、全一致消滅、1操作で1つだけ進む）。

### R2継続（P2）横スクロールバー併設時のトラック長

`captureScrollbarBottomIntent` が `rect.height` / `rect.bottom` を使っていたため、
横スクロールバーがレイアウト領域を占めると縦トラックを過大に見積もっていた。
横向きの帯（`offsetHeight - clientHeight`。オーバーレイでは 0）を除いた縦トラックで
つまみ長と下端到達 Y を計算する。

回帰テスト: `EditorPane.test.tsx`（横バー併設の幾何モデルで末尾到達が成立する／
437.5px の真の到達点に対し 420px の途中停止は補正しない）。

検証: `npm run typecheck` / `npm test`（288ファイル・2,548件）/ `npm run build:vite` /
`npm run smoke:app-store-surface`（10ファイル・125件）。R1〜R4 の新テストは
修正前実装で落ちることを個別に確認。
未処理: `npm audit` による moderate 2 件のトリアージ（依存ツリーを registry へ送る照会のため、
この作業セッションでは実行していない）。

## 検索の Unicode 境界（N1・N2、2026-09-18）

固定 SHA `b3b4f30e` への再レビューで、`useFindMatches.ts` に既存の不具合が 2 件見つかった
（比較元 `8f560695` と同一ファイルで、今回の修正が壊したものではない）。

### N1（P1）ゼロ幅一致の前進がサロゲートペアの途中へ入り、無限ループ

正規表現検索で空一致を採用しないときの前進が `lastIndex += 1` だった。`u` フラグは
サロゲートの途中を切り下げるため、本文 `😀` に `^`・`(?=.)`、`A😀B` に `(?=.)` で
「1 進める → 同じ位置の空一致へ戻る」を繰り返し、同期検索が停止しなかった
（`matches` に入らないので 999 件の上限も脱出条件にならない）。

- 前進を ECMAScript の `AdvanceStringIndex` 相当（`advanceStringIndex`）に変更。
- 同期処理が本文を走査し続けないよう、正規表現・リテラルの両方に反復上限
  （本文長の 2 倍 + 余裕）を追加。
- リテラル検索も「原文の上」の正規表現に変更（下の N2 の修正を兼ねる）。

### N2（P2）大小無視の検索が原文と違う範囲を返す

本文と検索語を小文字化して `indexOf` していたため、小文字化で UTF-16 長が変わる文字
（例: `İ` U+0130 → `i` + U+0307）より後ろで位置がずれていた。実測どおり
`İ foo Z` の `foo` は [3, 6) を返し、適用すると `İ fbarZ` に壊れる。`İabc` の `abc` では
本文長 4 に対し終端 5（範囲外）も返した。これはハイライトだけでなく置換トランザクションの
範囲そのものに影響する。

- 検索語をエスケープしたリテラル正規表現を**原文に対して**実行し、常に原文座標で返す。

回帰テスト: `useFindMatches.test.ts`（ゼロ幅 + 絵文字で停止し空結果／空一致の後ろの一致を
見つけられる／`İ` の後ろの大小無視一致が原文座標／範囲外を返さない）、
`EditorPane.test.tsx`（検索範囲をそのまま置換トランザクションへ渡し、`İ bar Z` になる／
全件置換 → ⌘Z で原文復帰）。N1・N2 とも修正前実装で新テストが落ちることを確認
（N1 は反復上限によりハングせず失敗する）。

実機受入: オーナーが WKWebView で確認し問題なし（2026-09-18）。

## 検索の境界と照合上限（N3・N4、2026-09-18）

固定 SHA `f6884872` への再レビューで、`useFindMatches.ts` に 2 件（いずれも既存）。

### N3（P2）反復上限の検査順と、その意味の訂正

`while ((match = regex.exec(source)) && matches.length < 999)` の順序では、
999 件そろっていても 1000 回目の照合（高コストになり得る）へ入っていた。
件数と上限を**次の照合より前**に検査する形へ変更（正規表現・リテラルの両方）。
`exec` 呼び出し回数が 999 で止まることを回帰テストで固定（`RegExp.prototype.exec`
の呼び出し回数を数える。旧順序では 1000 になる）。

**既知リスク（未対応・別スライス）:** この上限は「外周の照合回数」を制限するだけで、
**1 回の `exec()` がバックトラックで長引く時間は制限しない**（例: 本文
`"a".repeat(30) + "!"` に `^(a+)+$`）。Node での独立診断では 1 秒を超えた。
WKWebView での所要時間は未測定。「反復上限で対応済み」とは扱わない。
UI の応答性まで保証するには照合を Worker へ分離して外から打ち切る構成が別途必要。

### N4（P2）単語全体の境界判定が補助面の文字で崩れる

`isWordBoundary` が前後の文字を UTF-16 の 1 単位で取っていたため、サロゲートペアの
漢字・数字が片側だけになり `\p{L}` / `\p{N}` に一致せず、単語全体でない箇所まで
一致していた（`𠮷田` の `田`、`田𠮷` の `田`、`𝟙田` の `田`）。前後の隣接文字を
コードポイント単位で取得する局所対応に変更（直前の低サロゲートも見る）。
形態素解析や単語分割の仕様は広げていない。

回帰テスト: `useFindMatches.test.ts`（吉田 / 𠮷田 / 田𠮷 / 😀田 / 🙂田🙂 / 𝟙田 / 「 田 」、
正規表現検索でも同じ境界）、`EditorPane.test.tsx`（`𠮷田 田` の全件置換が `𠮷田 bar` になり、
名前の一部を置換しない）。N3・N4 とも修正前実装で新テストが落ちることを確認
（N3 は exec 回数 1000、N4 は前後それぞれを 1 単位へ戻して失敗を確認）。

## 依存の脆弱性トリアージ（2026-09-18）

ユーザー承認のもと **照会のみ**（依存は変更せず `npm audit --json`。`audit fix` は未実行）を
実行した。CI の `npm ci` が出していた「2 moderate」は、同一 advisory の 2 ノードだった。

| 項目 | 内容 |
|---|---|
| advisory | GHSA-82fw-gwwq-j7x9 — Vitest: Path Traversal / Arbitrary File Read via `@vitest/mocker` Redirect Mock |
| 深刻度 | moderate（CVSS 3.1 = 5.9、CWE-22） |
| 影響ノード | `vitest`（devDependency・直接）/ `@vitest/mocker`（vitest の推移依存） |
| 現在の版 | どちらも 4.1.9（`package.json` は `vitest: ^4.1.8`） |
| 修正版 | 4.1.11 以降（`fixAvailable: true`） |
| prod / dev | 両方 dev。`package.json` の devDependencies のみ（prod 34 / dev 147 / total 181） |
| 出荷物への混入 | なし。App Store lane は `frontendDist: ../dist`（`src/` の Vite ビルド）+ Rust + helper で、vitest の実装コードは含まれない。`dist` 内の "vitest" 文字列は同梱された `package.json` のテキスト（スクリプト名と依存レンジ）で、コードではない |
| 外部入力からの到達性 | なし。advisory はテスト実行時の mock / redirect 設定を攻撃者が制御できる状況（開発・CI 文脈）を前提とする。アプリの入力・ファイル・ネットワーク面からは到達しない |
| 判断 | **3.0.3（139）では受容する。** dev 専用・テスト時のみ・非同梱で、修正は開発ツールのパッチ上げ（`vitest` ^4.1.11）に閉じる。解消は別スライスで行い、依存更新と全ゲート再実行として記録する（無差別な `npm audit fix` はしない） |

再取得は `npm audit --json`（照会のみ。実行にはユーザー承認が必要。依存は変更しない）。

## 3.0.2候補 — メニューバーの明滅が3.0.1でも再発（2026-09-16）

公開済み `3.0.1` でも「文字を打つ・改行するとmacOSのメニューバーが明滅する」が再発した。
入力ごとにネイティブ側へ到達していた経路が2つ残っていた。

1. `useWindowTitle` が `activeTab` オブジェクトを依存に持っていた。本文更新のたびに
   tab object が差し替わるので、タイトル文字列が同じでも `set_title` のIPCが1文字ごとに
   走っていた。依存を `activeName` / `imageName` の文字列へ絞り、実際にタイトルが
   変わるまで送らないようにした。
2. `update_app_menu_state` は、`Save`項目の有効/無効などフラグだけが変わるときも
   `build_app_menu_with_state` + `app.set_menu` で**メニューバー全体**を作り直していた。
   macOSではこれがメニューバーの描き直しとして見える。保存直後の1文字目でdirtyが
   false→trueへ変わるたびに起きていた。
   適用済みの状態を `AppMenuStateStore` に記録し、(a) 同一stateなら何もしない、
   (b) フラグだけの変化は `apply_app_menu_state_in_place` で項目を直接更新する、
   (c) ラベルか項目集合が変わる場合（表示言語、最近使ったファイル/フォルダ）だけ
   再構築する、という3段階にした。

`Save` / `Save As` の有効・無効は `active_dirty` / `has_active_tab` として引き続き
追従する（回帰テストで固定）。読み方・保存・書き出しの挙動は変えていない。

検証: `cargo test` 392件（+2 ignored）、`cargo fmt --check`、`npm run typecheck`、
`npm test`（287ファイル・2,517件）、`npm run smoke:app-store-surface`（125件）。
`useWindowTitle` の1文字ごと送信は**修正前のテストが落ちる**ことを確認してから直した。
`menu_state_needs_rebuild` はフィールドごとに、フラグのみ / 再構築要 / 同一stateの3分類を
Rustテストで固定した。`npm run build:app-store-preview` は通過し、
`3.0.1`のローカル.app（App Store lane・ad-hoc署名）を実機確認用に作成した。
実機での見た目の確認は3.0.2候補.appの別工程に残る。

### 外部レビュー後の再修正（2026-09-16）

再レビューで、**App Store laneでは in-place 更新が必ず失敗して `set_menu` に戻る**ことが
見つかった。`build_app_menu_with_state` は `agent_workbench_allowed` が false のとき
`MENU_OPEN_AGENT_WINDOW` をメニューへ追加しないのに、in-place 側が無条件に要求していた。
MAS版こそ今回直したい lane なので、これは実害のある blocker だった。

- optional な項目（Agent Workbench / Local Assist）は、構築時と同じ配布 lane 条件で
  guard する。存在しない項目を黙って無視するのではなく、そのlaneに本来無いものだけを
  条件で外し、Saveなどの必須項目が消えた場合はエラーのままにする。
- あわせて in-place を **delta apply** にした。`previous` と `next` を比較し、変わった
  フィールドの項目だけを更新する。テーマのラベル書き換えも
  `theme_preference` が変わったときだけ実行する（dirtyだけの変化で全項目を触らない）。
- `useWindowTitle` はタイトル文字列そのものを依存にした。画像プレビュー中はタイトルが
  画像名だけで決まるので、背後の本文やdirtyが動いても同じタイトルを再送しない。

このHighがテストをすり抜けた理由も残しておく: 分類器（`menu_state_needs_rebuild`）だけを
テストしていて、in-place が「そのlaneに無い項目を要求しないか」を見ていなかった。
今回 `plan_app_menu_updates` を純関数として切り出し、**App Store laneの計画に
Agent Workbench項目が入らない**ことと、変更フィールドだけが並ぶことをテストで固定した。
guardを外すとこのテストが落ちることも確認済み。

### 外部レビュー後の再々修正（2026-09-16）

delta化で新たに露出した経路を1本塞いだ。

- `emit_app_menu_event` は、テーマ項目が押された瞬間にReactへイベントを送る**前に**
  `sync_theme_menu_state` でネイティブの「●」を動かしていた。フロントはモーダルまたは
  保存衝突UIが出ているとQuit以外のメニューイベントを捨てるので、
  「設定ダイアログを開いたままメニューからテーマを選ぶ」と、**アプリは元のテーマのまま
  ネイティブの●だけ新テーマ**になる。delta化により、その後dirtyなどが変わっても
  `theme_preference` 自体は変わっていないので直らない経路になっていた。
  先行同期を削除し、テーマの正本をReact側に一本化した（受理されて `themePreference` が
  変わったあとに `update_app_menu_state` 経由でネイティブへ反映される）。
- 重複していたテーマ同期経路を畳んだ。`useThemeMenuStateSync` と
  `update_theme_menu_state` command、`lib/tauri/theme.ts` を削除し、
  `AppMenuState` の `ThemeSync` を唯一の経路にした。

回帰テストは2本。フロント側に「モーダル表示中のテーマメニュー操作で
`setThemePreference` を呼ばない」、Rust側に「`emit_app_menu_event` が
`sync_theme_menu_state` を先行実行しない」を追加し、先行同期を戻すと後者が落ちることを
確認した。検証: `cargo test` 393件（+2 ignored）、`cargo fmt --check`、
`npm run typecheck`、`npm test`（286ファイル・2,517件）。

### チェック項目にも残っていた同型の経路（2026-09-16）

テーマと同型の「nativeがReactより先に状態を変える」経路が、View のチェック項目にも
残っていた。muda 0.19.3 の macOS 実装は、チェック項目がクリックされると
`set_checked(!is_checked())` を実行してから `MenuEvent::send` する。フロントは
モーダルまたは保存衝突UIがあると Quit 以外のメニューイベントを捨てるので、
**Preview / Lモード / 行の折り返し / 不可視文字 / スペルチェック** の5項目で
「アプリは元のまま、ネイティブの✓だけ反転し、delta化により後からも直らない」状態が
起きていた。

`emit_app_menu_event` に、イベントを送る前に `AppMenuStateStore` の正本値へ
チェック表示を戻す処理を入れた。受理されたクリックはこれまでどおり
`update_app_menu_state` のdeltaで新しい値になる。モーダル中に捨てられた場合は、
正本へ戻した表示がそのまま残る。

`canonical_check_state_for_action` を純関数として切り出し、5項目の対応
（preview / l mode / wrap / invisibles / spellcheck）と、チェック項目でない
アクションでは何もしないことをテストで固定した。`emit_app_menu_event` が復元を
呼ぶこともRustテストで固定し、呼び出しを外すと落ちることを確認している。
検証: `cargo test` 395件（+2 ignored）、`npm test`（286ファイル・2,517件）、
`npm run typecheck`、`cargo fmt --check`。

## 3.0.1候補 — 文字入力ごとのメニューバー再構築の修正（2026-09-15）

本文の1文字入力で `useAppMenuStateSync` の `activeTab` オブジェクトが差し替わり、
macOSのネイティブメニューバーが `app.set_menu` で丸ごと組み直されていた。
前回の修正では `hasActiveTab` のbooleanに依存を絞り、本文だけの差し替えでは
再構築しないようにした。今回さらにdirty遷移境界の回帰テストを追加して、
Saveメニューの有効/無効と保存後の解除を固定した。

版数はnpm / Tauri / Cargo / package-lockを`3.0.1`へ揃えた。README・App Store docs・roadmapの
現行ソース版の記述も整合した。公開版はまだ3.0.0のままであり、3.0.1の提出・公開は別工程。

`npm test`（283ファイル・2,502件）、`cargo test`（385件・2件host-dependent ignored）、
`cargo fmt --check`、`npm run build:vite`、`npm run smoke:app-store-surface`（10ファイル・125件）通過。
`npm run build`（3.0.1 / build 134）はローカルsmoke `.app`まで通過済み。
typecheckはversion bump後のHEADでも通過済み。署名pkgとnativeメニュー、実職の
IME・保存衝突・Local Assist実運用の受入は3.0.1候補.appの別工程に残る。

### 外部レビュー後の追加修正（2026-09-16）

`57c4fd74`へのレビューで、TabBarの見切れスクロールが実際には動いていなかった
（`.tab-item`へrefを登録しておらず、右方向のはみ出し量も`Math.min(0, ...)`で
常に0になっていた）。ref登録と右方向の計算を直し、実測rectを差し替える回帰テストで
修正前に落ちることを確認した。あわせて、境界型が`lf | crlf`しか持たない改行コード欄の
`mixed` / `none`表示は撤回し、Diagnosticsのkana文言を既存の読み上げ調
（ひらがな＋語間スペース、外来語はカタカナ）へ揃え、同名タブの識別上限だった
`depth < 24`の固定マジックナンバーを祖先長から導出する形にした。

この修正後の確認は`npm run typecheck`、`npm test`（286ファイル・2,514件）、
`npm run build:vite`、`npm run smoke:app-store-surface`（125件）通過。
TabBarの見切れは幅の狭い実機で最終確認したい。

再レビューで残っていたのは、診断画面のコピー操作グループに名前が無い点だけだった。
`actionLabel`を`role="group"`の`aria-label`として配線し、コピー結果の読み上げは
ボタン名の変化に任せている（専用のlive regionは二重読み上げになるため、VoiceOver
実機受入で必要性を判断する）。

App Store提出用の文案は[3.0.1提出文案](releases/3.0.1-app-store-release-notes.md)。
掲載用の短縮版と実機・審査で確認する項目をまとめてある。実機受入が済むまで
提出・公開の結果は書かない。

## v3.0.0を公開（2026-09-14）

オーナーがv3.0.0の公開を報告。Mac App Storeの製品ページでバージョン3.0.0を確認した。
v3 UI/UX刷新（モック24画面対応）とLocal AssistのSystem共通基盤（LA-1a）が、この区切りでストアへ到達した。
公開buildとソースの対応・build番号・TestFlightでの個別受入結果は独立未確認
（[3.0.0候補記録](releases/3.0.0-source-tag.release.md)）。未コミットで残っていたv3最終調整は
区切りごとにコミットし、GitHubソースタグ `v3.0.0` を作成した。READMEと公開画像はv3のネイティブキャプチャへ更新済み。
次は公開後のフィードバック整理と、下の判断待ち・残課題からの選択。

## 編集画面のクローム（2026-09-13）

タブのテーマ固有上下線、えるモード左の空列、下段の重複情報を整理。7テーマ・5タブ・狭幅・隣接操作をQA実機で確認。
Local Assistラベルの文字選択抑止はブラウザfixtureで確認。全2,498件・型検査/Vite・surface125件成功。
[変更・画像・検証範囲](reviews/2026-09-13-editor-chrome/README.md)。

## 「読む」の見開き・文字サイズ（2026-09-13）

既定サイズで見開きが収まる可変幅と中央余白を調整し、上部から既存の表示文字サイズを変更できるようにした。
ページ計測の端数と目次再選択時の送り停止も修正。全2,498件・型検査/Vite・surface125件成功、QA実機で再確認済み。
[変更と実機画像](reviews/2026-09-13-reader-layout/README.md)。

## 「確認」の往復不具合（2026-09-13）

差分の入力を遮る透明なホスト、編集へ戻った後に残る比較、WebKitの選択クリック消失を修正。
QA実機で長文スクロール・3往復・再編集の反映・Undoを確認。全2,495件と型検査/Vite/surface125件成功。
[原因と検証範囲](reviews/2026-09-13-review-navigation-fix/README.md)。

## 空気感の実機調整（2026-09-13）

設定/ヘルプの重複案内、検索の密度、読書見出し、復旧/衝突の紙面を調整。
狭幅は文書領域960px以下で一面へ切替。実機で見つけた目次なし文書の幅崩れも修正した。
専用QAアプリで変更前後と代表操作を確認し、全2,492件・型検査/Vite・surface125件が成功。
[前後画像と確認範囲](reviews/2026-09-13-v3-atmosphere-polish/README.md)。
提出候補の作り直しと下記のv3全体受入は引き続き別。

## 現在の区切り — 読書面・確認面のモック寄せ（2026-09-13）

「読む」の読書面をモック04へ寄せ、目次は左の常設レール・上部は書名とタグ・ページ操作は
紙の外の下部操作帯（53px、中央寄せ）にした。「確認」の面は文書クローム（タブ・表示ツールバー）
を出さず全高を使い、提案レビューを開くときはプレビューも畳む（「プレビューが表示されたまま」
の修正）。typecheck / 全Vitest **282ファイル・2,489件** / Vite build が成功。
表示・実測・未決は [モック寄せの記録](reviews/2026-09-13-v3-reader-review-mock/README.md)。
未受入: 実機での読書面の操作感、提案面の実表示（fixture で生成不可）、参照面の見え方。

## 次の一手 — v3の実機受入（2026-09-12）

意図する未コミット修正を確定して候補を再作成し、その候補で保存/復旧、IME/読書復帰、
Local Assistの生成/停止/反映/Undo、書き出し現物、全テーマ/狭幅を受け入れる。
提出文案は最新UI・江戸彼岸・LA-1aへ整合済み。27固有検証の完了は主張しない。
候補の同一性と残確認は [3.0.0候補](releases/3.0.0-source-tag.release.md) を参照。

## 江戸彼岸の意匠調整（2026-09-12）

既存の明色パレットを保ち、全面の葉影と暗い起動演出を、同梱の枝花と少数の花びらへ置換。
設定の見本・説明も揃え、Previewのリンク/コードとReaderに残った暗色時代の指定を修正した。
全282ファイル・2,486件、型検査/Vite、surface 125件が成功。実コンポーネントの1440/960幅と
えるモードを目視比較済み。nativeでの動き・操作受入は未実施。
実装意図・前後画像・再実行は [江戸彼岸の調整記録](reviews/2026-09-12-v3-edohigan-refinement/README.md)。

## 現在の区切り — 分離窓の江戸彼岸色を修正（2026-09-12）

オーナー報告「特定のテーマで Local Assist の色味が変」。分離窓に江戸彼岸が暗色だった時代の
固定色 `#322438` が残り、明色化後の `--text` が窓地と 1.28:1 まで沈んでいた（他6テーマは
10.5〜15.1:1 で正常）。基の `--bg` へ戻し、`themeContrast` に分離窓の面のコントラスト契約
（全7テーマ・4.5:1）を追加。失敗テスト先行→修正で全283ファイル・2,487件、typecheck/Vite、
surface 125件が成功。詳細・前後画像は [分離窓のテーマ修正](reviews/2026-09-12-v3-assist-window-theme/README.md)。

## 現在の区切り — LA-1a: 利用可否と生成能力の分離（2026-09-12）

Local Assist v3共通基盤の第一スライス。生成前ゲートが四態probeの文字列を通っていたため、
locale（生成能力）の失敗が `unavailable` に混線していた（`unsupported_language` 分岐は実質到達不能）。
fixture/live共通の純関数 `AssistRuntimeContract` を新設し、利用可否（四態wire、不変）と生成能力
（locale、26未満は不明）を分離。ゲートは能力失敗を `unsupported_language` に分類（文言は不変）。
swift test 16件、live(arm64/x86_64/universal)・fixtureのビルドとsmoke、実機live生成、cargo 385件を確認。
27 SDK環境が無いため、27固有APIの照合とSystem評価は続くスライス（LA-1b）。
詳細: [LA-1aの記録](reviews/2026-09-12-v3-la1-availability-capability/README.md)。

## 最終調整 — 日常操作の継続（2026-09-12）

新規作成直後と読書からの復帰時の入力、同件数の別検索で残る選択行、書き出し終了後の
フォーカス復帰を修正。ブラウザの実操作、再現テスト→修正、全283ファイル・2,479件、
型検査/Vite、App Store surface 125件を確認。配布候補.appでの日本語IME・native復帰は次の受入。
詳細と画像は [最終UI確認](reviews/2026-09-12-v3-final-ux/README.md)。

追加の見た目確認では、書き出しの紙色・重複余白・左端、設定の文字見本の整列を調整。
設定の項目移動でタイトルが隠れる外枠スクロールも修正した。
比較画像とnativeでの残確認は [デザイン調整](reviews/2026-09-12-v3-design-polish/README.md)。

## Current Phase

v3.0.0は2026-09-14に公開された（オーナー報告・ストアページでバージョン3.0.0を確認）。
**UI/UX刷新・アプリとしての完成度・Local Assist architecture整理**（System共通基盤LA-1a）はこの区切りに到達した。
全体計画は[v3製品計画](v3-product-completion-plan.md)、Assistの技術条件は
[Local Assist plan](v2.9-v3-local-assist-plan.md)。公開buildと候補sourceの対応は未確認。

## 現在の区切り — 実機ラウンド第4弾: 信号機と文書名の距離（2026-09-11）

実機で「左上のシステムボタンの位置と、隣のファイル名との距離が気持ち悪い」との指摘。
モックを実測して差分を特定し、オーナーが調整ウィジェットで値を決定した。

- モック: 玉は窓の左から**20px**・11px玉・18pxピッチ、文書名は左から**127px**
  （その手前93pxに切替アイコン）。実アプリは右端73px・文書名84px＝**距離11px**で詰まっていた。
- 決定: `trafficLightPosition {x:20, y:27}`（y は 66pxバーの縦中央）＋ 文書名の左を
  **127px**（新トークン `--toolbar-document-inset`）。実測の根拠は
  `reviews/2026-09-11-mock-gap-sweep/README.md`、ウィジェットは同ディレクトリの
  `traffic-light-tuning.html`。
- 契約テスト: `workspaceChromeCss.test.ts` が CSS と Tauri config の**両方**を読んで
  「信号機の右端 < 文書名の位置」を検査する。
- 実機fixture実測: 1440 / 1024 / 960 のいずれも重なり・はみ出しなし。
- **信号機はネイティブなので配布候補を再ビルドしないと反映されない。**
- **C2（プレビューの現在見出し・第7報）**: オーナー案「一瞬出るアウトライン情報を使えないか」。
  プレビューは独立スクロールなので、**プレビュー自身の位置**から見出しを求める純関数
  （`components/editor/preview/previewSection.ts`）を作り、紙の上端に**貼り付く薄い一行**として表示。
  紙の先頭では出さない（情報を増やさない）。実測: 先頭 null → スクロールで見出しに更新。
- **フォント・余白の調整（第6報）**: オーナーの指摘6点を実測して反映。
  モードナビ 43→**36px**（12.5px）、タブ 42→**36px**（12px）、タブ行 92→**81px**、
  ペイン区切りは**1px**の線に（6pxはつかむ幅として維持）、フォントサイズ呼び出しは
  スライダーのアイコンから**「Aa」の印**へ、選択中モードの面を `--accent-soft`＋内枠に
  （ライトで1.07→1.14・暗で1.62）。罫線の重複は近接3px以内の水平線を探索して**0件**。
  C2（プレビュー先頭の eyebrow）は**本の章情報をプレビューへ渡す配線**が要るため次のスライスへ。
- **デザイン見直し（第5報）**: オーナー「ボタン位置は完璧、文書名はもう少し左、全体も見直して」。
  文書名を **96px**（旧127px。標準ボタンの右端 約72px から24px＝モックのリズム）へ。
  起動画面の左面に **「🛡 ファイルは、自分のMacに。」** を追加（モック01。ボタン群の34px下・
  アイコン14px・3言語）。未着手の候補（B3 起動画面のフッターリンク / C1 パンくず /
  C2 プレビューの eyebrow / C4 ステータスバーのパス / A サイドバーの「この文書」節）は
  `reviews/2026-09-11-mock-gap-sweep/README.md` に理由付きで整理。
- **決着（第4報）**: `trafficLightPosition` の指定を**削除して macOS 標準の位置に任せた**。
  指定があると、テーマ切替で窓の外観が変わったときに macOS のタイトルバー組み直しで指定が
  失われ、ボタンが動いて見えた。標準位置なら組み直されても同じ場所へ戻るので**動かない**。
  オーナーの判断は「変化しないことを優先」。文書名の 127px と上部バーの高さ固定（66px）は有効。
- 第3報（「テーマを切り替えただけでも動く」）: 原因は**窓の OS 外観の変更**。
  テーマ変更で `setCurrentWindowTheme` が走ると macOS がタイトルバーを組み直し、
  `trafficLightPosition` が失われる（マウント時にも不要に走っていた）。
  → `features/app/windowAppearance.ts` で**生成時の設定と同じ・同じ基調のテーマ間では
  呼ばない**ようにし、外観変更を「明↔暗のまたぎ1回」まで減らした。
  この1回は Tauri 2.11 に実行時の位置設定APIが無いため消せない（docs に明記）。
- 第2報（「相対的に動いて見える」）: ネイティブ側は一度きり（Rust に実行時の位置変更は無い）。
  原因は**上部バーが `min-height: 66px` で伸びる**こと（実測 66 → 77px）と、アクション群の
  `flex-wrap: wrap`。バーを **`height: 66px` に固定**し（2行の文書名でも 66px・中心も一致）、
  `nowrap` にして伸びる余地を閉じた。契約テストで `y === (66-12)/2` を検査。

## 現在の区切り — 外部UIレビュー R1〜R8 の整理と着手（2026-09-12）

外部レビュー（対象 `2438ef1f`）を整理し、パッケージ1の一部＋小さなフォーム群を閉じた。
整理表・受入マトリクス・誤った保証の取り下げは `reviews/2026-09-12-external-review-r1r8`。

- **R2 書き出しの枠（P2）**: 揃えるのは本文の min-height ではなく**外枠の高さ**。長い文書名で
  ヘッダーが伸びるとフッターが枠外へ出ていた（原典: 960×640・240字名で 69.19px はみ出し）。
  → 外枠を `height: min(779px, calc(100dvh - 32px))` に固定し、本文だけスクロールさせる。
  実機fixture実測: ヘッダー 77→182px・本文 397→292px・フッターは枠内。
- **R4 文字サイズ（P2）**: 即時 clamp のため2桁を打てなかった（"2"→12、"120"→22）→ 入力中の
  文字列draftを持ち、blur/Enter で確定（Escape は取消・空確定は元に戻す）。slider は即時のまま。
- **R7 保存ボタン（P3）**: 空の新規文書は dirty ではないため保存できなかった → `pathなし || dirty`。
  （空の新規文書を dirty 扱いにはしない。）
- **R8 Local Assist（P3）**: 利用不可の理由と復帰手順が畳んだヘルプにしかなかった → 状態と要件を
  composer 直前に1行常時表示し、無効な入力欄と `aria-describedby` で結ぶ。詳細はヘルプのまま。
- **誤った保証の取り下げ**: 「multiply ならコントラスト比が保たれる」は成立しない（同率の暗化でも
  比は一定にならず、RGB値と相対輝度も別）。合成後の読みやすさは実機受入へ移した。DPR cap の変更も
  描画ピクセル上限が normal 約1.78倍・subtle 約1.44倍になることを明記した。
- **R3 書き出しEscape（P2）**: 草稿の所有者を controller へ上げ、**利用者のキャンセル（ボタン・Escape）と
  確定が同じ終了口**を通るようにした（片方だけが草稿を捨てる状態を無くす）。形式切替の内部キャンセルは
  素の cancel のまま＝切替では草稿が保たれる（実機fixtureで往復を実測）。
- **R6 形式切替の枠（P2）**: 実機fixtureで切替中の DOM を rAF サンプリングしたところ
  `EPUB → PDF` は **10ms（1フレーム）で入れ替わり、枠が消えた区間は 0 件**（原典も「速い処理では
  目立たない可能性」と留保）。遅い prepare での再現は未計測 → 外枠を1つ維持する実装の要否は
  その計測後に判断する。
- **R1 読書面のキー（P2）**: ページ送りキーの所有権を純関数へ切り出し、**モーダル中・
  自分のキーを持つ面（ペイン境界の `role="separator"`）・非表示/inert の下**では処理しない。
  フォーカスを読書面へ戻すのは所有権の判定を通ったあとだけにした（ダイアログ操作中は奪わない）。
  実機fixtureで原典の再現手順を実行し、ArrowRight×2 で **Page 1/6 のまま**を確認。
- **R5 パレット/Quick Open（P2）**: 結果の実行を `onClick`（キーボード由来の `detail === 0`
  だけ）でも受け、`onPointerDown` は主ボタンだけにした（右クリックで実行・閉じをしない）。
  パレットと Quick Open に `trapFocusInElement` で自身の Tab trap を接続。
- **R6 形式切替の枠（P2）**: 切替が「閉じてから次の準備」だった順序を反転し、**枠は閉じずに
  準備させ、新しい要求を載せるのと同じ tick で入れ替える**。実機fixtureの401フレームで
  枠が消えたフレーム **0**、高さ・位置も全フレーム一定。本スコープの準備を保留した状態でも
  直前の枠が残ることをフックのテストで固定。
- **R6 再オープン → F1/F2 で修正**（第2次レビュー対象 `c11721d7`）: `replaceOpen` が表示中の
  所有者を次形式へ**乗っ取っていた**ため、**切替の準備中にキャンセルすると新しいダイアログが
  後から開き（F1）**、**準備が例外で終わると残った旧画面が確定できなくなっていた（F2）**。
  切替を「所有者の乗っ取り」から**別枠の transition（世代 id 付き）**へ変え、利用者のキャンセルは
  `endExportSession()`＝**セッション全体の終了**にした（ボタンと Escape が同じ口）。
  準備中の旧形式の確定は**仕様どおり実行**（押せるのに無反応、にはしない）。
  実機fixture再測: F1/F2 の再設計後も **396フレームで枠が消えたフレーム 0**・高さ781一定。
  F1/F2 は fixture で「準備中」の窓を作れないため、**Hook テスト（保留 Promise）を証跡**とする。
- **F3 Quick Open の Escape（P3）**: Escape が input にだけ付いていた（パレットは共通ガードが
  拾っていた）→ **面（dialog）側へ上げ**、input 側から外して二重取消を無くした。
- 残り: 実機受入（WKWebView / VoiceOver / 日本語IME / WebGL / 信号機 / 配布候補.app）と、
  差分の行内ハイライト（`del`/`ins`）。

検証（2026-09-11 時点・最終）:

| 項目 | 結果 |
|---|---|
| `npm run typecheck` | ✅ |
| Vitest 全体 | ✅ **279ファイル / 2,457件** |
| `npm run build:vite` | ✅（既知のチャンク警告のみ） |
| `npm run smoke:app-store-surface` | 未実行（App Store 面を触っていない） |
| `cargo test` | 未実行（**Rust 無変更**） |

**未解消のフレーク**: `src/components/app/AppWorkspace.test.tsx` の
「whole-book edit returns to the retained editor only on open success: true」が全体実行で1回だけ失敗
（当時の実行は結果を絞り込んだため **assertion とログは未取得**）。単体・再実行では緑。断定せず残す。

## 現在の区切り — 実機フィードバック第3弾・7件（2026-09-12）

実機で触って出た7件。エクスポートの形式切り替え、Local Assist の言葉、読むの紙の余白、
江戸彼岸のプレビューの影、お遊びテーマの強さ、システムボタンの位置、タブの演出。
計測は前回同様**実アプリをブラウザに描いてネイティブ境界だけスタブ**し、操作は **CDP の
実マウスクリック**で行った（このアプリのトグルは `onPointerDown` 系で `element.click()` が効かない）。

- **エクスポート（①②）**: 形式ナビだけ左余白が無く枠の左端に接していた（ヘッダー・本文は24px）→
  揃えて**タブ帯**にし、本体と繋げる。切替は「閉じて次を開く」実装で**本文の高さが違う**ため枠が
  伸び縮みしていた（実測 body EPUB 542 / PDF 434 / HTML 273 → 枠 777 / 669 / 508）→
  `min-height: min(542px, calc(100dvh - 264px))` で固定し、この面の登場フェードも止める
  （実測 3形式とも **720×779**）。
- **Local Assist（③）**: ヘッダー先頭の「ことばを、整える。」を削除。但し書き（安全のための情報）は
  畳んであるヘルプへ移動し、作業に要る情報（対象文書）だけを上に残す。copy `title` も削除。
- **読むの紙（④）**: 紙に横の余白しか無く、本文1行目が紙の上端に接していた（実測 1px）→
  上下の余白トークンを新設して **30px**（左右は40pxのまま、見開きも維持）。
- **江戸彼岸（⑤a）**: このキャンバスだけ `mix-blend-mode` が無く、不透明のまま本文より手前に
  描かれていた（実測: プレビュー面の紙が 252 → 48 まで低下）→ `multiply` + `opacity: 0.25`。
  **誤った保証の取り下げ（外部レビュー）**: 当初「multiply は紙と文字を同じ係数で暗くするので
  コントラスト比が保たれる」と書いたが、これは一般には成立しない（比は `(L明+0.05)/(L暗+0.05)` で
  同率の暗化でも一定にならず、RGB値と相対輝度も別の量）。テストが示すのは**合成の指定が入っている**
  ことまでで、読みやすさは保証しない。合成後の本文・薄い補助文字・選択範囲・リンク・ダイアログ上の
  見え方は実機受入で確認する。
- **お遊びテーマの強さ（⑤b）**: `Q-THM-1` の DPR cap を一段だけ戻す（normal 1.5→2 / subtle 1.25→1.5。
  フレーム間引きは据え置き）＋オーバーレイの滲み・ビネットを一段強く。
  **無コストではない**: 実DPR 2以上では描画ピクセルの上限が normal 約1.78倍・subtle 約1.44倍になる。
  確認は演出のFPSではなく、文字入力・スクロール・リサイズ・非アクティブ・最小化復帰・Reduce Motion。
- **システムボタン（⑥）**: `trafficLightPosition` を **(21, 27)** へ（モックの内側余白 + バー66pxの縦中央）。
- **タブの演出（⑦）**: CRT/深海の色収差・グローを**タブから引く**（サイドバーの文字だけに残す）。

検証: typecheck / 全Vitest **278ファイル・2,433件** / Vite build / App Store surface **120件**。Rust 無変更。
資料: `reviews/2026-09-12-v3-feedback-3`。
未受入: 江戸彼岸のキャンバスの合成（WebGL はヘッドレスのキャプチャに写らない＝CSS契約テストで固定）、
信号機の位置（ネイティブ）、エクスポート切替の体感、Local Assist の窓、テーマの強さの体感。

## 現在の区切り — 外部レビュー follow-up（P2 / P3・2026-09-11）

ドーン氏のレビューで挙がった2件。どちらも「設計の意図が実際の挙動に届いていない」型。

- **P2 文字コードの1チップ**: select の `value` が常に `save:<現在の文字コード>` で、selected が
  必ず「保存する文字コードを変える」側だった（ネイティブ select / キーボード / VoiceOver は
  selected を基準にするため、安全側の「読み直す」を先頭に置いた狙いが弱まる）。select を
  **アクション選択**にし、`value=""` の**中立 placeholder**（「操作を選ぶ」）を selected に。
  現在の文字コードはチップの表示が示す。操作後は中立へ戻す。aria-label は「文字コードの操作」。
  実測（実アプリの fixture）: `"save:utf-8"` → **`""`**。見た目は不変（select は `opacity: 0`）。
- **P3 確認メニューの残り**: `WorkspaceModeNavigation` の open を無効化する signature に
  `readingOpen`（＝`canReview`）が無く、「確認を開く → 読む」で操作不能な popup が読書面の上に
  残っていた。signature に `canReview` を足し、トリガーの有効条件と同じ由来で閉じるようにする。

検証: typecheck / 全Vitest **278ファイル・2,430件** / Rust無変更。
資料: `reviews/2026-09-11-v3-followup-p2p3`。

## 現在の区切り — 実機フィードバック第2弾・11件（2026-09-11）

1回目の修正を載せた実機で触って出た11件（右上の書き出す／アイコンずれ／信号機の位置／
ペイン見出しの説明／罫線とスクロールバー／えるモードの紙／見開きにならないケース／
差分の上部の空白とデザイン／サイドバーの検索／全体のスッキリ感）。今回は
**実アプリ（`App`）をブラウザに描き、ネイティブ境界だけスタブして実測**した
（`reviews/2026-09-11-v3-shell-look`）。

- **上部バー**: 右上に「**書き出す**」を追加（既存の書き出しダイアログ＝形式ナビ付きを開くだけで
  新しい経路は作らない）。ナビのアイコンは `span` が 14pxのSVGに対して**高さ20pxの行ボックス**に
  なり、ベースラインに乗って文字とずれていた → `inline-flex` で中央揃え（実測 20px → 14px）。
  信号機は `trafficLightPosition y:18` でバー66pxの中心から **9px 上**に寄っていた → `y:27`。
- **ペイン見出し**: 「プレビュー」＋「縦スクロールで見た目を確認」の2段はモック（`PREVIEW / 表示のみ`）より
  説明的だった。説明はホバーへ回し、見出しに残すのは**情報だけ**（アウトラインの注意件数、参照の
  「読み取り専用」＝安全に関わる）。参照ペインの見出しはファイル名に。
- **静けさ（罫線・スクロールバー・紙）**: タブ領域の横線が**3本**（`.tabs-row`＋`.tab-list`＋
  アクティブ下線）あったので `.tab-list` の下線を外し、読み取り操作群の囲み枠も撤去。
  `::-webkit-scrollbar` の自前定義をやめ（macOSのオーバーレイが無効になり常時バーが出ていた）、
  **えるモードの紙をモック準拠のニュートラル**（`#fffefb` / インク `#24362d` / アクセント `#356b50`）へ。
- **サイドバー下端**: ゴミ箱だけだったので「**フォルダ内を検索**」を並列に追加（モック準拠）。
- **見開き（⑦）**: 前付/導入の章が `max-width:min(620px,100%)` で見開き閾値1090pxに届かず、
  1列しか使わない章では紙だけ広がって**右半分が空いていた**。上限を撤去し、紙は**実際に使う列数**に
  合わせる（`data-spread="one"`→455px／`"two"`→996px）。**表示幅だけ**を縮め、flow は見開き幅のまま
  据え置く（縮めた結果で組み直すと列もページ計算も崩れて本文が切れる）。
- **差分（⑧⑨）**: 空の `.reference-editor-host` が **119.5px** を占め、差分が下に押されていた
  （auto行が2つで中身の無いホストにも高さが配られる）→ 同じセルに重ね、上寄せに。入れ子の枠は3段→1段。
  行内の語単位ハイライト（モックの `del`/`ins`）は**未実装の残件**。

検証: typecheck / 全Vitest **278ファイル・2,429件** / Vite build / App Store surface **120件**。Rust無変更。
資料: `reviews/2026-09-11-v3-shell-look`（総合fixture＋サイドバーfixture＋実測値＋スクショ）。
未受入: 信号機の縦位置（ネイティブ）、スクロールバーの出方（ヘッドレスでは再現せず）、
読書面の出入りと章またぎ、えるモードの紙の見え方、差分の行内ハイライトの扱い。

## 現在の区切り — 実機フィードバック11件の対応（2026-09-11）

実機で使いながら気になった点（`3.0気になるところ.md`）の11件を、5スライスで閉じた。
オーナー判断: 二段目の「確認」は外す（上部ナビ1本）／左上の左ペイン開閉は消す／
文字コードは1チップ統合／「読む」は全幅の見開き読書面／演出はタブとサイドバーまで。

- **ステータスバー（⑤⑥）**: ライトテーマで「改行LF」「文字コード」「開き直す」の文字が
  旧・暗色ステータス用トークン（`--status-text`）のままで沈んでいた（PNG画素実測 1.02〜1.03:1）。
  chrome 面の `--text` / `--text-muted` へ統一し **10.48:1**、詳細テキストの `opacity` を撤去して **4.98:1**。
  文字コードは**1チップの2群**（「この文字コードで読み直す」を先・「保存する文字コードを変える」を後）へ統合。
- **上部バー（①③⑧⑨）**: 二段目の「確認」（上部ナビと同じ行き先の二本目）と、左上の左ペイン開閉
  （サイドバー内の折りたたみ・畳んだ後のレールと三重）を削除。ドラッグ領域のダブルクリックで
  **最大化**（フルスクリーンではない）。「保存」は `activeDirty` を見ておらず常に押せたので
  `resolvePrimarySaveEnabled` に集約。
- **設定の文字サイズ（⑩⑪）**: 行ごとの「静かな一ページ」見本は LIVE PREVIEW（モック16）と重複していたため
  外し、**同じ値域へ接続した slider** を併設（数値入力は残す＝モック16の指示3）。
- **電子書籍（②④）**: 「読む」＝全幅の読書面（Reading Focus）。読書中も「書く」で編集へ戻れる
  （従来は上部ナビが全て無効だった）。見開きは**紙幅の計算漏れ**で1列になっていた
  （実測 836px/1列 → 916px/2列）。紙面455px・内側39px（モック04）。
- **お遊びテーマ（⑦）**: 「UI chrome は色収差なし」の除外を解除し、**タブとサイドバーまで**
  薄く載せる（CRT 0.9px/深海 5px・0.10）。ステータスと主要操作ボタンは据え置き。

検証: typecheck / 全Vitest **278ファイル・2,422件** / Vite build / App Store surface **120件**。Rust無変更。
資料: `reviews/2026-09-11-v3-status-chip` / `-top-chrome` / `-settings-type` / `-reader-spread` / `-joke-theme-reach`。
未受入: 実機での文字コード再読込、ダブルクリック最大化、読書面の出入りとページ送り、
ジョークテーマの実描画（WebGL はヘッドレスで写らない）、VoiceOver、200%文字、別窓同期。

## 現在の区切り — v3.0.0（TestFlight準備・2026-09-11）

- npm / Tauri / Cargo の版数を **3.0.0** へ更新（`tauri.conf.appstore.json` の build番号はオーナー管理のため未変更）。
- 検証: typecheck / 全Vitest **275 files・2,403 tests** / Vite build / App Store surface **117 tests** /
  Rust fmt・**385 passed・2 ignored**。
- 資料: `docs/releases/3.0.0-source-tag.release.md` / `3.0.0-app-store-release-notes.md`（TestFlightで確認する項目つき）。
- 署名pkgは未作成。Apple送信・TestFlight配布は未実施。次は build番号を更新して `npm run candidate:app-store-pkg`。

## 現在の区切り — 07・11レビュー対応（2026-09-11）

- **P1**: 「書く」でレビュー面だけ閉じ、提案は保持。面が本文を覆う間は `.editor-pane` を `inert` に。
- **P2**: レビュー導線に「領域を開示 → 再検証 → フォーカス（再試行）」を組み込み／低い窓の旧 `max-height` を撤去（640・680・200%でも未被覆0）／形式の往復で入力と対象を保持（`useExportDrafts`）。
- **受入テスト**: `null===null` で成功していた比較を実在＋包含＋単一性へ。往復の統合テストを追加。
- テスト 275ファイル/2,403件。資料: slice-07 / slice-11 のREADME。

## 現在の区切り — スライス11: 書き出しの形式ナビ（2026-09-11）

- 共通のダイアログ枠に**形式ナビ**（EPUB/PDF/HTML）を置き、同じ画面で形式を選べるようにした。
- 切替は「いまのを閉じて、選んだ形式の既存の準備を呼ぶ」だけ。3コマンドは残置、native別窓は新設していない。
- HTMLの本全体非対応の理由は維持。実アプリで PDF→EPUB→HTML の切替を実測（`role=dialog` は常に1つ）。
- 証跡 `docs/reviews/2026-09-11-v3-slice-11/`。テスト 274ファイル/2,393件。
- 残り: 05/12/13/18 は判断待ち。

## 現在の区切り — スライス07: 差分レビューの本文面化（2026-09-11）

- 生成された案を**主編集領域**（`.reference-editor-host`）で読む。右下のフローティングをやめた。
- 面は本文領域いっぱい（実測 1440×850 で 1440×850・offset 0,0）。長い差分は面の内側だけがスクロール（515 < 2669）。操作は下端固定（余白20px）。
- 機能は不変: 生成経路を増やさず、適用は既存の単一ライタのまま（構造テストで同一参照を固定）。反映後は消費されて編集面へ戻る。
- 証跡 `docs/reviews/2026-09-11-v3-slice-07/`。テスト 272ファイル/2,386件。
- 次: 11（形式ナビ統合）。05/12/13/18 は判断待ち。

## 現在の区切り — スライスE-2: 見開きの紙面・設定の境界とLIVE PREVIEW（04/16/17）（2026-09-11）

- 画面04: `.ebook-page-sheet` を紙面化（不透明な紙+1px罫線+影+角丸3px）、中央ガター 6px、`role="progressbar"` の進捗バー。
- 画面17: 可用性をカード1枚へ一本化し、境界4枚（外部AIへ送信しない/反映は自分で/勝手に保存しない/対象は選んだ文章）。
- 画面16: 保存済みの値だけで本文プレビュー面。行間は D06 のため 1.9 固定。
- 証跡 `docs/reviews/2026-09-11-v3-slice-e2/`。テスト 270ファイル/2,370件。
- 残り: 05（本の構成の専用面）・12（Import専用2ペイン）・13（復元の3領域）・18（使い方。Helpは英語のみの既決と衝突するため判断待ち）。

## 現在の区切り — スライスE-1: 検索・構造のヒント・書き出し（09/10/11）

- **09**: 一致範囲だけを `<mark>` で着色（backend の column を使用）、ファイルごとの件数バッジ、
  `total_files_matched` を Rust に追加して「2 ファイルに一致 · 3 件（走査 7 ファイル）」と区別表示。
- **10**: 構造のヒントを「何が起きているか／なぜ／該当箇所へ」の3要素カードに。
- **11**: 主操作を「書き出し先を選ぶ」へ統一（EPUB/PDF/HTML 3言語）、HTML に本全体が選べない理由を追加。

ローカル270ファイル・2,368件、cargo 383件が成功。
残り: **05本の構成・12Import・13復元・04見開き**の専用面（1スライスずつ）、形式ナビ統合は未決。
[実装と証跡](reviews/2026-09-11-v3-slice-e1/README.md)。

## 直前の区切り — スライスC: Local Assist の状態・文言・失敗（06/07/21/22）

- **07**: 反映後は反映ボタンを消し「未保存」の案内へ（同じ案を再度「採用」させない）。追加・削除の
  凡例（記号は DiffBody と同じ - / +）を追加。**本文面化は別スライス扱いのまま**。
- **21**: 停止の文言をモックへ（生成を停止／停止処理中…／生成を停止しました）。取消・ロック・
  古い応答の除外は既存契約のまま。
- **22**: 生の内部エラーを画面に出さない（別窓は短い一般文言）。サイドバーは内部メッセージを分類して
  **理由別の短い案内**を出し、**「もう一度試す」**（既存の送信経路）を追加。失敗面は `--conflict` の淡い面へ。
- **06**: 入力を下端固定（フォームの max-height:45vh と内部スクロールを撤去）＋対象枠に実データの抜粋。

ローカル269ファイル・2,365件、typecheck 成功。未受入: 実機での停止→停止処理中の一連（T-03）、
別窓の native 目視。[実装と証跡](reviews/2026-09-11-v3-slice-c/README.md)。

## 直前の区切り — スライスD: 保存の衝突（14）と画像プレビュー（24）

モックの要求に対し、**画面14は版カードが無く**、**画面24は倍率操作が無かった**。

- **14**: 「このウィンドウの編集」「ディスク上のファイル」の2版カードを追加。手元の文字数はバッファの
  実データ、ディスク側は本文を読まず `get_file_metadata` のバイト数と最終更新だけ（読めない数字は
  出さない）。notice「この段階では、どちらの内容も上書きしていません。」を追加し、**主操作を
  「差分を確認」**へ。外枠は 680×34×角丸13px、低い窓では操作列を固定。
- **24**: 倍率（25〜400%）を表示変換として追加。**100% = 画像1px = CSS1px**、**fit は 100% と別物**
  （大きい画像は100%未満、小さい画像は1で止める）。`overflow: auto` + `safe center` で
  拡大時も端へ到達できる。相対パスと形式を実データから追加（保存系の操作は置かない）。
- fixture は**ネイティブ境界だけ**をスタブし、実装と同じ経路で確認（680×581・カード各299px、
  2560×1708 が fit 43% → 150% で3840px・スクロール可）。

ローカル267ファイル・2,355件、typecheck・App Store surface 117件が成功。
未受入: 実機での外部変更からの到達（T-04）、画像の巨大/破損/透明/権限、低い窓での操作列。
[実装と証跡](reviews/2026-09-11-v3-slice-d/README.md)。

## 直前の区切り — 江戸彼岸をモックの明色へ（画面20）

モックが定義するテーマは `:root`・`.dark`・`.edohigan` の3つだけで、**江戸彼岸は明色**
（紙 `#fffcf8` / 地 `#fbf4f2` / インク `#453735` / アクセント `#975b68`）。実アプリの暗色「薄暮」
（`#2a2030`）は真逆だったため、オーナー判断（振り切る）でモック準拠へ作り替えた。えるモードも
暗色系グループから外し「机 `#fbf4f2` の上に紙 `#fffcf8`」へ。装飾は明るい桜空へ移し、
花びらを左右の余白だけに限定、前景オーバーレイの z をモーダルより下げた。

検証中に**えるモードの分割バーが窓の約38%（1440×850で323px）を罫線色で覆う**既存不具合を見つけて直した
（ライトテーマでも同様に出るためテーマ非依存）。[実装と証跡](reviews/2026-09-11-v3-edohigan-light/README.md)。

ローカル264ファイル・2,329件、typecheck・Vite・App Store surface 117件・cargo 383件が成功。
未受入: WebGL装飾の実機目視、VoiceOver、200%文字、別窓同期、再起動後の保持。

## 直前の区切り — 狭い窓のサイドバー（画面23）

≤1100pxではサイドバーを**表示上だけ**畳む（保存設定を持たず、利用者の開閉は幅が変わるまで優先）。
1440=開く／1024=畳む／トグルで開く／1440へ戻すと元の描画、を実測。`matchMedia` 購読のフックと
純関数に分離し、localStorage へ書かないことをテストで固定。[実装と証跡](reviews/2026-09-11-v3-compact-sidebar/README.md)。

ローカル264ファイル・2,326件、typecheck・Vite・App Store surface 117件が成功。
残差：1024で畳むとエディタ564pxで2面（モック目安630px）。container閾値780pxのためで、調整はオーナー判断。

## 直前の区切り — 設定の外枠寸法

設定ダイアログをモックの基準寸法へ（1100×752、左レール200px、レールのパディング23×14・項目min-height40px、
アイコンなし）。低い窓では縮む。実測は1440×850で1100×752、960×640で912×592（横スクロールなし）。
[実装と証跡](reviews/2026-09-10-v3-settings-frame/README.md)。

## 直前の区切り — focus ring・ガター境界・領域境界

レビュー指摘に沿って、**focusの自動検査が実UIのリングを見ていなかった**問題を閉じた。薄めたリング9箇所を
意味トークン `--focus-ring`（既定 `var(--accent)`）へ置換（light 2.40:1 → 5.85:1、shokou 2.11:1 → 4.30:1）。
`--cm-gutter-border` を全テーマ `var(--border)` に一本化（yakou 1.22:1 → 1.55:1 等）し、
**タブ群→文書・文書→ステータスの2境界だけ** `--border-strong`（約2.2:1）へ。証跡の日付もJSTへ是正。
[実装と証跡](reviews/2026-09-10-v3-focus-and-boundaries/README.md)。

ローカル261ファイル・2,314件、typecheck・Vite・App Store surface 117件が成功。

## 直前の区切り — 「実装途中感」3点の手直し

サイドバーの「No folder open」二重表示、上部ツールバーの「Hazakura Editor」二重表示、
プレビュー上端の空白（表示ツールバー行の右半分が単色98.8%で空いていた）を直した。
[実装と証跡](reviews/2026-09-10-v3-rough-edges/README.md)。

ローカル260ファイル・2,309件が成功。

## 直前の区切り — UI 第二調整（境界線の階層）

段階2（light/darkへモック配色、chrome面トークン新設）を外部レビューでAPPROVE。面の分離は実測1.06〜1.13:1で
「1pxの罫線が分離を担う」状態だったため、オーナー判断で **B案＝面の構造は変えず罫線だけ一段強める** を実施。
`--border` を紙面比 1.54〜1.55、`--border-strong` を 2.18〜2.22（差0.63〜0.68）へ全7テーマで揃え、
focus（`--accent` のoutline）3:1以上と `theme-palette.json` ＝ CSS `--chrome-surface` の同値を自動検査に固定した。
[実装と証跡](reviews/2026-09-10-v3-border-hierarchy/README.md)。

ローカル259ファイル・2,304件、typecheck・Vite・App Store surface 117件が成功。cargo test 383件も段階2で確認済み。
実描画で罫線の画素が `#dce2d9`→`#c7d2c5` に変わることを同座標で確認。

## 次のまとまった区切り — モック起点で引き直した優先順位

これまでの棚卸し（`v3-mock-gap-inventory.md`）は**自分の作業ログ起点**だったため、モック側の要求体系
（スライスA〜G／未決D01〜D16／横断シナリオT01〜T10）を通していなかった。画像モックと24ページを
起点に総当たりで突き合わせ直した結果が [モック再点検](reviews/2026-09-11-v3-mock-recheck/README.md)。

**訂正**: 「モック対応はすべて完了」ではなく、モックのスライスでは **C・D・E がほぼ未着手**、
**F は15の外枠のみ**、**G（native受入）と T01〜T10 は未実施**。

確定した事実（実証済み）:

- **モックが定義するテーマは `:root`（ライト）・`.dark`・`.edohigan` の3つだけ**。yakou/shokou/shinkai/crt は
  アプリ独自。そして**モックの江戸彼岸は明色**（`#fbf4f2`/`#fffcf8`/`#453735`/`#975b68`、PNG実測でも紙 `#fffcf8` が47.9%）で、
  実アプリの暗色 `#2a2030` と**真逆**（画面20）。旧棚卸しの「等価定義がない5テーマ」は edohigan について誤り。
- 江戸彼岸の装飾がモーダルより手前（`--z-crt-top`=1200 > モーダル100／パレット1100）＝既知の不整合。
- 専用面が丸ごと無い画面が5つ: 05（本の構成）・11（形式ナビ）・12（Import 2ペイン）・13（復元3領域）・18（使い方）。
- 14（保存の衝突）に**2版カードが無い**、17に**capabilityカードとprivacy-gridが無い**、
  09に**一致強調が無い**、24に**倍率操作が無い**、01に**補足カード・補助リンク・注記が無い**。

優先順位（効く順）:

| # | やること | 種別 |
| --- | --- | --- |
| 0 | ~~画面20の明暗を決める~~ → **モック準拠の明色で実装済み**（`2026-09-11-v3-edohigan-light`） | 完了 |
| 1 | ~~江戸彼岸オーバーレイの z~~ → **完了**（あわせてえるモードの分割バーも修正） | 完了 |
| 2 | ~~スライスD: 14の2版カード・24の倍率/fit~~ → **完了**（`2026-09-11-v3-slice-d`） | 完了 |
| 3 | スライスE（一部完了）: 09/10/11 は完了。**05・12・13 の専用面と 04 見開きが残り** | 実装（量大） |
| 4 | ~~スライスC: 06・07・21・22~~ → **完了**（07の本文面化のみ別スライス、`2026-09-11-v3-slice-c`） | 完了 |
| 5 | スライスF: 17・18 の説明面 | 実装 |
| 6 | T01〜T10 の横断シナリオ | 検証（実装後） |

各スライスは「1スライス＝1コミット＝証跡1ディレクトリ」の既存運用で進める。

## Held / Separate Work

- 本番のモデルDL・カタログ・開示はv3.1のC-1/C-2ゲート待ち。fixtureベースのC-1配管
  （Developer/GitHubレーン限定・カタログ未公開）は先に進めてよく、本番identityはリリース前に
  カタログ確定・実験を経てpinする。MLX M-0bも停止を維持。
- **v3.1 追加レーン C-3（オーナー決定 2026-09-22、スライス3まで実装）:** Apple-hosted 以外のモデルソース
  （Custom Models ディレクトリ、ユーザー明示登録の外部 resource folder、`.aimodel` 単体指定）を
  同じモデル管理・選択・生成経路で扱う。設計とゲートは
  [モデルソース抽象化](core-ai-model-source-abstraction.md) に固定した。C-1 / C-2 を止めず、
  app-managed Custom Models は既存 registry / UI / helper の選択・生成経路へ接続した。外部登録と
  security-scoped bookmark は次の独立スライス。任意URL取得・自動DL・モデル店は Non-Goal のまま。
- 新しい書体/行間/永続設定、native別窓、Importの確定前ステージ、画像倍率は別仕様。
- UI刷新とnative runtime再編・新SDK採用を同じ変更へ混ぜない。
- 保存済み原稿、既存Apply/Undo/no auto-save、R2-cの完了/取消mutex境界を広げない。
- App Store設定の既存未コミット変更を保持。署名・公開タグ・アセットを変更しない。

## Sources

- [現状](current-status.md) / [引き継ぎ](handoff.md)
- [v3製品計画](v3-product-completion-plan.md) / [版別方向](roadmap.md)
- [安全境界](security-boundary.md) / [Assist境界](assist-surface-strategy.md)
- [実機確認](smoke-checklist.md) / [公開前確認](release-pre-check.md)
- [v2.9品質履歴](reviews/2026-09-08-v2.9-quality-hardening.md) / [候補証跡](releases/2.9.0-source-tag.release.md)
