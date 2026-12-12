# wm の完成形と実装順

対象は `5065990cf60496b4031c724f8bf31b217d2be552`。この文書は後継実装者への仕様で、実装済みの機能一覧ではない。前回の監査の実測は有効だが、「panel・モジュール分割・flake は先送り」という実施範囲はこの文書で取り替える。**U00〜U12 はすべて納品範囲。順番は依存関係であって、途中の緑は全体の完了ではない。** 本番への switch と push だけは、設計上の宿題ではなく運用者の決定として分ける。

## 1. 利用者から見た完成形

- **wm を使う人**は Nix にプラグイン選択・設定を一度書く。ビルドと配置が同じファイル・同じバイナリを指す。`wm check-config` はそのファイルを、`wm --config PATH check-config` は指定したファイルを、daemon も GUI も起動せずに検査する。無効な bind を緑にしない。
- **プラグイン作者**は自分のリポジトリに製品と任意のテストを置き、wm のファイルを編集せずにビルド・テスト・追加・除外できる。通常の製品コードは SDK のみを import する。読むために得た値では実際の workspace や window を変えられない。操作するには所有者を識別する入口を通る。
- **wm の開発者**は、機能の方針をそのプラグインだけで変更できる。カーネルは tiling・所有・focus・配置の整合性を決める。macOS の AX、イベントタップ、画面キャプチャ、ファイル、タイマーをテストするために本物のウィンドウを動かす必要はない。実機のタイミングや描画品質については、模擬テストを実測の代わりにしない。
- **配布する人**は、一つの固定リビジョンから SDK、製品、テスト、flake、Home Manager 構成を検証できる。「比較用 matrix が通った」「この Personal の成果物が通った」「実際に切り替わった」は別の事実として表示する。

## 2. 設計の決定

### 2.1 Swift：公開するものを先に決めてから、物理的に分割する

既存の L0〜L5 をそのまま六つのターゲットにはしない。`docs/design.md` の U10 の測定では 377 の内部名が層をまたぎ、うち 83 は上向きだった。これは**過去の層別集計**であって、新設するターゲット数でも除去すべきメソッド数でもない。新しい分類は「どちらがデータを所有し、どちらが交換可能か」で決める。

| 完成時のターゲット（名前は設計案） | 所有するもの | 依存してはならないもの |
| --- | --- | --- |
| `WmCore`（外部向け SDK として名前を維持） | プラグインの入口、ID・読み取り値・操作契約、command spec、プラグイン設定カーソル。bar/overview 等に macOS 表示型が本当に必要な契約は Darwin 用として明示 | Engine、実 store、AX 書き込み、daemon、テスト |
| `WmKernel` | workspace・window の可変モデル、所有・配置・世代・操作の終了、配置要求と結果。OS への要求や受け取るイベントの型はここまたは SDK の適切な側で定義 | 出荷 plugin、UI、具象 AX、launchd、CLI |
| `WmDarwin` | AX/Spaces の観測、書き込みの直列化、画面と入力・capture の実装。kernel が要求する操作を実行し、結果を返す | 出荷 plugin・daemon の起動順・特定機能の方針 |
| `WmRuntime` | 設定読込、IPC server、保存の入出力、adapter の組み立て、plugin の登録・開始・停止。選択した型は引数で受ける | `plugins/Panel` 等の具体型を直接 import すること |
| `WmCLI` / 選択式の bar host | `WmCLI` は引数・終了値・選択済み構成を組み立てる場所。bar host は bar プロセスで項目の寿命を管理 | 製品から `WmSelfTests`、CLI から `@testable import` |
| `plugins/<Name>` / `WmSelfTests` / diagnostics | 製品プラグインは SDK のみ。`WmSelfTests` はテスト用の実 kernel fixture と fake。プラグインの suite は製品＋テストキットを使える | 製品から他 plugin の実装、fake、bench への依存 |

