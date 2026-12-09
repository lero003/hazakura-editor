# Security Boundary

Status: Canonical
Scope: Safety constraints for implementation
Authority: High
Last reviewed: 2026-09-23 (Core AI managed pack update boundary)

## 第二世代のGitHub直接配布

直接配布アプリは独立したBundle IDとSandboxコンテナを使う。既存版の設定・履歴・復旧は読み込まない。署名時に許す権限はSandbox、ユーザー選択ファイルの読み書き、アプリスコープのブックマーク、利用者が明示操作で起動するGitHub Releases更新確認用の送信通信（`com.apple.security.network.client`）の4つ。GitHub版では推敲とHTTPS画像の取得を無効化し、起動時の自動通信・テレメトリは行わない。更新確認は明示操作時のみ一時セッションで `api.github.com` の公開メタデータを照会し、検証済み公式Releases URLだけをブラウザへ渡す。

配布版はDeveloper ID署名、Team、Hardened Runtime、タイムスタンプ、許可権限を実物から照合し、アプリとDMGの公証・Gatekeeper・最終バイトの検査を行う。[候補の受け入れ](next-native-direct-release.md) · [非公開報告窓口](../SECURITY.md)

## 第二世代の原稿画像と自動バックアップ

画像の自動表示は選択したワークスペース内を対象とする。ワークスペース外のローカル画像と、対応する開発・Store構成のHTTPS参照は個別の設定で許可する。ローカル画像は個別選択でも表示できる。HTTPSは画像URLへの読取りに限定し、Cookie・保存済み認証情報・リダイレクトを利用しない。画像の配信元にはリクエスト先のURLと接続元の情報が伝わる。画像バイト数と展開寸法を制限し、HTML・PDF・EPUBには復号済みの図をPNGとして格納する。画像に必要な送信権限はエディタ本体の権限で、推敲用のモデルやワーカーの権限はそれぞれの定義に従う。

右ペインでは、Markdown内のHTMLとHTML原稿をネットワーク無効のHTMLパーサーで読み、本文用の要素・属性だけを再構成する。画像参照は別に取り出し、既存の画像アクセス判定を通したものだけを画像データとして渡す。ローカルSVGは有界な通常ファイルから静的な図形・属性を検査し、画像要素で表示する。WebKitは一時データストアを使用し、原稿のJavaScript、外部リソース、フォーム送信とページ移動を無効にする。

自動バックアップは利用者が有効にした場合に、原本に結び付いた編集中の本文を端末内の専用履歴に記録する。明示的な保存版履歴とは別に世代管理する。復元は差分確認と確定を経て編集バッファに反映する。フルパスのコピーは表示用の操作で、ファイルへの保存権限は付与しない。

## Core Rule

`hazakura-note` は、選択されたテキストファイルを読む・書く・比べるためのアプリです。

プロジェクトを実行するためのアプリではありません。

この境界は、既定の Safe Editor Mode に適用する。
Optional Agent Workbench Mode はこの境界を置き換えない。allowlistされたlocal TUI agent CLIだけを起動する別 trust boundary として [Agent Workbench Boundary](agent-workbench-boundary.md) を満たす必要がある。

## Forbidden Product Behaviors

Safe Editor Mode のアプリ本体に以下の機能を入れない。

- 任意コマンド実行
- ターミナル
- ビルド実行
- パッケージマネージャ実行
- LSP起動
- デバッガ起動
- Git操作
- 拡張機能実行
- 起動時のワークスペース自動解析
- ユーザー操作なしの外部通信

## File Access

