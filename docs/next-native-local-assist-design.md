# 第二世代 Local Assist：推論と編集の境界

Status: 設計・検証計画。製品実装、実機受け入れ、配布承認ではない。

Scope: `next/` の推論、モデル管理、提案の受け渡し。第二世代の着手順は[作業キュー](<current-work.md#active-queue>)、完了条件は[製品候補の計画](<next-native-candidate-plan.md>)を正本とする。

## 結論

**System／Foundation Models と Core AI の両方を継承する。共通化するのはジョブと提案の受け渡しで、モデル固有の実行・管理は分ける。** System は公開 API を直接呼ぶ薄い Swift アダプターを第一候補とし、まずアプリから使える最小構成を検証する。Core AI は、現行のモデル資産と挙動を維持できる固定ランタイムを比較基準とし、メモリや障害を編集面から分けるため、署名済みの専用 XPC を優先して評価する。公開 API で置き換えられる部分は実測後に置き換える。初手で OS 要件の引上げ、モデル形式の変更、CoreAIKit の撤廃はしない。通常版の推論接続は未実装で、以下は設計判断と検証の順序である。

## 比較した実装と証拠

調査時点の Hazakura は `206ad6378447f3c9c9229fd44413c65c4beba715`。チカちゃん翻訳は [`v0-8-local-ipc` の `528dff21`](<https://github.com/lero003/chika-translate/tree/528dff21d8275e396c5641954450d187761c2949>) に固定して参照した。外部のコードと公開資料は静的に確認した。署名済み成果物・非公開ログ・モデル資産は取得・実行していない。

| 参照 | 確認したこと | Hazakura での扱い |
|---|---|---|
| チカちゃん翻訳の [IPC 設計](<https://github.com/lero003/chika-translate/blob/528dff21d8275e396c5641954450d187761c2949/docs/local_ipc.md>) と [実装・測定の記録](<https://github.com/lero003/chika-translate/blob/528dff21d8275e396c5641954450d187761c2949/docs/current_status.md>) | Mac はアプリ内 broker を直接呼ぶ。別の AF_UNIX と署名による相互認証は Safari 連携用。推論は独立した App Sandbox XPC。 | Mac 内の直接呼出しと推論 XPC を独立に判断する。Safari、共有ソケット、短いパスや URL scheme は移植しない。 |
| [ジョブ broker](<https://github.com/lero003/chika-translate/blob/528dff21d8275e396c5641954450d187761c2949/Sources/ChikaBridge/TranslationJobBroker.swift>)／[回帰試験](<https://github.com/lero003/chika-translate/blob/528dff21d8275e396c5641954450d187761c2949/tests/ChikaCoreTests/TranslationJobBrokerTests.swift>) | actor が実行枠、上限、取消、期限、停止と遅延応答を所有する。試験は失効後の応答、上限、不正応答、起動失敗を固定する。 | 状態の所有者と試験の考え方を採用。Safari/Mac の優先度、ポーリング、翻訳分割、結果キャッシュ・履歴は不要。 |
| [実行の所有者](<https://github.com/lero003/chika-translate/blob/528dff21d8275e396c5641954450d187761c2949/Sources/ChikaBridge/NativeEngineRun.swift>)／[Unix IPC](<https://github.com/lero003/chika-translate/blob/528dff21d8275e396c5641954450d187761c2949/Sources/ChikaBridge/UnixIPC.swift>)／[推論 XPC](<https://github.com/lero003/chika-translate/blob/528dff21d8275e396c5641954450d187761c2949/apps/inference/Sources/InferenceService.swift>) | 起動から終了までの単位に権限を閉じる。単一の外部 GGUF は読取専用 fd を渡して検証した同じ開いたファイルを使う。XPC 側でも相手・入力・権限を検査する。 | 署名照合・権限の最小化と資産の再検証を採用。Core AI は tokenizer や補助テーブルも含む複数ファイルなので、単一 fd を真似るだけでは不十分。読取専用 fd でも外部からの同一実体の変更を凍結できない。検証済みの版と実際に読み込む版を一致させられる方式を別に検証する。 |
| [モデル固有の実装](<https://github.com/lero003/chika-translate/tree/528dff21d8275e396c5641954450d187761c2949/engines/llama/Sources/ChikaLlamaEngine>)／[配布検査](<https://github.com/lero003/chika-translate/blob/528dff21d8275e396c5641954450d187761c2949/tools/native_distribution.py>) | PFML3 のテンプレート、token、停止条件、入力・出力制約は推論周辺とは別に固定。署名後の部品とリンク・権限を検査する。 | トークン比較と成果物検査の方法を採る。llama.cpp／GGUF／翻訳のプロンプト・語彙・言語方向、旧 Python/HTTP 互換経路は移植しない。 |

チカちゃん翻訳の記録では、Sandbox 60→63 で app 容量 634.34→592.30 MB、エンジン停止時のアイドル RSS 中央値 112.30→107.13 MiB（交互に各3起動）。一方、既存ログのエンジン ready 中央値は 1.49→2.11 秒。llama.cpp の版と負荷が同じではなく、IPC だけの効果とは言えない。別の tokenizer 比較の 566→270 ms は CLI 起動・語彙読込込みで、アプリの起動や生成の速度ではない。文書には署名済み Sandbox 67 での Mac UI・内部 Native の26方向ずつの実行と Store 68 のアップロード受付があるが、参照コミットからの再ビルド結果ではなく、実 Safari・TestFlight インストール後の全受入とも別。PFML3 の78件のトークン一致も当該翻訳モデルの証拠に限る。いずれの数値も Hazakura の予測値や合格基準に使わない。

### Hazakura の現状

- **第一世代 System**： [SystemAssistRuntime](<../src-helpers/apple-assist/Sources/HazakuraAppleAssist/SystemAssistRuntime.swift>) と [Assist 方針](<assist-surface-strategy.md>) が参照元。macOS 26 以降で Apple Intelligence の対応機種・設定・モデル準備・言語の可用性を確認する。OS のモデルを明示利用するので、追加モデル資産を配布する経路とは別。
- **第一世代 Core AI**：macOS 27 以降・Apple Silicon の別経路。選択した資産の実ロードに成功すれば [Apple Intelligence がオフでも利用できる設計](<current-status.md#L220-L226>)で、署名済み TestFlight での確認は別。[helper のパッケージ定義](<../src-helpers/apple-assist/Package.swift#L25-L65>)では Apple の `coreai-models`／`CoreAILM` は検証用、配布用は固定版 `CoreAIKit`。 [実行アダプター](<../src-helpers/apple-assist/Sources/HazakuraAppleAssist/CoreAITestRuntime.swift>) と [生成条件](<../src-helpers/apple-assist/Sources/HazakuraAppleAssist/GenerateCandidate.swift>) はモデルごとのローダー・テンプレート・状態・生成条件を持つ。 [配布モデルの現行方針](<core-ai-production-models.md>)に従い、E4B v2 と 12B の役割を区別する。16 GB 機のタイムアウトで 12B の新規取得・選択を停止した決定は戻さない。
- **モデル管理**： [Apple-hosted 配布](<app-store-build.md#core-ai-apple-hosted-asset-activation>)は固定カタログ ID、明示取得・取消、manifest と全ファイル照合、選択・削除を含む。Developer の本番取得カタログは空で、検証用 Qwen は配布候補ではない。 [Custom Models／外部登録](<core-ai-model-source-abstraction.md>) は別の契約。外部フォルダは利用者が選び、読取専用 security-scoped bookmark で再検証し、登録解除で元のモデルを消さない。[第一世代の隔離アドホック試験](<current-status.md#L239-L261>)では外部 E4B v2 の登録・再起動復元・生成・失効を確認したが、同一署名の TestFlight 等は未受入。第二世代でも機能と失敗時の状態表示を維持し、第一世代のデータ領域・権限・選択設定を無断共有しない。
- **第二世代**： [推論 CLI](<../next/Sources/HazakuraNextModelProbe/AssistFoundationModelProbe.swift>) は固定の合成日本語だけを System で処理し、[既存の測定](<current-status.md#第二世代--macosネイティブ再構築>)は新規セッション2回で 1,317／742 ms（キャッシュ未制御）。製品の品質や SDK 停止を示さない。[AssistProposalFlow](<../next/Sources/HazakuraNextCore/AssistProposalFlow.swift>) と [AssistProposalTarget](<../next/Sources/HazakuraNextCore/AssistProposalTarget.swift>) は対象固定・候補検証と Diff を所有し、[ネイティブ採用](<../next/Sources/HazakuraNext/AssistNativeReview.swift>)は合成候補のデモで使う。通常版のファイルを推論へ送る経路はない。

## 採用する構成と保留する置換

1. **編集面**（MainActor）：既存の `AssistProposalFlow.begin` で確定済みの選択範囲を固定。文書 ID、版、選択、原文比較の材料は編集面に留める。候補は `prepareReview` → `present` → Diff → 明示の `approve` → TextKit 2 の既存の同期編集処理だけを通る。固定後のカーソル移動で対象をずらさない。明示の対象変更・タブ切替（元へ戻った場合も含む）・版変更・ウィンドウ終了で、ウィンドウ側の調停役がその要求とレビューを失効させる。`Target.matches` の最終照合だけに委ねない。合成デモの `AssistNativeReview` は復旧なしに限定されるため、デモの手動同期を製品へ移植しない。明示採用後のレビュー閉鎖と編集フォーカス復帰を設計し、固定対象・TextKit 2 バッファ・IME を再照合して1回だけ同期編集する。通常の確定通知から退避し、同じ編集面の1回の Undo で戻す。照合やネイティブ編集が拒否された場合は適用しない。範囲外・未確認入力・変更なし・全体を提示できない Diff は反映しない。採用経路を増やさない。
2. **ジョブ所有者**（Swift の型付き境界）：`requestID`、固定の backend/model ID、許可された操作、確定選択の本文、利用者が明示した有界な指示を渡す。追加指示では検証済みの現案も有界な値として渡し、原文・現案・指示を別の項目に保つ。返すのは対応 ID の候補または有限なエラー。本文、候補、推論診断は永続ログ・キャッシュへ書かない。有効な実行は最初は全アプリで1件、待ち行列なし。開始・取消・期限・終了を一か所で所有し、取消／期限超過では最初に要求を失効させ、いかなる遅延応答も表示しない。**待機打切りとバックエンド停止は別**。旧実行が残る間は重ねて実行せず、終了／切断の確認後に新しい要求を許可する。応答や候補そのものは採用の許可ではない。
   **実装済みの範囲：** 合成の表示サンプルと採用デモの差分準備には型付きの要求・応答を使う。要求はID、固定の合成経路と書き直し操作、確定選択、指示（UTF-8で2 KiBまで、TAB・CR・LFを除くASCII制御文字は拒否）だけを含む。応答IDが異なる場合と型付き失敗時には候補を差分にしない。編集面での公開・明示採用は別。`AssistGenerationSlot` の合成試験では、同じ枠での二重開始を拒否し、取消・期限超過の通知を一度だけ返し、実行の終了通知を受けるまでは枠を解放しない。終了時にも単調時計の期限を照合し、古い実行チケットによる通知を無視する。これは状態遷移だけの検証で、アプリ全体での枠の共有・タイマー・モデル接続や実際の停止は未実装。

   初回は1依頼・1候補に絞る。第一世代の[追加指示・取消時に前案を残す契約](<local-assist-conversational-edit-ux.md#ux-contract>)は、同じ固定対象の原文と未反映の現案を材料にした有界な次の依頼として扱う。取り込むのは完了・検証済みの候補だけ。ストリーミングの有無は応答性の比較項目とし、途中出力を採用可能な案にはしない。第一世代のその他の対象指定や会話 UI の採否は候補計画の選択範囲とは分けて記録する。
3. **System アダプター**： `SystemLanguageModel`／`LanguageModelSession` を Swift から直接呼ぶ案を検証する。初回は現行 System のプロンプトと生成プロファイルを基準にする（合成 CLI の128トークンを製品仕様にしない）。モデル準備と生成は入力・描画を妨げないことを測り、ツールは渡さない。OS の終了・取消の実態を記録し、直接呼出しで編集応答や障害分離の条件を満たせなければ System も XPC を比較する。OS が用意する実行環境の停止や資源解放をアプリが制御できるとは仮定しない。
4. **Core AI アダプターとモデル管理**：モデル ID・資産の版・出所・可用性の管理とモデル実行を分ける。推論に原稿 URL、編集権限、ワークスペース、復旧領域、原稿の bookmark を渡さない。Apple-hosted の受信・検証・配置と、外部登録の読取範囲を分ける。既存と同様に利用者の操作だけで取得・登録・選択し、失効や破損は利用不可として表示し、無断ダウンロードや隠れた System への生成切替をしない。XPC はホストに同梱の専用サービスに限定し、署名 ID と権限を最小化する。推論サービスにネットワーク、任意 CLI、編集、モデル元ファイルの書込み権限を持たせない方向で、保管先の読取権限を別途検証する。障害／メモリ不足は要求を失敗させ、編集中のバッファと退避を保つ。次の明示操作による再起動まで再実行しない。XPC によってシステム全体のメモリ圧迫まで防げるわけではない。

| 依存・経路 | 削減の候補と効果 | 採否・リスク |
|---|---|---|
| 第一世代のフロントエンド→Tauri/Rust→Swift helper | 第二世代 UI から型付き Swift 呼出しに統合。公開 IPC の面、JSONL の監督、補助プロセスの起動・転送を減らせる。 | **採用方針。** 既存の上限・切断・一回限りの終端・取消契約は試験で移す。Core AI で XPC を用いる場合、プロセス境界自体は残す。第一世代からは削除しない。 |
| Apple 公開の Foundation Models・Core AI・Background Assets | System は SDK のみ。Core AI の `AIModel`、`AIModelCache` などは資産の特殊化・実行・キャッシュ、Background Assets は管理配信の候補。macOS 27.2 SDK で `SystemLanguageModel` と、macOS 27 の可用性ガード付き `AIModel`／`AIModelCache`／`AssetPackManager` を型検査した。 | **部分置換を比較。** Background Assets の直接呼出しで橋渡しのコードは減らせても、pack の版・内容検証と選択状態・配布用拡張は残る。SDK の型検査はモデル読込・起動・品質の証明ではない。モデルの tokenizer、テンプレート、停止・生成、状態、E4B の per-token PLE まで SDK 直呼びで同一になるとは仮定しない。 |
| Apple 公式 `CoreAILM` と固定版 CoreAIKit | [Apple の公開例](<https://developer.apple.com/documentation/foundationmodels/running-a-core-ai-model-in-a-foundation-models-session>)は macOS 27／Xcode 27 以降で `CoreAILM` を別パッケージとして使い、セッション API を揃える。[公式 Gemma 4 のモデルカード](<https://github.com/apple/coreai-models/blob/52c84ba874b2c57adcede08a671ce96ed1b3f433/models/gemma4/README.md>)の E2B/E4B は iOS 27.2+ 向けで、固定版の macOS E4B v2 をそのまま実行できる証拠ではない。 | **撤廃は保留。** 同じモデル資産・generation profile・署名レーンで置換対象ごとに比較し、退行がなければ狭い範囲から不要な依存を落とす。保守だけが増える自前 tokenizer／生成器は採らない。MLX Swift は明確な比較仮説があれば別実験。新規 GGUF／llama.cpp・汎用モデル実行環境は今回の対象外。 |
| HTTP／TCP／Safari 用 Unix socket／汎用ランタイム | 不要な入口と依存を追加しなければ、停止と配布の条件が少なくなる。 | **導入しない。** Apple-hosted のモデル取得は明示操作に限る別経路で、ネットワーク推論や fallback と混同しない。 |

## 検証計画と採否条件

1. **契約を先に検証**：既存の選択／版／IME／Diff／採用・Undo の試験は維持。合成出力の偽バックエンドで、二重開始、取消後に同じ ID の結果が戻る、別 ID、タブ往復・版・明示の対象変更と単なるカーソル移動の違い、ウィンドウ破棄、タイムアウト直前直後、OOM 相当の切断、復旧待ち、再試行を検証する。採用前の失敗時に本文と復旧記録が保たれ、古い候補が表示・再採用されないこと。復旧付きセッションで閉じたレビューから採用する場合は、編集と版の更新が各1回、退避が通常の確定通知経由、拒否時に本文不変であることを検証する。採用後に確定通知が確認できなければ再適用せず、編集面に残った本文を保護し、不整合を成功表示しない。入出力の文字・バイト・token 上限は境界で検査し、切断・途中出力・打切りと判定できる結果は候補として出さない。バックエンドが停止理由を返さない場合の判定限界は品質試験で記録する。
2. **品質の比較**： [既存の評価ハーネス](<../scripts/evaluate-local-assist.mjs>) と [採点・既知の退行例](<core-ai-harness-quality.md>)を再利用し、合成原稿の推敲・要約・校正・文体維持・Markdown 構造保持を同じ課題で評価する。固有名詞・数値・URL・コード・引用・表・改行・末尾の欠落、指示漏れや繰返しを機械判定し、自然さ・意味維持・文体をモデル名を伏せて人が採点する。校正のみでは [既存の数値保護](<../src-helpers/apple-assist/Sources/HazakuraAppleAssist/ProofreadCandidateProtection.swift#L8-L24>)を候補化前の回帰条件にも残し、数値列が変わる出力は採用できる候補にしない。モデル重み・資産ハッシュ・テンプレート・プロンプト・token 上限・停止条件・サンプリング・OS を固定し、周辺変更とモデル変更を分ける。トークン ID を取得できる経路は、特殊 token と境界を含む同じ入力の ID 列を比較し、取得できない System は同じ OS/モデル版の挙動と課題の合否を比較する。重大な意味や原稿構造の退行は許容しない。単一サンプルや秒数の改善で置換しない。
3. **性能と保守の比較**：同じ Mac・メモリ・電源／温度条件・同じモデル版で新旧を交互に実行し、初回とウォームを分ける。アプリ起動（Assist 未使用）、利用可否、モデル ready、最初の出力、完了時間、tokens/s（計測できる場合のみ）、待機／ピークのメモリと終了後の解放、長文の入力・IME・スクロール遅延、取消応答と実際の停止、異常終了後の再試行を記録する。プロセス別の RSS と計測可能な物理フットプリントを区別し、合計 RSS の共有ページ重複を明記する。繰返しの中央値・p95・失敗数・端末条件を残し、代表的な低メモリ構成（Core AI の16 GB機を含む）でも確認する。依存の数だけでなく、最終バンドル容量、署名対象、維持するモデル固有コードと OS 互換の負担も比較する。
4. **モデル管理・配布の比較**：macOS 26+ の System と macOS 27+／Apple Silicon の Core AI を分ける。Apple Intelligence がオフなら System は利用不可、Core AI は実ロードできれば利用可能であることを確認する。モデル未準備・外部登録失効・破損・配布資産更新・取得取消・生成中の削除を検証する。Core AI コンポーネントを含む配布構成でも、macOS 26 や対象に含める場合の Intel でエディタの起動・編集を壊さず、非対応の推論だけを無効にできることを確認する。Developer と App Store／TestFlight の権限を分け、署名後の実バイナリ・リンク・権限・App Group・配布資産とライセンス／notice を検査する。System のみなら推論用の外部依存を要求しない。XPC を選んだ場合は許可／拒否する相手、ネットワークと原稿権限の不在、異常終了からの再試行を実際の署名候補で確認する。TestFlight 再署名後にインストールしたホストと XPC の間でも、許可する相手が接続できることを確認し、失敗を理由に照合条件を緩和しない。アドホック構成は自動検証用で、Apple-hosted の取得、配布署名、TestFlight 実行は代替しない。

実装順は **既存の編集契約を使う合成ジョブ → System アダプターと評価 → 現行 Core AI 契約を持つ独立アダプター／モデル管理 → 公開 API の部分置換比較**。Core AI 同梱後も macOS 26 のエディタと対応機での System を維持する設計とし、非対応の推論機能だけを明示的に利用不可とする。両レーンの品質・権限・失敗時保全の証拠を揃えてから候補に含め、正式な実機・署名・配布・世代交代の判断はオーナーに残す。