依存方向（左が右を使用）：`WmKernel → WmCore`、`WmDarwin → WmKernel + WmCore`、`WmRuntime → WmDarwin + WmKernel + WmCore`、`Plugin → WmCore`。CLI の生成部だけが選択した plugin と runtime を結ぶ。公開 SDK は leaf。例：kernel が AX を呼びたいから `import WmDarwin` を足すのは不可。必要な「この世代の frame を適用する」という操作を kernel 側で定義し、runtime が Darwin 実装を渡す。同様に外部 plugin に `AXKernel` 丸ごとを再公開しない。`CapsOverlay` の `parseWindowList`、要素からの frame/ID 読み等は実利用なので、必要な読み取りを残すか、その plugin が所有する OS 処理に移す。

`public` は SDK 利用者に約束するもの。ツリー内の連携は `internal`、同一 package の別 target 間でのみ必要なら `package`。Nix で個別に `swiftc` を使う場合も package identity を明示し、外部 plugin を同一 package 扱いしない。製品用 SDK は `-enable-testing` 不要、テスト用ビルドは別。目標は「すべての内部コードを隠した気になる」ことではなく、外部製品を製品用の import path **だけ**で実際にコンパイルできること。

### 2.2 Nix：一つの profile 値、一つの package、複数の入口

次は完成時の利用例（現在の構文ではない）。`mkProfile` はここに挙げる引数から**一度だけ**製品 derivation を作る。既存の `pkgs.callPackage ./wm { … }` はこの関数が返す `.package` に委譲し、flake を必須にしない。

```nix
let
  profile = wm.lib.mkProfile pkgs {
    plugins = [ "Panel" "Overview" "Tabs" ];  # 順序を保存
    pluginSources.Tabs = ./Tabs;
    extraFrameworks = [ "CoreImage" ];
    settings.core.visible-columns = 3;
  };
in {
  home.packages = [ profile.package ];
  home.checks = [ profile.checks.matrix profile.checks.deployment ];
}
```

`profile.checks.deployment` は **`profile.package` 自身**。同じ引数で別経路から再構築しない。`matrix` は minimal・default・置換 fixture の比較なので、利用者が設定を変えても変えない。wrapper・bare・設定ファイル・統合用ディレクトリのパスを利用者に連結させず、profile が返す。`settings = null` は設定同梱なし、`{}` は空設定を明示して検証する wrapper。両者を同一にしない。`plugins = null` は文書化した既定の順序、`[]` は本当に bare。重複・不明な名前・衝突・不正な framework 指定はビルド待ちではなく評価時に、どの引数が悪いかを示す。derivation が生成するソースの中身は評価で読まず、ビルドで検査する。

flake は同じ関数の薄い入口にする。`lib.mkProfile`、`packages.<system>.default` / `minimal`、`checks.<system>.*`、`devShells.<system>.default`、`homeManagerModules.default` を公開する。配布側の lock と利用側の `pkgs` の選択は分ける。Personal の外部 4 plugin や秘密の設定は配布側 flake の入力にしない。macOS の製品を Linux で動くと表示しない。実ビルドした Darwin system だけをサポート済みとする。

### 2.3 設定と拡張を一箇所で説明できるようにする