- ユーザーが選択したファイルまたはフォルダだけを扱う
- 第二世代の「別名で保存」は、明示選択した未使用名へ公開し、保存結果と現在のタブの関連付けを照合してから、そのタブの保存先だけを切り替える。原本や既存ファイルは置き換えない。初回保存と別名保存は、開いているタブの保存先と一致するパスには新規公開しない。外部移動などでそのパスにファイルがなくても同じ。「コピーを保存」は保存先の関連付けを変えない。
- 左ペインで編集用として読み取れた原稿は、原本保存先との照合ができない場合も観測した本文を基準として編集・復旧できる。未照合のURL・権限を使って保存しない。原本を開き直して権限を結び直す場合は、明示選択と、親の実体・正確な名前・ファイルの実体／版・原バイト・文字コードの照合が必要で、自動保存や基準版の更新は行わない。それまでは明示選択した未使用宛先への保存だけを許し、既存ファイルを上書きしない。
- 復元したタブは別の復旧IDを持つ。初回保存前の退避が件数・容量上限に達した場合に限り、未編集の復元原稿では復元元のID・版・UTF-8全バイトを現在の復旧ストアで再照合し、保護されている同じ本文を明示選択した未使用名へ保存できる。復元元の記録は変更も削除もしない。編集後の版や照合できない記録で退避の要件を省かない。
- 置換前の保存競合から「原本の版を比較…」を選ぶと、保持中の権限で同じ名前・ファイル実体（保存基準に親の観測情報があれば同じ親も）を照合して読み直し、読み取り専用の比較に使う。未取得と判明した場合は選択パネルを開かず、Finderで取得してから明示的に確認し直すよう案内する。それ以外の照合・読込みの失敗では従来どおり明示選択に戻り、選択なしで別実体は読み込まない。比較で本文・権限・保存基準・復旧は変更しない。
- 置換前の保存競合から「最新版を別タブで編集」を選んだ場合も、同じ照合で読み直す。原本は書き換えない。旧タブは本文と復旧を維持した保存先のない下書きになり、新しいタブだけが確認した版を基準に原本保存できる。置換後未確認にはこの経路を使わない。
- 第二世代で編集用の原本を選び直したとき、既存タブへ戻るのはパスの文字列・ファイル実体・文字コードを照合できた場合だけ。既存の編集面・復旧・保存基準は変更しない。権限も通常は変更しないが、最初のOSアクセスが置換前に拒否された原稿は、明示ピッカーで同じパス・親・実体・版・全原バイト・文字コードを再確認した場合だけ選択権限を更新できる。再選択で自動保存せず、競合や置換後未確認を解除しない。同じ実体のバイトが変わっていた場合に限り、選択時に読んだ版をメモリに一時保持し、明示操作でのみ比較に使う。追加読込みやディスク書込みは行わない。同じ場所で照合できた別実体は新たな編集用タブにせず、比較を案内する。中央の編集面へのドロップも明示したローカルの1ファイルに限り、満杯時の既存タブへの復帰でも同じ照合を使う。親フォルダの権限追加や本文へのパス挿入はしない。
- ホームディレクトリ全体を勝手に走査しない
- `.env` などのテキストファイルは開けてもよいが、特別扱いして外部送信しない
- バイナリ判定されたファイルは編集対象にしない
- 第二世代の「画像を開く…」は、単一選択パネルで明示したローカル画像だけを既存の検証付き読取りで扱う。静止PNG/JPEGのみ、入力4 MiB・各辺4,096 px・総1,200万画素まで。選択権限は読み取りの処理内だけで借り、表示はファイル名と長辺1,600 px以下のメモリ上の画像に限る。取消やウィンドウ交代後の応答からは表示を出さない。タブも増やさない。本文中の画像描画、リモート取得、画像と原稿の書込みは対象外。
- 第二世代の「画像参照を挿入…」は、編集用タブに関連付いた `.md`／`.markdown` と同じ親パスの画像だけを当該パネルで選んで扱う。パスを正規化して範囲を広げず、画像を検証してからファイル名だけの相対参照を作る。タブ・版・本文の全バイト・ネイティブ選択・保存先の関連付けを再照合し、一致する確定本文へ1回のUndoで戻せる編集として反映する。画像の複製・権限保持・画像や原稿の自動保存は行わない。後で画像を移動・置換しても参照先を保証しない。
- 右プレビューは、編集用Markdownの独立した画像段落にある相対ファイル名だけを候補にする。候補を抽出しても読み込まない。別途明示選択された画像が同じ親と名前に一致し、原稿・版・表示ペイン・保存先が同じときだけ有界な読取り・表示を行う。例外として、同じ表示ペインと挿入直後の確定版で「確認済みの画像を表示」を選ぶと、挿入時に明示選択・検証した同一名のラスターを選んだ箇所にだけ使う。追加読取りや自動表示はせず、次の版・ペインや保存先の変更で再利用できなくなる。本文からファイルURLは組み立てず、画像のアクセス権を処理後に保持しない。表示はメモリ上の1枚だけで、原稿切替・版変更・ペインの閉鎖や比較への切替で破棄する。このペインから明示的に開いた単一原稿Readerでは、スクロール・ページ／見開きで、ペイン・版・選択箇所が一致する間だけ同じメモリ上の画像を参照する。組版に保持するのは行の位置と寸法で、ラスターや権限ではない。表示時に引継ぎを再照合し、失効したら代替テキストに戻る。Readerは画像のパスや権限を受け取らず、再読取りしない。Book、Readerの直接起動、リモート取得の境界は変えない。右プレビューで「図版を含めてHTMLを書き出す…」を別に選んだ場合だけ、同じ図版のラスターを新規PNGに変換し、自己完結HTMLに埋め込む。保存前に版・箇所・ペイン・図版の同一性を再照合する。原稿由来の画像URLを使わず、埋込みだけを許可する固定CSPとMIMEを使う。図版付きPDFも別の明示操作からのみ使う。非永続のWebKitに生成済みのPNGだけを渡し、URL・公開設定・JavaScript権限は追加しない。図版の読込みとページ内の位置を計測し、既存上限と失効の検査を通った完成物だけを新しい宛先へ書き出す。単一原稿の図版付きEPUBでは、同じ明示操作から選んだ1枚だけを固定内部名のPNGで格納する。章XHTMLとOPFの指定は生成側で固定し、元のパスや画像URLは渡さない。表紙、通常の書き出し、BookのEPUBとは別の経路とし、16 MiB上限と原本非上書きを維持する。
- 複数の名前を持つ原本も、通常の保存でタブ・保存先・編集中の版を照合する。選んだ名前だけを新規の単一リンクのファイルと交換する。ほかの名前の本文は以前の版を保つ。
- 保存版履歴の保管基盤は、クラッシュ復旧と異なる第二世代専用のアプリ領域を使う。v5候補と別IDのDevice QAは、各レーンの検証済みサンドボックスホーム内の専用領域だけを使い、第一世代や通常開発版の履歴を読み込まない。配布版の署名・権限の検査は緩めない。履歴には原稿の本文と記録時刻、照合用の指紋だけを保存し、原本のパスや権限を持たせない。指紋は選択済み原本のパスのバイト列とファイル実体から算出するが、ファイルを開く権限にはならない。原稿や復旧記録は書き換えない。1版1 MiB・1文書8版・全体64版／8 MiBまでで、上限では既存の版を自動削除しない。本文は暗号化していない。原子的な原本保存をまたぐ引継ぎは、同じ選択先の置換結果をアプリが確認した場合だけ許す。引継ぎは履歴の照合先だけを変え、既存の履歴を結合・削除しない。失敗時に原本保存や復旧の成否は変えない。通常版では最後に確認した保存版を明示操作でのみ記録し、現在本文との比較時に原本を読み直さない。同じパスにあった別実体の版は、パスの照合用指紋を持つ記録に限り、別の確認操作の後に読み取り専用で比較できる。同じ原稿とは扱わず、権限や引継ぎの根拠にしない。同じ原稿の差分を確認してから本文へ戻す場合は別途確認し、シートを閉じた後も元のタブ・確定本文の版・保存先・ネイティブ編集面を照合できるときだけ、Undo可能な未保存の編集にする。原本と保存版履歴は変更せず、未保存本文の退避は通常の復旧経路を使う。
- 大容量ファイルは警告し、ログビューア化しない
- macOSの書類オープン通知は、OSが明示的に渡したローカルのファイルURLだけを受け取る。編集用の原稿を開いた後に、利用者がシステムパネルで親フォルダを選んだ場合だけワークスペースとして記憶する。取り消した場合も選択済み原稿を保持する。リンクや非対応本文は既存の読取り経路で拒否し、編集中の本文を置き換えない。同じ場所・実体・文字コードで本文バイトが変わっていた場合は、通知で選んだ版を既存の読み取り専用比較に使える。最初に開けたタブに限り、取得済みの版と現在の保存基準を照合してから案内する。追加のアクセス・書込みは行わない。通常開発版の書類タイプ宣言は既定アプリを設定しない。

