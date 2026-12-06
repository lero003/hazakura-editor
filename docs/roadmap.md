# Roadmap

Status: Operational
Scope: 第一世代の配布計画と第二世代の開発方針
Authority: Medium
Last reviewed: 2026-12-03（第二世代の統合開発ビルドと正式判定の区分）

Hazakura Editor 5の配布版はSwift製です。[GitHub直接配布の手順と機能範囲](next-native-direct-release.md)を参照してください。初回のGitHub版はMarkdownの編集・読書・書き出しに対応し、AI推敲は開発構成・旧版に限られます。

## 現在の方向

Hazakura EditorはMarkdown-first Safe Editor。「Markdownで書き、本として読み、ローカルAIで整える。」を
UI/UXと日常導線の完成度で深める。**第一世代**（Tauri / React / CodeMirror / Rust）のテーマ候補の
受け入れと配布計画は変更しない。**[第二世代](#第二世代設計)** は別レーンでmacOSネイティブに再構築する。
[メモと縦書き](#メモと縦書き)は製品価値として残し、第二世代では採否・実装方法・優先順位を再評価する。
LLM機能の追加はモデル能力と推論基盤の再評価まで保留。

実装・公開・候補の最新状態は[現状](current-status.md)、着手順は[作業キュー](current-work.md#active-queue)へ。
下表と版別記録は第一世代の当時の判断の根拠として保持する。最新の出荷状態を表すものではない。

| 対象 | 方針決定時の状態 |
|---|---|
| 公開版 | v3.2.1（2026-10-14オーナー報告。公開build/source対応はこの作業で未再確認） |
| 審査提出報告 | v3.3（2026-10-19オーナー報告）。提出build/sourceとApple側の審査状態は独立未照合 |
| ソース版 | 3.4.1。江戸彼岸をthree.jsの二層情景（夜明けの空・光・枝・花弁）とすりガラスの紙へ刷新。[記録](releases/3.4.1-edohigan-scene.md) |
| 基準配布証跡 | v3.3の旧ローカル署名候補を保持。提出済みbuildやv3.4候補と混同しない |
| 現行キュー | v3.4署名候補の7テーマ、長文/IME、L Mode/Reader、Retina、200%文字、VoiceOver等の実機確認。[テーマ刷新の確認範囲](reviews/2026-10-19-theme-regression-review.md) |
| 採用判断 | rfdとUTF-8 SIMDを維持。HTTP/PDF/日本語codecはOSへ委譲。legacy処理の遅延、先行する圧縮の約1.8 MB増とparser多様性低下を評価 |
| 全体計画 | `docs/v3-product-completion-plan.md` |
| Assist技術計画 | `docs/v2.9-v3-local-assist-plan.md` |

最新署名候補のbuild情報は `docs/internal/app-store-candidates/latest.json` を参照する。
旧候補は同ディレクトリの版・build別記録で照合し、最新候補の記録と混同しない。
公開版との同一性は候補記録だけから推定しない。

## Phase Decision — 2026-09-09（2026-10-19追補）

| 版 | 主題 | 完了の目安 |
|---|---|---|
| v2.9 | 公開済みの日常品質とSystem-only改善 | 保存・復旧等の修正履歴を維持。公開報告から未記録の個別試験を合格にしない |
| **v3.0** | **UI/UX刷新・アプリの完成度・Local Assist architecture整理** | 編集→読書→提案確認→出力と失敗/復旧の一貫性、全テーマ/狭幅/実機、System共通契約とAFM評価 |
| **v3.1** | **Core AIの実利用・海外App Store展開** | allowlistモデルを明示入手・検証・選択・生成・削除できるC-1/C-2と、英語を入口にした製品/ストア情報・対象地域・価格・サポート導線の受け入れ |
| **v3.2.0** | **依存関係更新** | npm/Rustの更新、CIとローカルbuild、同一候補の実機受け入れ。Core AI SwiftPM runtime pinは維持 |
| **v3.2.1** | **ワークスペース一覧の外部変更追従** | アプリ復帰と表示中10秒間隔・手動更新で直下と展開中フォルダを確認。展開・選択・スクロールと未保存原稿を維持し、古い応答を拒否 |
| **v3.3** | **依存の自律化・初期整理** | 棚卸し、CodeMirrorの実利用に沿う依存宣言整理、PDF二経路の維持／限定／除去の判断。全撤去・自作を完了条件にしない。詳細は `dependency-autonomy-plan.md` |
| **v3.4** | **テーマ演出の刷新と調整** | 光・素材・運動・光学のS0〜S10。演出負荷を一定許容し、light/darkの静けさを維持。同一署名候補で7テーマ・長文/IME・L Mode/Reader等を受け入れる |
| 初期整理後（版割り未定） | メモで見直しと再開を支える・縦書きで読む | 方向性を採用。手動メモと編集ルールのひな形、縦書きReaderから段階化。AI支援は品質再評価後 |

添付24画面は[v3製品計画](v3-product-completion-plan.md)で採否を整理する。
モデル管理はv3.1に維持し、v3.0ではSystem経路で共通基盤を検証する。
海外展開はモデル配布とは別レーンで先行できるが、v3.1の公開判定では同じ提出候補へ合流する。
PCC、クラウド推論、ツール実行、workspace indexingは採用しない。
AFM/SDK評価とUI刷新は分け、各スライスで既存の安全契約を確認する。

## 現行 — v3.4テーマ演出の刷新（2026-10-19）

テーマ刷新S0〜S10と直近の不具合調整をv3.4へ分け、審査提出済みのv3.3を変更対象にしない。
演出の豊かさと一定の描画負荷を許容し、light/darkの静けさを維持する。
対象はpresentation層で、紙面・組版CSSはL Mode/Readerにも作用する。
Markdown source・保存形式・書き出し内容・実行/path/AI境界は維持し、依存を追加しない。
[計画](theme-atmosphere-brushup-plan.md)・[調整と検証](reviews/2026-10-19-theme-regression-review.md)・
[候補記録](releases/3.4.0-theme-atmosphere.md)を参照する。署名候補のGUIと配布受け入れは別ゲート。

## v3.3依存の自律化・追加削減の記録（2026-10-17）

製品の仕様・修正・保守を自分たちで制御できる範囲を、小さく増やす。
オーナーの実装依頼に基づきsource版を3.3.0へ進め、実利用モジュールの直接宣言と
不要な `codemirror` 束の除去を実装した。view 6.43.13と他の実効版を維持する。
固定範囲 `5e3310aa..995df92c` の外部静的レビューは指摘なしとの報告を受けた。
追加依頼で、main窓の背景効果をTauri標準APIへ集約し、直接window-vibrancy 0.8.1を外した。
Sidebar/Activeを維持し、Tauri経由0.6.0は残す。
続く追加削減ではnpm dialogを固定IPC adapterへ集約し、Tauri platform defaults/Foundation featureを絞り、
asset圧縮を外した。HTTPS画像はNSURLSession、PDFはhelperとin-processのPDFKitへ集約した。
PDF維持の初期判断は履歴に残し、20 fixture、helper不在/失敗、Vision OCR等の追加試験から採用を見直した。
10月14日時点の保守的なmacOS Cargo集合は301→254件。圧縮無効化の容量増、timeout差、
独立parser多様性の低下を記録し、当時の6変更の個別撤回を照合した。
10月17日の追加ではdialogを同じrfdへ直接集約し、日本語codecをiconvと限定的な互換処理へ委譲して247件へ削減。
encoding_rsはtest/非macOS fallback、simdutf8はUTF-8に残す。App StoreのAgent専用CSS等も除去した。
UTF-8の測定時間は同程度だが、legacy処理は遅くなる。大きなlegacy workspaceは同一候補で受け入れる。
今回4変更も個別撤回して解決・noticeを照合した。撤回後のnative compile・runtime・全UI操作は未実施。

初期整理は新機能より先に行うが、PDF削除や全依存の自前化をメモ・縦書きの前提にしない。
パーサー・sanitize・TLS暗号処理・AI・React/Tauri/CodeMirror本体は自作しない。保守更新は継続する。
[最新の変更と検証](reviews/2026-10-17-dependency-reduction.md)、
[先行変更の記録](releases/3.3.0-dependency-autonomy.md)、[計画・採否](dependency-autonomy-plan.md)を参照。
この節は当時の候補記録であり、v3.3の提出build/source対応は独立未照合。

## メモと縦書き

2026-09-26 方針採用。利用者が **読み返して気づきを残し、日をまたいで直し、自分の方針で原稿を仕上げる**
ことを次の製品価値にする。以下は第一世代で採用した方向性であり、機能の実装・出荷を示さない。
第一世代はv3.3の依存初期整理の受け入れ後に具体的な版・UI・保存方式を個別設計で決める。
第二世代は[Phase 3](#phase-05)で必要性・実装方法・優先順位を改めて評価する。

| テーマ | 利用者に届ける価値 | 最初の範囲 |
|---|---|---|
| 見直しメモ | 通読中の気づきへ戻り、修正を終えられる | 単一原稿のReaderで手動メモ、未解決一覧、原文への復帰、完了・削除 |
| 再開メモ | 日が空いても次にすることを思い出せる | 原稿ごとに「次にやること」を短く残し、既存の位置復帰とともに参照 |
| 編集ルールメモ | 文章の目的・語り口・表記・例外を自分の言葉で残せる | 自由記述のひな形を用意し、利用者が書き足す。AIなしで作成・編集・参照できる |
| 縦書き | 日本語の原稿を縦書きで読み返し、刊行物へ届ける | 単一原稿の縦書きReaderから開始。原文復帰と横書き切替を受け入れた後、既存EPUBの縦書き出力へ進む |
| AIによるメモ作成支援（条件付き） | 編集ルールを言葉にする負担を減らせる | 明示依頼と選んだ原稿・メモを基にひな形や内容の候補を作り、利用者が確認・編集して採用 |

メモ系は見直しメモを起点に、再開メモ、編集ルールのひな形へ小さく進める。
表記ルールは **メモとして書き育てるフォーマット** を中心とし、自動検査・矯正エンジンは
今回の採用範囲に含めない。AIでメモを作ることと、そのメモを本文の推敲へ使うことは
別スライスとし、どちらも実原稿品質の評価後に明示操作・候補確認・採用の流れへ接続する。
縦書きはLLM拡張を待つ条件を外し、メモ系とは独立して設計・受け入れできる柱にする。

メモの保存場所、ファイル移動・外部編集時の扱い、持ち運びと削除は実装前に固定する。
本文やfrontmatter、書き出しへメモを黙って混ぜず、原文との対応を失った見直しメモは
再指定を促す。AIはメモや本文を自動更新せず、原稿を自動収集しない。
具体例と到達点は[執筆体験の計画詳細](post-v3.1-writing-completion-draft.md)を参照する。
DOCX、読み上げ、仕上げ前の確認は引き続き別の検討候補。

## 第二世代設計

2026-11-25 オーナー決定。Tauri／CodeMirrorを維持した段階的な置換と、全面刷新を見送る旧方針に代え、
**同一リポジトリ内の独立した `next/` をmacOSネイティブアプリとして再構築する**。
第一世代のソース・ビルド・候補・配布履歴を維持し、専用ブランチで別々にビルド・起動・テストする。
開発用のBundle ID・データ保存領域を分け、第一世代の削除や正式な置き換えは品質確認後に別途判断する。

- **Swift** でアプリとコアロジック、**SwiftUI** で主要UI・設定・ナビゲーション・状態表示を担う。
  編集・文字描画・IME・Undo/Redoは **AppKit / TextKit 2** を使い、SwiftUIだけに固執しない。
- ファイル操作・PDF・OCR・セキュリティ・描画にはApple標準フレームワークを優先する。
  Tauri・React・CodeMirror・npm・Cargoに依存せず、既存Rust資産は明確な技術的理由がある場合だけ個別検討する。
  WebViewはアプリUIの基盤にせず、HTMLプレビューや書き出しなどの限定用途に限って比較する。
- UIとドメインを分け、文書の同一性・編集中の状態・保存済みの版・復旧状態を区別する。
  非同期処理の所有者・取消・結果を反映する条件を決める。既存コードは逐語移植せず、安全性・保守性・性能・UXを比較する。
  依存削減だけを目的にした自前実装や、先回りした互換層・抽象化は避ける。
- **初回検証の暫定基準：** macOS 26を暫定のdeployment targetとし、Swift 6.2以上、対応するXcodeのmacOS SDK、Apple Silicon（arm64）の開発機から始める。製品の最低OS・対応機種（Intelを含む）・配布方式は未確定。クロスプラットフォーム対応は当面の要件に含めない。

### Phase 0–5

| Phase | 範囲と次へ進むための確認 |
|---|---|
| **0：再設計** | 第一世代の機能・安全契約・テストを棚卸しし、継承／再設計／廃止／保留を分類。Swiftの責務分担、対応OS・ハードウェア・配布方式を検討し、独立プロジェクトとテスト環境を整える。 |
| **1：エディタ基盤** | SwiftUIの基本アプリにTextKit 2のMarkdown編集面を接続し、文書・タブ・編集状態を分ける。日本語IME・Undo/Redo・長文編集を確認し、起動時間・メモリ消費・描画性能を測る。初回は合成原稿のメモリ内スクラッチに限り、実ユーザーのファイルを開かず、書かない。 |
| **2：Safe Editor** | 選択範囲内のファイル・ワークスペース、明示保存・保存競合・未保存原稿復旧、文字コード・改行コード、Non-Git Diff、サンドボックス・権限管理を設計し、失敗時に原文が失われないことを確認する。 |
| **3：Hazakura固有の体験** | Markdownプレビュー・L Mode・Reader / Book Scope・テーマ／Zen Mode・各形式の書き出しを、原文を変えない体験として検討・実装する。メモと縦書きはここで再評価する。 |
| **4：ローカルAI** | [Local Assist設計](next-native-local-assist-design.md)に沿い、System／Foundation Models と Core AI の機能・対応条件を継承する。提案・採用と推論ジョブを分離し、System の公開API直接呼出し、Core AI の隔離と公開APIへの部分置換を実測で比較する。既存のApple-hosted配信・選択・外部登録は配布レーンを守る。ネットワーク推論へのフォールバック・ツール実行・自動採用／保存は入れない。 |
| **5：製品化** | 第一世代との機能・品質比較、既存データと設定の移行設計、実機テスト、署名・公証・App Store配布の確認後に、正式な世代交代の可否を判断する。 |

順序・範囲は調査と実測で調整する。表は実装済み・受け入れ済み・出荷予定を示さない。

[第二世代の製品候補](next-native-candidate-plan.md)には既存原稿の編集・上書き保存、選択範囲での改名・ゴミ箱移動を含める。オーナーが作業の流れを試せる統合開発ビルドを先に作り、正式候補の固定・実機受け入れとは分ける。

### 日常利用から世代交代まで

第二世代は [PR #71](https://github.com/lero003/hazakura-editor/pull/71) で統合した。以後は `main` の `next/` を更新する。直近の着手順は[作業キュー](current-work.md#active-queue)を正本とする。

#### P0 — ファイルを開く・編集する・保存する

[明示選択したファイル／フォルダを開き、編集・保存する導線](next-native-file-access-p0.md)を最優先で整える。実体・版・書込み条件が確認できた同じ原本は、明示 `⌘S` で追加確認なく保存する。外部変更・差し替え・保存先の衝突では無断で上書きせず、確認・比較に進む。書けないときも読めた本文と復旧を保ち、条件を満たす明示再選択や未使用名への保存を案内する。P0実機確認と並行して、安全契約を守る機能開発・統合を進める。合成ケースの網羅は着手条件にしない。

[補助検証](next-native-file-access-p0.md#合成検証と次の判定)では、実App Sandboxのコンテナ内で合成原稿の保存・救出を確認した。LaunchServicesの配送ではファイル単独で親へのアクセスが拒否され（`S06` 相当）、親フォルダ自体の配送では原本保存を確認した。合成APFSイメージのマウント条件による保存可否も別に確認したが、いずれも実際の選択パネルの結果ではない。[S6aの実ピッカー](next-native-acceptance.md#s6a-sandbox-original-save)、実IME、Finder／Dockの手操作、Google Drive／iCloud Drive、物理外付け（APFS／exFAT等）とSMBは未測定。[候補計画のP0ゲート](next-native-candidate-plan.md#p0-file-access-gate)を通すまでは候補を固定せず、新規の署名作業・配布・フェーズ移行に進まない。

#### オーナー向け統合開発ビルド

目標は、オーナーが日常の主要操作を一通り試せる通常開発版の統合 `.app`。優先順は **①明示ファイルアクセス → ②Core AI／Local Assist → ③画像・Markdown編集・プレビュー → ④バックアップ・Non-Git Diff・L Mode・Reader／出力 → ⑤暫定上限の実用性評価**。各導線を通常版の編集・保存・復旧につなぎ、CI復旧と回帰確認を並行する。上限は数字の差ではなく、目的の操作を完了できるか、原稿を保って続けられるかで判断する。第一世代とデータ領域を分け、隔離環境の合成原稿で試す。[完了条件と試用の範囲](next-native-candidate-plan.md#integrated-development-build)を参照。

#### 正式候補と世代交代の判定は別工程

主要導線と基本安全性が揃った段階で、第一世代の署名設定と既存macOSアプリ枠を利用する **v5.0.0 の内部TestFlight** を目指す。[準備と合否の区分](next-native-testflight.md#v5-内部テストへ進む条件)に沿って、開発と並行できる静的検査・別IDの実機QAを先に進める。同一IDで既存版を置き換え得るため、インストール環境の隔離・旧データの保全・切戻しを確認する。オーナーの開発ビルド試用は、正式受け入れ、署名、Appleへの送信、テスター配信、製品公開、移行・世代交代の承認ではない。

下表は Phase 0–5 を置き換えない。複数フェーズにまたがる日常作業を、正式候補と世代交代の判断に使う比較観点として残す。今の着手順や統合ビルドの必須項目を並べた表ではない。差の根拠と未確認項目は[第一世代との監査](reviews/native-ui/first-gen-parity.md)、正式候補の必須条件は[候補計画](next-native-candidate-plan.md#正式実機受け入れに入る前の実装完了条件)を参照する。掲載は実装済み・出荷確約を示さない。

| 順 | 到達点 | 次へ進む目安 |
|---|---|---|
| **0. 比較対象を固定**（Phase 0–1） | ブランチ統合は済み。予備確認に使う両世代の版・ビルド／SHA・配布レーン・OSを固定し、隔離アカウントと合成原稿で、保存・競合・復旧・日本語IME・子孫フォルダ権限を比較する。 | 基本導線の不合格を先に処理する。開発版の起動、別IDのSandbox QA、正式候補の受け入れ、TestFlightの結果は混ぜない。[TestFlight手順](next-native-testflight.md)の90255対策は署名済み再生成とApple受理が別。 |
| **1. 毎日の作業に戻れる**（Phase 2） | 最近のワークスペース、保存済みタブと編集位置の再開、クイックオープン／横断検索と行ジャンプ、子階層の操作、Finder等の入口。先に最近のフォルダを1件再開する小さなスライス。 | 許可が有効な作業に戻れる。失効・移動・権限拒否は見分けられ、未保存原稿を上書きしない。検索は選択範囲で明示実行し、起動時索引は持たない。 |
| **2. 普通の原稿や資料を扱える**（Phase 1–3） | 容量・最長段落・行数・タブ・一覧・検索・表・章数を別々に計測。既存予算の見直し、段階表示、非アクティブタブの資源解放を比較する。 | 代表的な原稿で開く／入力／切替の応答とメモリを比較し、境界前後で「何ができないか」「どう続けられるか」が分かる。上限を一括撤廃しない。 |
| **3. 安全に保存し、戻せる**（Phase 2・5） | 保存して閉じる／別原稿として作業を続ける、外部更新、原本・編集中・バックアップのNon-Git Diff、履歴・クラッシュ復旧・Undoを区別する。移行の可否と手順は正式な交代時に別判定。 | 競合・取消・権限拒否でも本文と復旧を保つ。第一世代の保存手順・Book構成・下書きの扱いを案内できる。現候補の非移行方針と両世代のデータ分離は維持。 |
| **4. Markdownを気持ちよく書ける**（Phase 3） | 行番号・見出し操作・基本の編集支援、プレビューの位置連携、同意済みローカル画像を優先。L ModeとZen Modeは、集中表示・タイプライター・本文の最大幅・余白・不要UIの非表示を別々に評価する。 | 変換確定・選択・Undo・編集位置を失わず、原文は表示だけで変わらない。表示補助はIDE化せず、必要な警告を隠さない。 |
| **5. 本として読み、届けられる**（Phase 3・5） | Book ScopeとReaderの章移動・読書位置・原文復帰、既存原稿の改ページ指定、図版、HTML／PDF／EPUBを比較。構成の明示インポートは正式交代に向けた検討候補。 | 途中から読み返し、該当行へ戻れる。成果物を別アプリで読み、章順・表・図版・改ページ・末尾を確認する。 |
| **6. Local Assistを一連の操作として使える**（Phase 4） | プリセット・自由指示・追加指示、進捗・取消・再試行、差分・採用・Undoを比較。SystemとCore AI、モデル管理と実生成、開発版と配布レーンを分ける。 | 対応環境で適切な実モデルを検証し、利用不可でも編集／保存を妨げない。自動採用・保存・外部推論への切替は行わない。 |
| **7. 製品候補を受け入れ、世代交代を判断**（Phase 5） | 狭幅・明暗・文字拡大・日本語／English／かな・キーボード／VoiceOverを横断し、視認性と操作の一貫性を整える。候補固定後に[実機手順](next-native-acceptance.md)と[受け入れ記録](next-native-acceptance-record.md)で結果を残す。 | 一週間相当の「再開→探す→開く→書く→保存／復旧→読み返す→出力」を同等の原稿で試す。重大な回帰が残る、または安全に関わる試験が未測定なら交代しない。正式署名・配布・交代はオーナーが別々に判断する。 |

[第一世代UX監査](reviews/native-ui/first-gen-parity.md)は操作差を見つける資料で、着手順は[作業キュー](current-work.md#active-queue)、候補の完了基準は[候補計画](next-native-candidate-plan.md)を正本とする。監査で差が見つかっても、日常作業が止まるか、原稿を危険にさらさず続けられるかを先に確かめる。データ保全・日本語IME・失敗からの復帰は順番を待たず、各段で回帰を止める。第一世代は操作の目的と期待される結果の比較基準であり、同じ実装・機能数・テーマ数は求めない。名称、対象、ショートカットと実際の結果を照合し、追加手順・再選択・失った作業状態を[実機手順](next-native-acceptance.md#一週間相当の日常比較)で記録する。最低OS・Intel・配布レーンの判断は技術検証版の動作実績から推定しない。

### 第一世代からの棚卸し（Phase 0）

コードの有無ではなく、製品価値と安全契約を基準に分類する。廃止・保留はいずれも第二世代への採否であり、第一世代からの削除ではない。

| 分類 | 対象と扱い | 第一世代の参照元 |
|---|---|---|
| **継承** | Markdown原文が正本。明示保存・採用・破棄、保存衝突と未保存原稿の復旧、Non-Git Diff、ユーザーが選択した範囲でのワークスペース管理、日本語IME・Undo・文字コード・改行の契約を受け継ぐ。 | [製品概要](product-brief.md)、[信頼境界](security-boundary.md)、[文書と復旧の調査](reviews/2026-11-25-second-generation-architecture.md#a-文書-id保存復旧workspace--p0)、[ファイル](../src-tauri/src/tests/files.rs)・[文字コード](../src-tauri/src/tests/encoding.rs)のテスト |
| **継承** | L Mode・Reader・Book Scopeの製品価値、ローカル提案の明示採用、App StoreとDeveloperの信頼境界を維持する。既存テスト・不具合履歴・実機受け入れ基準は、コードではなく契約や比較の参照として使う。 | [L Mode](l-mode-plan.md)、[Book Scope](superpowers/specs/2026-07-02-v2-book-scope-design.md)、[会話とDiff](local-assist-conversational-edit-ux.md)、[配布境界](app-store-build.md)、[実機スモーク](smoke-checklist.md) |
| **再設計** | 文書ID・版・復旧キー、権限と保存、読み位置と原文アンカー、出力形式ごとの入力固定・認可・取消、推論のライフサイクル。第一世代にある具体的な境界・失敗例から検証ケースを選ぶ。 | [第一世代の調査報告](reviews/2026-11-25-second-generation-architecture.md) のA/B/D/E、[v3.2品質強化](releases/3.2.0-quality-hardening.md) |
| **廃止** | 第一世代のTauri/React/CodeMirror、npm/Cargoを第二世代のアプリ基盤にしない。Tauri IPCの窓構成やWebView/CSSに依存するUIはそのまま移植しない。 | [依存整理](dependency-autonomy-plan.md)、[編集面と配布・描画の調査](reviews/2026-11-25-second-generation-architecture.md) のF/G/H/I |
| **保留** | メモ・縦書きはPhase 3で再評価。AI runtime／モデル配布はPhase 4。OKF点検・ひな形、Import Assist、Developer専用Agent Workbenchは存在だけを理由に移植せず、必要性と境界を再評価する。 | [メモ／縦書きの設計例](post-v3.1-writing-completion-draft.md)、[MLX事前調査](mlx-m0-preflight-design.md)、[OKF契約](okf-spec-pin.md)、[Agent Workbenchの境界](agent-workbench-boundary.md) |

[作業キュー](current-work.md#active-queue)が着手可否の入口。旧調査の段階的改修提案は現行の着手指示ではない。

## Established Foundation

### Shipped (v2.4 Book depth)

1. OKF v0.2 consumer/scaffold pin; inert optional provenance families
2. Compact Book toolbar
3. B-1 chapter-level Diff (buffer vs disk, no second editor buffer)
4. Book-like starter shape and related quality carry-in

### Shipped (v2.3 quality pack + portability)

Portable Book recipe, Reader resume, bounded search, Preview image hardening,
explicit EPUB cover, recent-folder sandbox restore, Assist honesty, etc.
Closed on store + source as the `2.3.0` / `2.4.0` lineage history.

### Shipped (v2.0 Book Scope Alpha)

Explicit multi-file Book Scope, suggestions, whole-book Reader/export, Help.

### Gated / parked (resume only at the named milestone or trigger)

| Bucket | Examples | When to touch |
|--------|----------|----------------|
| anydoc | Office → Markdown import library | After written evaluation + real import demand |
| Residual Book depth | B-2 display TOC, B-3 suggestion reasons | Daily friction or dedicated Book line |
| Residual polish | Reference の行番号表示サイズ、Tab overflow, status TTL, dep cadence | Reproduced friction or cheap adjacent change |
| Distribution evidence | Full TestFlight / VoiceOver matrix | Release gate or regression |
| Core AI models | E4B v2のApple catalog + ローカル/外部ソース（C-3） | allowlist配布はsource実装済み。identity / asset pack / manifest / AOT / bake-offと同じ署名候補の受入後に公開。旧12Bの新規取得は停止。外部登録/bookmarkのsource接続は済み、実モデル受入は未完了 — `core-ai-model-source-abstraction.md` |
| 海外App Store展開 | 英語ローカライズ、製品ページ、対象地域、価格、サポート/Privacy導線 | v3.1。I-0の棚卸しと対象市場決定後 |
| MLX Advanced Backend | M-0a は System 境界のみ完了。M-0b は macOS 27+ / Apple Silicon の上級者向け custom local models | M-0a は H-1 隣接で検証済み。M-0b runtime は C-2 後、v3.x / v4 目安 |
| Published v2.9 hotfix | App Review / daily-use blocker | Only when reproduced |

### Hard rails（v3以降も維持）

- Safe Editor primary; Markdown/text source canonical per file.
- No Git / LSP / general terminal / plugins / arbitrary command execution.
- No project-wide background indexing or hidden chapter inference.
- No auto-apply / auto-save / auto multi-file rewrite.
- No second simultaneous editable buffer as the default model.
- App Store lane still excludes Agent Workbench / external CLI agents.
- Local Assist: no network inference fallback, no tool calling side effects,
  no general chat DB, no workspace-wide agent editing.
- Core AI: **allowlist catalog + ユーザー明示登録のローカル/外部ソース（C-3、オーナー決定
  2026-09-22）** — no arbitrary model URL, no automatic download, no cloud
  inference fallback disguised as “local.”
- Published tags and assets stay immutable.

## Product Boundary

These boundaries stay active across roadmap changes:

- Safe Editor remains the primary product surface.
- Markdown/text source remains canonical.
- Default Safe Editor Mode has no general terminal, arbitrary command
  execution, Git client, LSP, plugin system, project-wide indexing,
  auto-apply, or auto-commit behavior.
- Agent Workbench is a separate Developer / GitHub lane trust boundary:
  explicit, consent-gated, allowlisted providers only, selected
  workspace root only, one active session, no restore, no auto-apply.
- The standalone Review Desk screen is retired. Local Assist and other
  AI-assist paths stay explicit, Diff-reviewable, and never auto-save or
  auto-apply without user action. **v2.6 separates conversation from Diff
  review and moves apply to the Diff decision surface**, not away from explicit
  consent.
- Workspace file operations stay bounded to the selected workspace and
  must not become a full file manager.

## Closed Phase Snapshot

| Era | What it established | Status |
|-----|---------------------|--------|
| v0.18–v0.29.1 | Safe Editor, App Store lane, Local Assist foundation | Published / historical |
| v0.30–v1.0 | e-book / Spread / position bridge / EPUB / PDF → v1 message | Published |
| v1.1–v1.5 | Continuity, trust, polish | Closed / published |
| v1.6 | Import Assist Phase 1 + edohigan | Closed / published |
| v1.7 | Reference Compare | Closed / published |
| v1.8–v1.12 | Trust → clarity → structure → OKF review → scaffold | Bridge **complete** |
| v1.13–v1.14 | Refinement Keep boxes | v1.13 published; v1.14 intermediate |
| **v2.0** | Multi-file Book Scope Alpha + OKF multi-file feel | **Closed / published** |
| **v2.1–v2.2** | Bounded Reader search + quality pack | **Folded into 2.3+** |
| **v2.3** | Portable recipe + Reader resume + image/export repair | **Closed / published** |
| **v2.4** | Book depth (OKF v0.2 / chapter Diff) | **Closed / published** |
| **v2.5** | Workspace control + delivery clarity | **Released / closed** — `docs/v2.5-plan.md` |
| **v2.6** | Local Assist conversation + Diff review | **A-1–A-4 source candidate merged; physical gate pending** — `docs/v2.6-plan.md` |
| Core AI models | Allowlisted writing on-device models | **Later** (after Assist UX) |
| 縦書き | Vertical reading / export layer | 当時はAI進展後へ保留。2026-09-26に上記のv3.2後方針へ昇格 |
| v2.8 | 別窓Writing Companion | 公開報告済み（2026-09-08）。詳細な配布証跡は別 |
| **v3.0** | UI/UX刷新・読書見開き・書き出し形式ナビ・Local Assist LA-1a | **公開（2026-09-14オーナー報告。ストアページで3.0.0を確認）** |

Bridge rationale: `docs/v1.8-plus-product-review-roadmap.md`.
Historical phase prose:
`docs/archive/roadmaps/roadmap-historical-phases-through-v1.x.md`.

## v2.0–v2.4 Book Scope (closed foundation)

Goal achieved in outline: user-selected Book Scope without project analyzer
behavior. Design SoT remains
`docs/superpowers/specs/2026-07-02-v2-book-scope-design.md`.

**縦書き** は当時Local Assist後のBook柱として保留していたが、2026-09-26の
オーナー決定でv3.2後の採用方針へ移した。LLM拡張は着手の前提にしない。

Residual Book practicalization (display TOC clarity, suggestion
explainability, …) may return as a dedicated line after v2.5 workspace work,
or as single residual slices if daily friction demands it. It is not part of
the active v3 product completion queue.

## v2.5 Workspace Control and Clarity (closed)

Goal: a persistent, keyboard-operable three-pane workspace plus honest bounded
tree and completion feedback. This source line is complete at `6067fbec`; v2.5 is owner-confirmed released/closed.
The source checkpoint remains historical evidence, not a new release queue.

- Plan: `docs/v2.5-plan.md`

## v2.6 Local Assist Conversation + Diff Review

Goal: keep editing conversation and change review distinct. Conversation owns
requests and short turn state; Diff review owns the current unapplied proposal,
original-versus-proposal comparison, stale state, discard, and explicit apply.
The editor buffer stays unchanged until the Diff action is accepted.

- Design: `docs/local-assist-conversational-edit-ux.md`
- Plan: `docs/v2.6-plan.md`
- Strategy: `docs/assist-surface-strategy.md`

Not: general chat, provider marketplace, auto multi-file rewrite, or
docked IDE-like agent panel (docking is a separate future UX decision).

## Core AI — v3.0 foundation / v3.1 models

以下は第一世代のCore AI計画。C-0〜C-3およびM-0a/M-0bを第二世代の実装条件とはせず、第二世代では上記のPhase 4で再評価する。

Product intent (not an implementation green light):

- Fill capability gaps that Apple Foundation Models alone cannot cover for
  **writing-specialized** tasks.
- Users may **download / manage / use** only **allowlisted** on-device models
  (e.g. curated writing-oriented packages such as `.aimodel` or the
  platform’s equivalent packaging).
- Inference stays on-device. Download network is for catalog assets only —
  not a hidden cloud chat path.
- No arbitrary URL, no user-supplied unsigned blobs, no auto-apply.

Sequence: **C-0 → v3.0 System共通基盤 → C-1/C-2 fixture配管 → 配布前adapter・空catalog →
本番identity pin → AOT/asset pack/manifest → リリース前bake-off → v3.1本番entry公開**。
本番C-1/C-2のHOLD条件は維持。fixtureベースの配管はDeveloper/GitHubレーン限定で
先に進めてよい（2026-09-15オーナー決定）。2026-09-20に固定Qwenを使うC-2 Phase 1の
Conversation / Proposal / Diff / Apply / Undo / CancelとSystem復帰を確認済みだが、
本番選択・配布・品質採用ではない。2026-09-20には配布版へ空catalogのadapter、管理、
Rust-owned選択契約まで前倒ししたが、公開済みモデルがない間はSystem以外を選べない。基盤の前倒し範囲は
`docs/v2.9-v3-local-assist-plan.md` と `docs/core-ai-c0-design.md` に固定する。

**v3.1 追加レーン（オーナー決定 2026-09-22、app-managed 選択接続まで実装）:** Apple-hosted 以外のモデルソース
（Hazakura 管理の Custom Models ディレクトリ、ユーザーが明示登録した外部 resource folder、
`.aimodel` 単体指定）を同じ「利用可能な Core AI モデル」として扱う **C-3** を v3.1 に含める。
これは **allowlist only** の線を意図的に広げるオーナー決定で、設計とゲートは
`docs/core-ai-model-source-abstraction.md` に固定した。Rust / Swift のローカル契約に加え、
app-managed Custom Models は既存 registry / UI / helper の選択・生成経路へ接続した。外部登録、
security-scoped bookmark、実 local model の受入は未完了。
C-1 / C-2 を止めず、
`current-work.md` のキュー順で進める。任意URL取得・自動DL・モデル店は Non-Goal のまま。

MLX のユーザー向け経路は **C-0〜C-2 では Non-Goal** のままにする。
H-1 隣接の **M-0a** では、Xcode 26 で検証できる System model 再利用と
Rust-owned / fail-closed な内部 backend wire だけを先に固定してよい。
MLX package、model load、保存、選択 UI は足さない。

C-2 後の v3.x / v4 を目安に、**M-0b — MLX Advanced Backend runtime**
として再評価する。最初の検討対象は Developer / GitHub build、
macOS 27+ / Apple Silicon、上級者による明示 import。同じ Conversation / Proposal /
Diff / Apply UX を再利用し、推論は local-only、cloud fallback と remote code /
shell / Python 実行は不可とする。対応 architecture / model data、revision pin、
app-managed storage、ロード前 memory check、取得経路、App Store 可否の詳細は
M-0b の product / security / distribution review で固定する。M-0a の正本は
`docs/mlx-m0-preflight-design.md`。

## v3.1 — Core AI利用と海外App Store展開

Goal: **Core AIをダウンロードできるだけで終わらせず、既存のLocal Assistから安全に
選んで使えるようにする。同時に、海外の利用者が製品を理解し、購入し、初回利用と
サポートまで進めるApp Store経路を整える。**

両レーンは並行して進めてよい。ただし「Core AI対応」や「海外販売対応」を公開上の
完了とするのは、同じv3.1提出候補とApp Store Connect設定を通した後に限る。
v3.0.xの公開状態、タグ、既存アセットは変更しない。

| レーン | v3.1で行うこと | 完了の目安 |
|---|---|---|
| **C-1 — 資産ライフサイクル** | allowlist catalogからの明示DL、サイズ/進捗/取消、digest/signature検証、準備、復旧、削除 | 未検証資産をreadyにせず、壊れた/不足した資産から安全に復旧できる |
| **C-2 — Core AI利用** | Rust-owned `selectedId`、backend別availability、Systemとの切り替え、同じConversation / Proposal / Diff / Applyからの生成 | 選択した検証済みモデルで実際に生成でき、失敗時も本文を変えずSystemと混同しない |
| **C-3 — ローカル / 外部モデルソース** | Apple-hosted 以外のモデル（Custom Models ディレクトリ、ユーザーが明示登録した外部 resource folder / `.aimodel`）を同じモデル管理・選択・生成経路で扱う。オーナー決定 2026-09-22 | 検証を通ったローカルモデルを登録・選択・生成・登録解除でき、公式モデル経路と System 既定を壊さない |
| **I-0 — 海外展開の棚卸し** | 現在のUI/Help/a11y文言、App Store情報、WebのPrivacy/Support、対象地域、価格、モデルの権利/地域制限を棚卸し | 最初の対象言語・地域・価格方針と、翻訳/法務/サポートの責任範囲が明記される |
| **I-1 — 製品ローカライズ** | 英語を第一候補に、主要UI、Help、エラー、Local Assist/Core AIの状態・容量・通信説明、VoiceOver labelを整える | 英語環境で主要導線が日本語へ不意に戻らず、日本語環境とsource正本/保存挙動が同じ |
| **I-2 — App Store製品ページ** | localized name/subtitle/description/keywords/What's New、英語スクリーンショット、Privacy/Support URL、review notesを用意 | 実装・対応OS・モデルavailabilityを越える主張がなく、英語で購入前後の期待がつながる |
| **I-3 — 販売設定** | 対象storefront、base country/region、価格、Paid Apps Agreement・税務/銀行、age rating・content rights・export complianceを確認 | 選んだ地域で販売可能な状態をApp Store Connect上で確認し、アカウント固有情報はtracked docsへ残さない |
| **I-4 — 統合受け入れ** | 同一候補で日本語/英語、clean install、Local AssistのSystem/Core AI、DL取消/再開/削除、Diff/Apply/Undo、offline/未選択/非対応状態を確認 | 署名候補、TestFlight、製品ページ、価格/地域、App Reviewの証跡を分離して記録し、未確認を合格扱いしない |

### 進める順序

1. C-1の本番identity gateを待つ間にI-0を閉じ、I-1の不足をテスト可能な単位へ分ける。
2. C-1/C-2は既存HOLD条件を満たしてから進める。fixture配管を本番利用やApp Store対応と呼ばない。
3. モデルidentity、容量、権利、対応OS、品質比較が固まってからI-2のCore AI文言と画像を確定する。
4. I-3はオーナーがApp Store Connectで確認する。対象地域を理由なく一括有効化せず、価格とサポート可能性を明示判断する。
5. code freeze後に同じv3.1候補でI-4を行う。修正が入った場合は候補を再作成し、古い受け入れ結果を流用しない。

### v3.1のNon-Goals

- 任意URL/import・モデル店・MLX同時導入。ユーザーが明示登録するローカル/外部 resource folder は
  C-3 として v3.1 に含める（オーナー決定 2026-09-22）が、未検証の自動取り込みや署名なし配布物の
  自動取得は含めない。
- cloud inference、network fallback、tool calling、background indexing、auto-apply / auto-save。
- Agent Workbench / external CLI agentをApp Store laneへ入れること。
- 機械翻訳だけで公開文言を確定すること、または未確認の全地域販売・法令対応を主張すること。
- App Store Connectの連絡先、契約、証明書、価格メモなどのaccount固有情報をtracked docsへ書くこと。

App Store Connectの具体操作は実行時点のApple公式資料を正本として再確認する:
[metadata localization](https://developer.apple.com/help/app-store-connect/manage-app-information/localize-app-information)、
[availability](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/manage-availability-for-your-app-on-the-app-store)、
[pricing](https://developer.apple.com/help/app-store-connect/manage-app-pricing/set-a-price)。

## anydoc (evaluation only)

[firecrawl/anydoc](https://github.com/firecrawl/anydoc) (Office/PDF → Markdown)
may later extend **Import** (draft-until-save), not Open-as-source. PDF stays
with existing Import Assist first. **No v2.6 product adoption** without a
written evaluation and scope pin (prefer docx-only spike if ever promoted).

## Distribution Lanes

第二世代のHazakura Editor 5はGitHub Releasesを主な配布先とする。初回は署名・公証済みDMGと手動更新を採用する。既存のApp Store／TestFlightレーンは維持する。初回のGitHub版に含める機能、署名構成、公開前の判定は[直接配布ガイド](next-native-direct-release.md)を参照。

- **App Store:** Safe Editor + L Mode + Diff / explicit review + on-device
  Local Assist (+ future allowlisted on-device models if accepted by review).
  No External Agent Workbench, CLI launch, arbitrary command execution,
  external AI/API inference, or network fallback for generation.
- **Developer / GitHub:** same base + optional Agent Workbench for
  allowlisted local CLI providers.

Operational checklists:

- `docs/source-release-checklist.md`
- `docs/dmg-preview-checklist.md`
- `docs/release-pre-check.md`
- `docs/releases/`

## Related Docs

| Need | Path |
|------|------|
| Next slice | `docs/current-work.md` |
| Implementation truth | `docs/current-status.md` |
| Dependency autonomy / v3.3 plan | `docs/dependency-autonomy-plan.md` |
| v2.9–v3.1 plan | `docs/v2.9-v3-local-assist-plan.md` |
| v2.6 plan | `docs/v2.6-plan.md` |
| v2.5 plan | `docs/v2.5-plan.md` |
| Conversational Assist UX | `docs/local-assist-conversational-edit-ux.md` |
| Assist strategy | `docs/assist-surface-strategy.md` |
| Closed v2.4 plan | `docs/v2.4-plan.md` |
| v2 Book design | `docs/superpowers/specs/2026-07-02-v2-book-scope-design.md` |
| OKF pin | `docs/okf-spec-pin.md` |
| Product non-goals | `docs/product-brief.md` |
| Security | `docs/security-boundary.md` |

## Future Product Direction (durable)

Keep future work source-preserving and narrow:

- L Mode: `docs/l-mode-plan.md`
- e-book / EPUB: `docs/ebook-mode-epub-export-plan.md`
- Local Assist: `docs/assist-surface-strategy.md` + conversational UX SoT
- Agent Workbench: `docs/agent-workbench-boundary.md` (Developer lane only)
- Book Scope: foundation **shipped**; residual only by promotion
- Native macOS appearance / post-v0.25 refinement memos: historical under
  `docs/archive/planning/`

Any broader WYSIWYG model, database-like workspace, collaboration feature,
plugin system, **arbitrary** model runtime, local image-generation platform, or
automated agent-apply flow needs a fresh product-boundary decision first.
Allowlisted writing models under Core AI are the narrow exception path above,
not a general model marketplace. 2026-09-22 のオーナー決定で、この例外に
**ユーザーが明示登録したローカル/外部 resource folder（C-3）** が加わった
（`docs/core-ai-model-source-abstraction.md`）。任意URL取得・自動DL・市場機能は
引き続きこの rail の外にある。第一世代のM-0aはこの境界を広げない。第一世代でMLX runtimeを着手できるのはM-0bの別レビュー後であり、第二世代の推論基盤の採用判断とは分ける。