- **設定**：core と各同梱 plugin は、自分が解釈するキー・型・制約・既定値の宣言を所有する。Nix の型、Swift の decoder/validator、リファレンスをこの宣言から導く。現在の `tools/nix-settings.py` が Swift の書き方を逆解析することを恒久的な仕様にしない。既定値を知っていることと TOML に明示されたことは別々に保持する。生成物を残すなら差分検査を一つにする。plugin 個別の設定ロジックを kernel に足さない。
- **外部設定**：外部 plugin が同じ宣言を提供すれば生成時検証に参加できる。未提供なら、型が表現できるか・その section の所有者がリンクされるかまでが静的保証。未読キーや実環境の検査は `start/reload` 側の結果として区別する。検証のために plugin の `init` や GUI を起動しない。動的な外部キーを既知と偽って成功を表示しない。
- **plugin の所属**：`Products` と `Tests` をファイルシステム上で分け、entry のモジュール名・daemon/bar の役割・任意の suite・schema・assets/frameworks を一つの小さな記述（例 `plugin.json`）で表す。実際の Swift ファイル一覧は所属ディレクトリから得る。SwiftPM と Nix が同じ記述を読み、登録用の Swift を生成する。記述と実際の protocol conformance の一致はコンパイラが検査。コメント文字列やクラス宣言の改行位置にリンク結果を依存させない。選んでいない製品 plugin はリンクしない。
- **役割と寿命**：登録時には owner と構築中の権限、実行時にはその plugin が使う読み取り・操作を渡す。claim の競合理由、拒否時に何を所有していないかを返す。`init/start/prewarm/reload/stop` の許される処理を表にする。購読は取り消せる形にし、`start → stop → start` で通知が倍にならない。floating claim のように現仕様で stop/start をまたぐ所有と、一回の start に属する timer/購読を混同しない。daemon 終了時は取得の逆順で片付ける。信頼済み Swift コードの誤用防止であって、悪意ある同一プロセスのコードの隔離を約束するものではない。

## 3. 実装チケット：各単位に完了判定を置く

各単位は一コミットに収まらなければさらに分ける。どのコミットも正の対照と否定ケースを備え、既存の判定を通す。負の対照を動かす場合は先に clean ビルドが緑であることを確認し、mutant と Nix build を並走させない。現在の gate の意味が製品仕様の変更で変わる場合は、古い保証のどこを置き換えたかを記録し、同じコミットに新しい振る舞いの検査を置く。行を消しただけでは完了にしない。

**リポジトリをまたぐ変更の渡し方**：wm と nixos-config は別々に pin される。SDK や plugin 形式の破壊的変更を一方だけ先に適用して、古い Personal が赤のまま次へ進まない。まず旧形式でも動く追加を判定し、次に scratch consumer で外部 4 件を移して旧/新両方の対照を取る。新形式が必須になる単位では、その wm rev、テストに使う consumer rev、外部ソースを一組に固定して judge する。製品やテストからの旧 API 使用箇所がゼロになった変更で移行用部分を削除する。旧 pin からのアップグレードを文書化することと、最新の製品に旧 API を永久に残すことは別である。

**順序の理由**：U00–01 で何を判定したかを確定し、U02–03 で設定値とコマンドの意味を固定する。U04 の外部ビルドを基準に U05–06 で SDK を狭め、U07 でその SDK の十分性を panel の交換で示す。その後 U08 で物理分割し、U09 でリンクと実行時の不在を確認する。U10 が同じ成果物を配り、U11–12 が第三者による再現と旧版からの移行を確認する。U11 にまとめる検査も、各不具合の回帰テスト自体はその単位で先に追加する。

### U00　基準と移行対象を固定する

`5065990`、使用した nixpkgs・SDK・Swift・system、matrix の三つの cell、個人構成の**実際の package** を別々に記録する。fresh xref、`tools/plugin-api.tsv`、boot-list、実製品/外部/suite 別の API 利用者、CLI usage・終了値・設定・永続状態の代表 fixture を保存する。旧版が読む `state.json`、Personal の 33 値と panel slot 順、既存 external 4 plugin の pinned source を移行用データとする。個人の実状態や絶対ホームパスを公開 fixture に入れない。`wm --config …`、bar、Overview、Zen、Maximize、CapsOverlay、panel、再起動を対象に、変えてよい外部仕様を明記する。

**完了**：クリーンな入力で既存 matrix / Personal が緑。以後の差分が「新しい不具合」か「明示した仕様変更」かを比較できる。パフォーマンスは既存の overview・frame delivery・ring・restart の測定方法と、同一環境のばらつきから許容幅を先に記録する。値を後から都合よく設定しない。

### U01　Nix の入力と成果物を一意にする（N1・N3）