### Workspace Root Grant

- ワークスペースとして明示選択したフォルダの権限は、サイドバーや、その権限で編集・保存するタブが使っている間保持する。配布版は最後に選んだ1フォルダのアプリスコープのブックマークを保存する。
- 表示中の子フォルダの一覧と、利用者が選んだ原稿の読取り・編集用オープンには、このルート権限を子孫に再利用してよい。子フォルダの一覧結果だけでは権限を追加しない。左ペインの原稿行から既存の編集用タブへ戻るときも選択した親・原稿を照合し、既存の本文・権限・保存基準を取り替えない。同じ場所・実体・文字コードでバイトが変わっていれば、読取り済みの版を明示比較に使える。照合した同じパスに別実体がある場合は、二重に編集用として開かない。
- 子孫を使うたびに、記録した親・子の実体と版を再照合し、シンボリックリンクを追わない。ルートが置換・失効した場合は再利用せず、明示選択へ戻す。
- 第二世代では通常起動時とメニューからの再開時に、記憶した1フォルダの権限と実体を照合する。フォルダを明示的に閉じた場合、通常起動で再開しない。Finderから指定された原稿は過去のタブより優先し、同じ作業フォルダならそのブックマークを再利用する。タブの記録に本文や別の権限は含めず、照合できた同じフォルダと相対名・ファイル実体に限定してディスクから開く。明示指定済みのShift-JIS／EUC-JPは文字コードと版の照合値のみ記録し、同じ版でだけその指定を再利用する。異なる版を推測で開かない。同じパスを別実体の編集用タブがすでに保存先として保持している場合は、そのパスを二重に関連付けない。未保存本文の復旧は別操作とし、原稿は書き換えない。
- 名前検索は、原稿一覧を表示している選択済みワークスペースでの明示操作に限る。上限付きの名前一覧だけをメモリに保持し、検索語をパスとして使わない。本文は選んだ1件を、ルートから親子関係・実体・観測版を再照合してから開く。同じ場所・実体・文字コードの編集用タブへ戻る場合、本文バイトの変更はその読取り済みの版を使う明示比較として案内し、保存基準や権限を更新しない。起動時の走査や永続索引は作らない。
- 横断本文検索は、同じワークスペース内の保存版を利用者が検索実行したときだけ読む。検索対象は最大256候補とし、ディスク上の1原稿10 MiB・総読取り32 MiB（ファイルが大きくなっていないか調べる分を含む）を上限とする。結果には全文ではなく、照合値・件数・位置と、表示対象の最大64原稿・各64一致について、同じ保存版から取った短い抜粋だけを一時保持する。結果を選んだときは同じ原バイトか再照合し、現在のタブの本文が異なる場合は位置を適用しない。同じ場所・実体・文字コードの原本が保存基準から変わっていれば、結果選択時に再照合した版を明示比較に使える。名前検索・横断本文検索のどちらも、読み取り専用で開く構成では、結果選択時に確認した実体・文字コード・原バイトが同じ既存タブへ戻れる。比較専用タブと別実体は再利用せず、権限や保存基準も更新しない。検索による書き込み・永続化・外部送信はない。
- フォルダReaderは初期表示を現在のフォルダ直下に限り、利用者が範囲を切り替えた場合だけ名前検索と同じ上限（64フォルダ・4,096行・深さ8）で候補名を取得する。2〜100件の確定済み候補のうち、表示する1章だけを現行のルート権限で有界に読む。相対フォルダ名は表示と絞り込みにのみ使い、入力された文字列をパスにしない。表示するたびに親子・実体・版を照合し、古い要求や失効した結果を表示しない。本文・章順・権限は永続化せず、編集タブ・未保存本文・原稿・復旧を変更しない。
- この再利用は一覧と読取りの往復を減らすためのもので、署名・サンドボックス・配布の実機検証を代替しない。