`wm-build.nix` の fileset を見直す。同じ `pkgs` で checkout と `fetchGit` を比較すると、前回は `tools/__pycache__` だけで違う `.drvPath` になった。固定 Git 入力で judge し、直接 `callPackage` する場合にも Python cache、`.build`、ログ等を取り込まない。新しい Swift ファイルを毎回二箇所に登録する方法には戻さない。`default.nix` / `verify.nix` / 利用側 `pkgs/darwin.nix` を 2.2 の profile に集約。取得、描画、コンパイル、設定 wrapper、比較 check を別の仕事として表す。成果物が自身を入力とする check を自身のビルドに入れない。

**完了**：同じ tracked input と `pkgs` なら、clean checkout / Python 実行後 / Git pin の `src`・製品 drv が一致。製品 Swift の変更は drv を変える。部分選択・順序変更・外部＋追加 framework でも配布と deployment check の drv が一致。settings だけの変更では Swift 製品を再ビルドしない。ソース入力に必要なゲートや assets を落としていない。

### U02　settings を評価時から実行時まで往復させる（N2）

`wm-settings.nix`、`wm-config.nix`、`Support/Config.swift`、`Support/SettingsDocument.swift`、`PluginSettings` と生成・比較ツールを 2.3 の契約に揃える。TOML 全仕様を新たに実装するのではなく、wm の受理する文法を定義する。文字列・引用キー・リスト・コメント内の `#`・エスケープ・数値・slot 順を renderer と parser で一致させる。未対応値はキーのパスを示して拒否。Nix の path は store に取り込み参照を保ち、普通の文字列パスはコピーしない。相対 path / store 参照つき文字列を平文化して context を落とさない。Nix store の設定は秘密の置き場所ではないと文書化する。

**完了**：`0.0000004` が 0 に化けない。改行・引用符・逆斜線・Unicode・文字列配列が実際の Swift 値に戻る。asset は checkout を消した環境でも読め、wrapper の closure に含まれる。誤キー・誤型・未選択 plugin section は赤。動的な plugin キーについて保証の範囲を偽らない。`settings=null`、空、Personal の三つを検証し、slot 名の見た目でなく順序と値を比較する。

### U03　CLI、設定検査、daemon の判断を一つにする（S2・N5）

`Sources/CLI/main.swift`、`CheckConfig.swift`、`Daemon/Invocation.swift`、`Engine/PluginHost.swift` の `PluginCommands`、`DaemonMain.swift`、`Ipc.swift` を対象にする。静的 plugin table から受理 command・owner・引数の扱い・拒否理由を一度の規則で計算する。usage、bind、IPC dispatch はその結果を使う。`usage` は「未知のコマンドを利用して一覧を出す」という手法に依存しない正式な照会にする。パッケージの config はデフォルトとして供給し、任意の引数列に別の `--config` を無条件で前置しない。先頭の明示指定を優先、不正な位置・不足・二重指定・余剰引数は usage と終了 2。設定内容または明示ファイルに問題があれば `check-config` は 1、正常なら 0。daemon の既存 missing-file fallback は別の規則として残す。

**完了**：素のバイナリと wrapper の両方で正・負・未存在ファイル、`check-config --config /no/such/config` を検査。`solo:BAD`、owner 不一致、同じ moved command の競合、正当な plugin command を本物の CLI と daemon の登録判定の双方で照合する。GUI/AX/socket 接続なしで検査できる。Minimal で使えないコマンドは usage にないだけでなく、実際に終了 2 になる。

### U04　外部 plugin を単体で出荷・テストできるビルドにする（N4）

`Package.swift`、`wm-build.nix`、`tools/plugin-list.py`、生成される `InstalledPlugins` / `InstalledPluginSuites`、各 plugin ディレクトリを対象にする。ファイル所属と役割を 2.3 の形式へ移す。製品・suite・bench・resource・integration を区別する。Swift のバージョン、SDK、選択順、追加 framework、ソース集合を Nix と SwiftPM で明示する。ファイル名を shell の空白分割や `grep PluginSelfTests` に通さない。外部 derivation 出力と通常の path の双方を受ける。既定の SwiftPM 開発ビルドでも製品 CLI がテストコードをリンクしない。test から plugin 内部に触れる必要がある場合だけ診断用 target を使う。

**移行**：旧形式を読む必要がある期間は対応範囲を一箇所に限定し、標準・fixture・Personal の外部 4 件を新形式に移す。旧 pin を再現できる状態で利用側と対応する更新を用意してから旧推測経路を削除する。第三者向けに旧→新の最小例を残す。既存のプラグインを黙って別の名前・別の順番で登録しない。

**完了**：suite なしの外部一個、suite あり一個、複数混在、空選択、空白を含む Swift パスに対してビルドする。ある suite の登録だけを欠落させると赤。コメント変更で製品/suite の所属が変わらない。外部 integrations は設定 wrapper 経由でも辿れる。実 binary に test kit や非選択 plugin のシンボルがない。

### U05　SDK から生の可変モデルを外す（S1）

`Contract/Plugin.swift` の `records` と `workspaces(for:)`、`LayoutOverride`、`PluginHostHandle`、`WorkspaceStore`、`WindowRecord` を対象に、getter/setter の実利用を棚卸しする。まず未使用の外部 setter を閉じ、読取り専用の view/値と、意図した書き込みの操作に分ける。`WindowRecord.writeFailures` は kernel のもの。`overlayRetreat` は owner 付き操作を使う。スクロールや描画のたびに全ウィンドウの辞書を複製しない。`Workspace` の同一性は同番号が別 Space にある場合、hibernate/restore、graft、display 再接続を区別する。外部へ渡す identity はその生存期間を表す不透明な参照またはキーにし、`Int` だけにしない。fixture のための書き込み口はテストキットへ移す。

**完了**：外部製品から `.first?.overlayRetreat = true` と `host.records[id]?.writeFailures = 0` は意図したアクセス制御でコンパイル不能。読取りと正規の操作は通る。Zen/Maximize は復元時に正しい pin を保ち、別 Space の同番号には移さない。Personal の製品も suite も公開されたそれぞれの入口で通る。公開名の純減ではなく、越えられなくなった境界を示す。

### U06　capability・登録の寿命を明示し、F3 を閉じる

`Contract/{Extension,Transition,Overview,DropTarget}.swift`、`Engine/PluginHost.swift`、`DropTargets.swift`、`InputController.swift`、`tests/fixture-plugin` を対象にする。巨大な host をメソッド数で均等分割しない。観測、登録、所有者限定の変更、期限付きの transition operation を分ける。遷移中の frame/raise は operation に結び付け、発行時にも書込み直前にも失効を検出する。一般プラグインが自分の window を置く経路は owner に限定し、owner を任意の window の書き込み許可として使えないようにする。`CapsOverlay` の通常の配置を壊さない。名前が `operation` かどうかを根拠にした lint は、型・所有・実行時の否定テストの同等以上の証拠に置き換える。

**F3**：出荷品でない fixture の `init` から本物の `layoutExtension` と `inputExtension` を claim。layout の問い合わせと input の focus-hold/release がその実装に届くこと、二番目の claimant は所有権を奪えないこと、非選択の場合どちらも呼ばれないことを検査する。FakeHost の呼出回数だけでは不可。

**完了**：二重登録、再入、期限後のキュー書込み、stop 後の callback、再 start の二重購読、遅延応答を時刻注入で検査。既存の transition/overview の置換 fixture と実 Personal が通る。製品側の標準 capability で表せることを test 用 public メソッドで代替しない。

### U07　side panel を丸ごと交換可能な plugin にする