## OKF Compatibility Review

OKF (Open Knowledge Format) compatibility review は、通常のworkspace openとは
別の明示操作としてのみ許容する。

- 対象はユーザーが選択済みのworkspace rootまたは明示的に選んだsubfolderに限定する
- 一回のbounded・cancellable scanとし、起動時解析、background indexing、
  file watcher、永続cache databaseを追加しない
- Markdown text、frontmatter、reserved file、bundle-relative Markdown link
  だけを解釈し、project fileの実行、Git状態、外部serviceを参照しない
- symlinkやlink targetを含め、選択root外へ出るpathを読み込まない
- directory walkはsymlink file / directoryを追跡せず、regular `.md` fileだけを
  明示budget内で読む。non-Markdown fileは数え分けて内容を読まない
- unknown field/type、broken link、missing `index.md`は安全に読める限り助言とし、
  自動修正、自動保存、frontmatter生成を行わない
- `resource:`、citation、Markdown linkのURLを自動fetchしない。外部linkはmetadata
  として分類するだけで、review surfaceからOS handoffもしない
- review surfaceはmetadata、file list、findingだけを表示し、bundle本文の
  Markdown image、inline HTML、HTML previewをrenderしない
- scanはdisk snapshotであり、dirty tabとの差を明示する。concept openは既存の
  dirty tabを尊重し、disk内容で置き換えない