1. `Engine.swift` / `EnginePanel.swift` の slot 選択・採用・起動中・close 回数・再試行・断念を panel が所有する状態へ集める。入力は window 出現/消失・タイトル確定・Space/画面切替・期限・ユーザー操作。出力は launch/予約/解放/表示要求。時刻と効果を分離し、遅いタイトル回答や stale timer が次の slot に作用しないよう generation を持たせる。
2. kernel に残すのは所有判定と予約領域の合成、layout と focus の整合性。`Engine.isOwned` の一貫性を維持する。panel の launch、retry、設定キー、strip の描画を「一般的な名前」にして kernel へ残さない。`EnginePanel` だけでなく focus、publication、recovery、overview status、`WindowChangeInterpreter` にある panel の直接参照を列挙して消す。
3. `plugins/Panel` が slot 方針、`SidePanelButtonController`、購読、`panel` command を所有する。既定/Personal では既存の `panel` command と `[panel]` / `[panel.app.*]` の設定・順序を保存。既存形式は plugin schema の明示 alias として読む。`Ipc.coreCommandNames` から moved-name 扱いへ移し、bare は `panel` を終了 2 で拒否。これは `5065990` の bare/部分選択に対する**意図的な仕様変更**。panel を使う部分選択には `Panel` を足す移行例を出す。Panel があるが構成 slot が空なら observer/timer/panel を始動しない。reload で slot が空↔非空になる経路も扱う。
4. 永続化は `StatePersistence` の `panelWidthsByDisplay` / `panelWidth` など実際の旧フィールドを全列挙し、既存モニター状態から panel が管理する形式へ冪等に取り込む。旧ファイルを壊す前に読める版を保存し、移行や書き込みの途中で落ちても再実行できるようにする。panel 未選択の起動で設定や幅を捨てない。`status` の既存 consumer が読む項目には既定/Personal で互換値を返す。bare の不在表現を固定する。
   実装決定（U07c）: 幅は panel へ引き取らせず、kernel が display 単位で保持する (`Engine.regionWidthsByDisplay`)。owner は `RegionSource` から読み書きだけを行い、状態 file の旧 key 名 `panelWidthsByDisplay` / `panelWidth` はそのまま読み書きする。よって移行・backup は不要で、Panel 未選択の起動でも同じ値をそのまま保存し、旧版へ戻しても現在の幅を読める。列数 `visibleColumnsByDisplay` と同じ扱い。

**完了**：無/標準/別実装で同じ kernel をビルド。bare では strip のシンボル・起動・画面購読なし、`tools/boot-list.tsv` の現行 panel 例外 5 行は実際に不要になる。標準では復元、複数 display、格納/最大化、フォーカス、異常終了後の再採用、再試行打切りを確認。fixture は WmCore のみで予約・解放でき、破棄後の予約は layout に残らない。`tests/runtime-panel.sh` の実機項目は同意済みの隔離セッションで行い、日常利用中の daemon で自動実行しない。

### U08　モジュール境界をコンパイラで強制する

U05〜U07 で実データの越境を減らした上で、2.1 のターゲットを実際に作る。手順は SDK 契約と値 → kernel＋内部ポート → Darwin adapter → runtime と CLI の起動。`Package.swift` と Nix の両方で同じ依存方向にする。`WmCore` 名は SDK として残し、過去の全内部を再 export する互換モジュールにはしない。`CLI/main.swift` / `CheckConfig.swift` の `@testable` は、引数や表示を CLI 側へ、必要な操作を runtime の package 内入口へ寄せて除く。製品 SDK の import path に runtime/test kit を置かない。

**完了**：新しい target 間の循環ゼロ。kernel は fake adapter で実アプリを開かずテスト可能。製品 plugin は SDK だけで通り、kernel/store/test kit を import する負のプローブは該当モジュール不在で失敗。診断用は real kernel をテストできる。fresh xref で旧上向き辺を新しい所有者に対応付け、単に `Contract` に移したり全メソッドを `public` にしたりしていない。`tools/plugin-api.tsv` は production SDK／suite kit／package 内を混ぜずに差分を出す。U10 の一モジュール判断はこのデータで `docs/design.md` の新しい決定に置き換える。

### U09　機能の起動と副作用を選択に従わせる