- invocationはmain Safe Editor windowの明示操作に限定し、Agent Workbench、
  Assist、startup/background処理から呼び出せない
- derived compatibility resultはmemory上のpreviewとし、hidden manifest、
  link graph、Book databaseとして保存しない

詳細なslice contractは `v1.11-okf-draft-preview-design.md` を参照する。

## Markdown Preview

Markdownプレビューを実装する場合は、初期状態で安全側に倒す。

- HTMLは無効化またはsanitizeする
- `script` は実行しない
- 外部リンクを勝手に開かない
- リンククリックでアプリ本体のWebViewをページ遷移させない
- 外部画像を勝手に読み込まない（リモート既定オフ、https のみ・有界 fetch・redirect 追跡なし）
- ローカルファイル参照の扱いをUI上で明示する
- ブロックした画像は、理由（workspace 外相対 / 絶対 / リモート / 未配置など）と
  次の操作をプレースホルダに書く
- workspace 外ローカル画像は、既定の **現在の文書で親フォルダを明示許可**、または
  警告付きの **すべて読む（OS が許可した範囲）** 設定のときだけ読み込む。文書単位の
  許可は新しく開いたタブへ引き継がず、localStorageへ保存しない。Rust は canonical path、
  image型、サイズを検査し、既定モードでは承認 root 外を拒否する
- 書き出し時の画像埋め込みは設定で制御（既定オン）。Markdown source は黙って書き換えない
- 明示コマンド「外部画像を assets に固定」のみ、読める参照を workspace `assets/` に
  コピーして Markdown を **1 Undo の編集**で書き換えてよい（自動保存しない）