プラグイン製品、bar host の有無、bar の launchd job は区別する。既存の「空選択なら bar なし、非空なら bar host あり」を既定として互換にし、daemon-only 選択で bar を除外したい profile には明示設定を与える。bar を必要とする設定との矛盾は評価で拒否する。bar プロセスを要求していない構成で bar のウィンドウや job を起動しない。Overview の capture、Wallpaper の decode、drop indicator の panel、transition のタイマーについて、選択なし／選択して idle／操作後／stop 後のどの時点で資源があるべきかを既存仕様と対にして記録する。kernel は OS コールの結果をイベントとして取り込み、閉じた Space や古い世代への結果を破棄する。main・AX lane・capture・保存 queue の所有者を固定し、全面的な並行処理の書き直しはしない。

**完了**：presence は symbol、起動は観測した生成/登録回数、解放は stop 後の登録数で別々に検査する。閉じた状態の footprint、最初の overview、遷移中の frame、ring の drag は U00 と同じ負荷・ビルド条件で比較。タイマーを削って初回表示だけを遅くする等の交換条件を隠さない。

### U10　flake と Darwin 用 Home Manager モジュールを提供する

新しい `flake.nix` / lock、既存 `default.nix` / `shell.nix`、共有 profile 関数、HM モジュール、`accessibility-host/` が対象。flake と非 flake の二つのパッケージ実装は作らない。HM は `enable`、plugin 選択・外部ソース・設定、bar の有無、検証方針、必要なら caller の package/profile を受ける。package を差し替えたときに裏で既定版を再構築して検証しない。設定付き profile は設定ファイルの供給元を一つにし、必要なら従来 XDG パスにはそのファイルへのリンクだけを張る。HM は macOS のサービス管理、wm はアプリの意味的 schema を所有。個人の色・壁紙・外部コマンドを上流モジュールのデフォルトにしない。

`nixos-config` 候補の `pkgs/darwin.nix`、`modules/home/darwin/wm.nix` と `mac-bar.nix` を実際の移行対象とする。固定ローカル `file:///Users/mekann/...` を配布手順から外し、到達可能な固定入力を使う。未 push の候補はローカル override でテスト可能にするが、それを配布済みとは呼ばない。旧 `services.wm` の個人用オプションは settings への変換を提供して利用設定を同じ変更で移し、二重に launchd job を有効化しない。

accessibility host の bundle identity と TCC 認可経路を保持する。daemon と bar の新旧切替、`prepare-restart` の遅着、旧プロセスが残った場合を扱う。無変更の activation は不要な再起動をせず、変更時は旧世代が終了してから新世代を一度だけ開始。`kickstart` の成功だけを daemon の正しさとみなさない。

**完了**：`nix build .#default`、`.#minimal`、`nix flake check`、従来の `callPackage` を同じ固定 `pkgs` で検証。最小 HM example と Personal の activation package を **switch せずに** build し、`home.checks`・インストール先・設定パス・生成 plist・broker の引数が同じ profile を指すと確認する。無効化時は job と自動起動なし。クリーンな別 checkout でホーム絶対パスや `<nixpkgs>` の偶然の解決に依存しない。実 TCC/launchd の切替試験は専用ログインで別記する。

### U11　検証を配布可能にし、誰でも同じ判定を再実行できるようにする

現在 `.audit` や `/tmp` にしかない必須手順を、固定入力を受ける tracked な `tools/` / `tests/` と Nix check に昇格する。ローカルログや個人 plugin の内容そのものは昇格しない。Swift コンパイルが必須な検査とリポジトリ全体で一回の検査を分ける。fresh xref と `layer-matrix` は選択 cell ごとでなく revision ごとに一回、必要な sourcekit のある Darwin 環境で実行し、不在なら skip を PASS にしない。renderer の評価は外側の Nix が fixture を生成して Swift の consumer に渡し、sandbox 内から Nix を再帰呼出ししない。SwiftPM のテスト、schema・SDK 差分、既存のモデル検査の対象を明示し、関連する state machine を変えたら `spec/` のモデル/反例との対応も更新する。