- Preview のリモート読込がオフのとき、上記固定コマンドが `https` 画像へ通信する前に
  警告確認を行う。拒否時は通信・コピー・source 編集を行わない
- 詳細: `docs/v1.xx-image-media-boundary-plan.md`

ユーザーが明示的にクリックしたリンクの扱いは、次の境界を守る。

- 選択中ワークスペース内の相対Markdownリンクで、対応テキストファイル
  だけをアプリ内タブで開いてよい
- `http:` / `https:` / `mailto:` / `tel:` などの外部URLは、同一
  WebViewでは開かず、OSの既定ブラウザまたは既定アプリの新規外部
  ウィンドウへ渡す
- 未対応ファイル、絶対パス、ワークスペース外パス、危険なschemeは、
  アプリ内遷移も外部起動もせず止める。Preview のように status 表示を
  持つ surface では、既存のステータスメッセージで止める
- in-app HelpのMarkdown文書も同じルールに従う。Help本文内のURL
  クリックでPreferences / Helpダイアログやメインアプリ全体をページ
  遷移させてはいけない

## OS Handoff

Safe Editor Mode は任意コマンド実行を持たない。ただし、ユーザーが
明示的に起動した固定用途の OS handoff は許容する。

許容される OS handoff は次に限定する。

- `http:` / `https:` / `mailto:` / `tel:` の明示外部URLを、OSの既定
  ブラウザまたは既定アプリへ渡す
- 既存の選択ファイルまたはフォルダを、OSのファイルマネージャで表示する
- アプリが生成したHTMLを、アプリ内のWebViewでPDFデータへ変換し、
  ユーザーが保存ダイアログで選んだ `.pdf` へ書き出す

外部URLとファイルマネージャ表示は、プラットフォームごとの固定コマンドテンプレートで実装し、
フロントエンドから任意の実行ファイル名、任意引数、shell入力を受け取らない。
PDF書き出しは外部コマンドや印刷UIへ渡さず、アプリ内WebViewとWebKit PDF生成APIで完結させる。
Rust側でURL scheme、PDF保存先の拡張子、HTMLの空入力、ウィンドウラベルを
検査し、危険なscheme、`.pdf` 以外の保存先、Agent Window からの呼び出しを拒否する。
第二世代では、書き出しが成功したときだけ、直近の成功通知から利用者が明示した操作で、その書き出し先URLをAppKitに渡してFinderで選択する。ファイルを開く操作や任意パスの入力は増やさず、URLを永続化しない。Finderの選択は書き出し時のファイルの実体・版を再確認する操作ではない。

## Security Report Triage

外部または自動生成されたセキュリティレポートを扱う場合は、まず現行ツリーと
照合する。存在しないファイル、古いWebアプリ構成、または別プロジェクト由来の
`fetch()` / `NEXT_PUBLIC_*` / `API_BASE` / 認証フォーム / token保存指摘は、
そのまま実装リスクとして扱わない。

2026-06-26時点の現行アプリでは、フロントエンドから任意のHTTP APIへ
`fetch()`する経路は確認されていない。Safe Editor / Assist / Agent
Workbench のフロントエンド境界は Tauri `invoke` と Rust 側コマンド検証で
扱う。`localStorage` はテーマ、表示設定、最近使ったファイル、下書き、
Agent Workbench の有効化希望・同意・allowlist provider などのローカル状態に
限定し、API key、password、外部サービストークンの保存場所にしない。

テーマの視覚演出（季節アンビエント、`crt` ジョークテーマの WebGL シェーダー
など）は、すべてプロシージャル（外部テクスチャ fetch なし、`blob:` URL 生成
なし）でアプリバンドル内に完結し、既定の CSP を変えない。ジョークテーマは
「あえて読みにくい」演出を許容するが、既存の安全境界（任意コマンド実行、外部
通信、Preview の sanitize 等）を壊さない範囲で追加してよい。

Agent Workbench に関するレポートは [Agent Workbench Boundary](agent-workbench-boundary.md)
と照合する。UI 側の保存値だけで信頼せず、Rust 側で distribution lane、
window label、mode gate、consent、provider allowlist、workspace root の
検証が維持されているかを確認する。

## Diff

Diffは2つのテキストを比較する機能に限定する。

Gitの状態、ブランチ、stage、commit、push、pullは扱わない。

## AI Assistance

AI支援を入れる場合も、常時補完や自動書き換えにはしない。

許容される形は以下に限定する。

1. ユーザーが範囲を選ぶ
2. 候補を生成する
3. Diffで確認する
4. ユーザーが明示的に適用する

Agent Workbench Mode はこの AI Assistance 方針とは別の任意モードである。`hazakura-note` は汎用 shell prompt や任意コマンド欄を提供せず、直接起動できるのは allowlist された agent CLI だけに限定する。CLI 内部で何ができるかは CLI 側仕様とユーザー操作に依存するため、ユーザー責任と既存の external-change / conflict handling を明示する。

Hazakura Local Assist or Foundation Models-based assistance must stay closer to the AI Assistance rule than to Agent Workbench, including in the App Store lane. It may change the unsaved editor buffer only after an explicit user action and only as an AI edit transaction that records before/after text, source, target scope, and review state. These edits must remain inspectable through Diff, change history, or an equivalent review surface before the user saves. Hazakura Local Assist must not expose tool-calling side effects, background workspace indexing, generic chat, command execution, local HTTP fallback, provider plugins, automatic save, or hidden/irreversible file application without a fresh boundary review.

App Store版の追加Core AIモデルは、signed app内の固定catalog IDに対するユーザーの明示操作でのみ
Apple-hosted managed asset packを取得する。Apple-hosted経路ではrendererやhelperへ任意URL / 任意local pathを渡さず、
pack内manifestのmodel ID・schema・runtime契約、safe path、サイズ上限、全ファイルのsize / SHA-256を
確認する。不完全・symlink・manifestとpayloadの不一致は`Ready`にせず、生成へ渡さない。
互換なpack更新ではアプリに埋めたmanifest全文との一致を要求しない。配信元とpack versionの信頼は
Apple-managed経路に置き、独立したbyte固定署名と同等とは主張しない。
download完了は候補の自動生成やsource変更を開始しない。削除は生成中のmodel pathを無効化しない。

C-3のローカルCore AIモデルは、Hazakura管理のCustom Models配下またはユーザーが標準フォルダ選択で
明示登録したresource folderに限る。外部フォルダはread-only security-scoped bookmarkを保存し、
Rustで構造を検証してから選択する。生成helperも同じbookmarkを自プロセスで解決してアクセス権を開き、
local contractを再検証する。登録解除はbookmarkのみを消し元のファイルを消さない。
任意URL・GGUF・モデルの自動取得・クラウドfallbackはこの経路に加えない。

A bounded editing conversation may refine one current unapplied proposal, but
the full candidate, original-versus-candidate Diff, stale state, discard, and
explicit apply controls belong to a distinct review area rather than assistant
chat turns. Conversation alone must not mutate the editor buffer.

Hazakura Local Assist may show bounded, user-visible operation feedback in
the Assist Window to make the alpha behaviour understandable.  This
feedback is UI state, not a provider transcript or diagnostics log.  It
may describe the app-known lifecycle, such as target kind, approximate
target length, sending / generating / applied / cancelled / failed phases, and
whether the result is reviewable before save.  It must not show raw
Foundation Models prompts, raw model responses, hidden system
instructions, chain-of-thought-like "reasoning", broad document
excerpts, filesystem paths, secrets, or provider internals.  It must not
be persisted, exported, copied through Support Diagnostics, or sent to
another process beyond the existing explicit Hazakura Local Assist request
and AI edit transaction flow.