| 検査対象 | 必須の反例・観測 |
| --- | --- |
| Minimal / Default / Fixture | 実行可能コマンド、未知 command の終了値、リンク済み symbol、実際に走った suite、未選択の起動 0 |
| 外部だけ / 選択順を変えた混在 / Personal | suite 任意、役割の競合、空白入りパス・追加 framework・integrations、配布 package と検証の同一性 |
| 構造 | 禁止 import / setter が期待した理由で落ちる。SDK 境界のテストは正の使用例を先に通す。配置変更だけで regex 検査が空振りしない |
| 設定・CLI・永続化 | U02/U03 の値と終了値、旧→新と中断再試行、別 Space の同番号、旧世代へのロールバック |
| ランタイム | 二重起動、遅延 callback、停止後の frame、ownership の解放、ring/overview/panel/restart。GUI 実機が必要なものは headless ビルドの成功と別記 |

コンパイル、schema 評価、実動作の結果は区別して出力する。テストは `sleep` で成立させず、状態・イベント・注入時計を使う。mutant/並行 Nix が作業ツリーを汚さないよう、判定ごとに不変ソースまたは隔離ディレクトリを用意する。既存の有効な負のテストを「新構造だから」という理由で消さない。

**完了**：新 checkout と lock から公開手順だけで標準判定が再現し、各 check に対応する壊れ方を少なくとも一つ示せる。Personal の再現は private 入力を持つ利用側が担う。flake の緑だけから Personal/実機合格を推測しない。

### U12　利用側の移行・削除・復旧手順まで納品する

README に (1) 無設定の `callPackage`、(2) flake からの Minimal、(3) HM で設定付き Personal、(4) 自分のリポジトリの plugin を単体でテストして追加、のコピー可能な例を載せ、同じ例を CI が評価する。`docs/development.md` に target 図・SDK/テストキットの違い・各検査の入口、`docs/design.md` に所有者・許可する依存と理由を残す。生成表や README のサイズ制限を緩めて説明を押し込まない。長い移行表は別文書へ。`docs/design.md` に残る古い pointer/wheel 方針や移行前の frame 書込み経路も現実に合わせる。

外部 API の破壊的変更一覧（旧名→新しい読み取り/操作、suite の配置、`panel` が必要な部分選択、設定パスの優先順位）を一枚にする。配布した interface の版を明記し、既存の 4 plugin と consumer の更新・pin を対応表にする。新しい実装へ切り替えた後、二重の registry、旧 source 推測、手書きの再レンダー、不要な public setter、移行専用の shim を削除。旧版から読み込むために必要な永続化 decoder は「死んだ互換コード」として消さない。

**完了**：新規利用者の四例、旧 Personal → 候補 → 旧世代復帰を隔離環境で通す。障害時に戻す wm rev / consumer rev / package / 状態バックアップを記録。rollback で最新状態を旧版が読めないならスナップショット復元まで試す。引継ぎには、検証した rev・lock・各 cell の store path・実行した実機シナリオ・未実行の理由・現在の稼働版を分けて書く。ユーザーの環境の switch・push は行わず、適用できる候補を渡す。

## 4. 全体の終了条件

- [ ] **構造**：2.1 のモジュールが実在し、禁止方向はコンパイル不能。SDK 経由で live model は書き換えられず、テスト用公開名が製品に混ざらない。
- [ ] **拡張**：独立した別 repo の plugin を core の編集なしで追加/除外できる。suite は任意で、宣言された suite はすべて実行。F3、transition、overview、panel には標準でない実装の動作証拠がある。
- [ ] **不在と停止**：未選択の機能はリンク・起動せず、終了した操作は効果を持たない。標準・Personal の既存操作と体感性能は U00 の対照に合格。
- [ ] **Nix**：同じ pkgs と入力なら同じ drv。package、設定、flake、HM、deployment check は同一 profile を参照し、Nix → Swift で値が保存される。配布用の手順は作者の checkout に依存しない。
- [ ] **移行**：外部 4 plugin・Personal の設定・永続状態・launchd/broker・rollback まで試験済み。検査の緑、配置候補、本番稼働を混同しない。

上記が残っていれば「監査の一部を修正した」であり、「理想状態に移行した」とは報告しない。
