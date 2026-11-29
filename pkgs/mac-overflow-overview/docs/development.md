# 開発

このfileは、このrepositoryを変える人向けのdocである。buildは`swift build -Xswiftc -swift-version -Xswiftc 5`と`nix-build`の2つで、nixの`checkPhase`が下のgateを走らせる。使う人向けは[README](../README.md)。

## 開発

### self-testの実行

```bash
nix-build -E 'with import <nixpkgs> {}; callPackage ./pkgs/mac-overflow-overview.nix {}'
```

`overflow-diagnostics --bench`、`--bench-scan`、`--bench-probe`、`--bench-tick`がrelease buildの計測 (fixtureはAXに書かない。`BENCH_ROUNDS=n`で`--bench`を同一processで反復し`sample`に載る)。`checkPhase`がbuildした`overflow-diagnostics --self-test`を走らせる。installされるbinaryにはsuiteもbenchもlinkしない (`tests/nix-minimal-core.sh`が`nm`で確かめる)。出力は`model tests passed`の1行で、AXとScreenCaptureKitの実機挙動は手動で確かめる。coreのsuiteは`Sources/OverflowSelfTests/`、benchと診断の入口は`tests/`に入る。barのsuiteは`Sources/OverflowSelfTests/Bar/`にあり、生成物の`OptionalSuites.swift`が`barSuites()`で呼ぶ (pluginのないbuildではこのdirectoryをcompileせず、`barSuites()`は空)。checkoutでは`swift build && "$(swift build --show-bin-path)/overflow-diagnostics" --self-test`が同じsuiteをpluginのsuiteごと走らせる。

pi拡張の報告形式は、checkoutでは`plugins/AgentMonitor/integrations/pi-agent-state.ts`から、install済みbinaryでは`../share/mac-overflow-overview/AgentMonitor/integrations/pi-agent-state.ts`で確かめる。

`--config`を読むのは先頭の2引数だけである。

### runtime test

```bash
tests/runtime-snapback.sh
tests/runtime-recovery.sh
tests/runtime-restart.sh
tests/runtime-spaces.sh
tests/runtime-place-latency.sh
tests/runtime-fullscreen.sh
tests/runtime-panel.sh
tests/runtime-wallpaper.sh
```

どれもpackage rootから実行し、実機とscreen unlockが要る。lock中はskip (exit 2) する。`SessionSight`がlock中を禁じるので、unlock後の追従は`runtime-recovery.sh`、`prepare-restart`を跨ぐ構造は`runtime-restart.sh`が検証する。`runtime-place-latency.sh`はkittyとkittenを要し、2枚以上のdisplayで`--monitor DISPLAY_ID`を省略するとexit 2する。予算は既定100msで`TILING_MS`で調整する。

### 開発のloop

SwiftPMはpackage rootの上のdirectoryを見られないので、開発中は`plugins/<Name>`へsymlinkを張る。

```sh
ln -s ~/cfg/wm-plugins/Tabs plugins/Tabs
python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift
swift package purge-cache && swift build && "$(swift build --show-bin-path)/overflow-diagnostics" --self-test
git checkout Sources/CLI/InstalledPlugins.swift && rm plugins/Tabs
```

`plugin-list.py`は選択なしなら`plugins/`の全directory (symlinkを含む) を選ぶ。`Sources/CLI/InstalledPlugins.swift`はcommitされた生成物で、nix buildは毎回それを`plugins/`の内容と突き合わせてbuildする。だから最後の行で両方を戻し、tracked fileかsymlinkのどちらかだけを残す。

Releaseはnixのcallだけである。このcheckoutから自分のpluginだけをbuildするには次を使う。

```sh
nix-build -E 'with import <nixpkgs> {}; callPackage ./pkgs/mac-overflow-overview.nix { pluginSources.Tabs = ./wm-plugins/Tabs; }'
result/bin/mac-overflow-overview usage
```

`plugins = []`はcoreだけのbinary (status barのhostも入らない)、`plugins = [ "Tabs" ]`は外部plugin 1つだけのbinaryになり、両方でもbuildする。新しい世代へ切り替える前に`prepare-restart`を送り、駐機windowはSIGTERMでも`shutdownRestore`が戻す。

`tools/concurrency-warnings.py --out DIR`は`-strict-concurrency=complete`のSIL診断を行・file・summaryに分ける (`-typecheck`は隔離検査を飛ばす)。`@MainActor`はまだ足していない。

### gate

`checkPhase`は次のgateを走らせる。

- `python3 tools/layer-gate.py`はmoduleごとのSILと各fileが書いた型名からdirectory間の参照を読み、層順序 (`Model`、`Support`、`Spaces`、`Windows`/`Persistence`、`Contract`、`Bar`、`Engine`、`UI`、`Daemon`/`OverflowSelfTests`、`Plugins`、`CLI`) の上向き参照が`tools/layer-baseline.tsv`に載った対の外にないことを確かめる。`Plugins`はplugin directoryの予約rankで、別のpluginを名指すと`plugin A uses plugin B`で落ちる。対が解消したら行を消す。毎回、`Model/`に`Engine`と`CapsOverlay.Feature`、`Wallpaper/`に`CapsOverlay.Feature`を足したコピーも拒む。
- `python3 tools/readme-tables.py --check`は`docs/development.md`の構成表が`Sources/`、`plugins/`、`tests/`の全fileを1回ずつ挙げ、`README.md`の設定キー表が`Config.swift`と`plugins/`の`PluginSettings` accessorに一致し、両fileのリンクが解決し、`README.md`が20480 byte、`docs/development.md`が32768 byte以下であることを確かめる。`--write --config DIR`が設定キー表を`README.md`へ書く (DIRは`tools/config-usage.py --out`)。`--self-test`が両fileのfixtureで同じ規則を確かめる。
- `python3 tools/nix-settings.py --check`は`--write`が`Config.swift`のkey表と`plugins/`のaccessorから`pkgs/mac-overflow-overview-settings.nix`を作り、commitされたfileと違えば落ちる。keyやpluginを足すとき、defaultや範囲を変えるときに走らせる。
- `python3 tools/config-render-check.py`は`tests/nix-config-fixture.nix`の`settings`をrenderして`SelfTestConfigRender.swift`のliteralと突き合わせ、`refused`の2つがkeyのpath付きの評価errorで落ちることも確かめる。`--write`がliteralを書き直す。`nix-instantiate`が要る。
- `python3 tools/apple-api.py --check`はSDKの定数ごとに受け持ちが1つあり、`handled`の証拠のfileがその定数を使い、`covered`の先が`handled`で、製品fileはSDKの値を文字列で書かない。SDKが変わったら`--update`が定数を写し直す。受け持ちの行を1つ消したコピーも拒む。
- `python3 tools/plugin-api.py --check`は`tools/plugin-api.tsv`をtext走査で作り直して突き合わせ (`--write`)、`modules/api`だけに対して`Engine`、`DaemonMain`、plugin moduleを名指す3つのprobeが拒まれ、`tests/fixture-plugin/`がcompileできることを確かめる。
- `python3 embed-svg.py --check`はpluginの`Assets/*.svg`とcommitされた`EmbeddedBarAssets.swift`を`plugins/<Name>`、なければ`external/<Name>`で比べる。`--write`は`plugins/`の下にしか書かない。
- `python3 tools/window-managers.py --check`は3つのTSVから`docs/other-window-managers.md`の表と対比図5枚を作り、一致を確かめる (`--write`)。`--verify-source <project>=<dir>`は`path:line`をそのcommitのtreeで確かめる。
- `python3 tools/diagrams.py --check --pele PATH`は`docs/diagrams/*.mmd`のSVGがsourceと一致し、`docs/*.md`が全SVGを表示することも確かめる。`--write`が描き直す (peleは`tools/pele.nix`)。
- `bash tests/nix-minimal-core.sh`はminimal coreのmatrixを3つのbuild (`plugins = []`、既定、`plugins = []` + `tests/fixture-plugin`を`pluginSources`に渡した外部plugin入り) で確かめる (`nix-build`が要る。出力のpathを3つ渡せばbuildせずに走る)。coreから出した7つの機能 (active border、bar、transitions、input profile、`measure-corners`、maximize、zen) のsymbolが`plugins = []`のbinaryにlinkされず既定のbinaryに入ること、`fullscreen`・`zen`・`measure-corners`が`plugins = []`のbinaryにexit 2で拒まれ既定のbinaryの`usage`に1回だけ載ること、外部pluginの`fixture:ping`が外部plugin入りのbuildにだけ載ること、どのbuildにもself-test moduleが入らないことを確かめ、3つのbinaryのbyte数を出す

## pluginを書く

pluginはdirectory 1つと、それが作るSwift module 1つである (directory名がmodule名)。barは`Sources/OverflowKit/Bar/`のcoreで (pluginを1つでも選んだbuildだけに入る)、pluginではない。入口は`Plugin.swift`の`public final class Feature` 1つだけで、`OverflowPlugin` (daemon half)、`BarPlugin` (bar half)、またはその両方にconformする (`tools/plugin-list.py`がそう要求する)。状態は`Feature`が所有し、engineの操作は`PluginContext.host` (`PluginHost`) 越しに呼ぶ。daemonはpluginごとに1つのhandleを`init(context:)`と`reload(context:)`に渡す。最小の例は`tests/fixture-plugin/`にある。

```swift
import OverflowKit

public final class Feature: OverflowPlugin {
    public init(context: PluginContext) {}

    public static let commands: [PluginCommandSpec] = [
        Feature.make("tabs:toggle", on: Feature.self) { _, _ in .success() }
    ]

    public func start() {}
}
```

### 拒まれるもの

compilerが拒むもの。plugin moduleは`modules/api` (`OverflowKit`と`OverflowSelfTests`) だけに対してcompileされ、別のpluginのmoduleは`modules/plugins/`に置かれる。だから`Engine`をはじめkitのinternalな宣言は`import OverflowKit`の後にも存在せず (`cannot find type 'Engine' in scope`)、pluginが別のpluginをimportすることもできない (`no such module 'CapsOverlay'`)。`checkPhase`はこの2つと、`tests/fixture-plugin/`が`modules/api`だけでcompileできることを毎回確かめる。

textでしか閉じられないものを`tools/plugin-list.py --check`が両方のrootの全Swift fileに課す。

- `Plugin.swift`に`public final class Feature`は1つだけで、`OverflowPlugin`、`BarPlugin`、またはその両方にconformする。どちらにもconformしない`Feature`はfileとlineを添えて拒まれる
- `@testable`も`@_spi`も書かない (`OverflowKit`は`OverflowSelfTests`のために`-enable-testing`でcompileされるので、`@testable import OverflowKit`はinternalをすべて晒す)
- `audience`が`cli`の宣言 (`App`とそのmember) を書かない。CLIのentry pointで、compilerはpluginからこれを見せてしまう

pluginから見えるのは`tools/plugin-api.tsv`の`audience`が`plugin`の行だけ。この表 (`tools/plugin-api.py --write`) は両moduleのpublic宣言とmemberを1行ずつ並べ、2つのversion間のdiffが移行costである。

build treeでは`tools/plugin-list.py --check`が各名前を`plugins/<Name>`と`external/<Name>`で解決し、同じ規則を課す。pluginを外すとmoduleごとlinkされないので、commandはusageにもdispatchにも現れない。

### daemonが呼ぶ順

- `init(context:)`は`DaemonDelegate.init`で生成する。`context`は`config`、`host`、`settings`を持ち、ここでchordを登録する
- `start()`は`applicationDidFinishLaunching`でlist順に1回ずつ
- `prewarm()`は起動0.1秒後
- `stop()`は`stopServices`でlistの逆順
- `reload(context:)`は`reload-config`のたび

commandは`static let commands: [PluginCommandSpec]`に`Feature.make("usage", on: Feature.self) { feature, args in ... }`で宣言する。名前は`usage`の先頭語の`<plugin>:<verb>`で、`<plugin>`は公開名 (`tools/plugin-list.py`がmodule名から導く。`CapsOverlay`なら`caps-overlay`)、`<verb>`は小文字・数字・`-`の空でない並び。coreのcommand名に`:`はなく、pluginはそれを名前に使えない。daemonは`DaemonDelegate.init`で、まずinstall済みpluginの`commands`を`engine.add(command:owner:)`で`PluginCommands`へ登録し、それからどのpluginの`init(context:)`も`engine.serving(<plugin>)`のもとで呼ぶ。規則に反する名前と同じ名前の2回目の登録はstderrに1行 (plugin名・usage・規則) を出して拒まれ、pluginはそのcommandなしで動く。

chordも同じである。`init(context:)`の中で`context.host.add(chord: PluginChordSpec(keyCode:modifiers:request:isEnabled:))`を呼ぶ。`keyCode`はCarbonの`kVK_…`、`modifiers`は`ChordModifiers` (`command`、`alternate`、`control`、`shift`。eventのflagsとの完全一致)、`request`は発火するcommand、`isEnabled`はlookupのたびに呼ばれる。英数key (key code 102。holdのkey) と先に登録したpluginのあるchordは拒まれてstderrに1行 (owner、chord、規則。先のownerがいる場合は両者のownerとcommand) を出し、そのchordなしで動く。構築の間以外の`add(chord:)`も拒まれる。lookupはuserの`[binds]`、pluginのchordの順で、`[binds]`のcommand名にはinstall済みpluginのcommand名が使える (chordを持たないcommandも)。coreの既定chord表は空で、このrepositoryが同梱する67 chordは`input-profile` pluginの表である。

holdとpointerも同じ2つのregistryを通る。`context.host.add(hold: PluginHoldSpec(keyCode:window:request:))`はmodal keyを1つ持ち、そのkeyを修飾子なしで押している間のkeyDownを`request(keyCode)`が答え、`window`秒以内にkeyを使わずに離すとtapを再送する。`context.host.add(pointer: PluginPointerSpec(modifiers:wheelAllowsShift:clickAllowsShift:wheel:click:))`はwheelとleft/right clickを持ち、修飾子が`modifiers`と一致するときだけ消費して、batchのstep数と(右か、Shiftか)を`wheel`/`click`に渡す。どちらもownerは1つで、2人目は拒まれてstderrに1行を出し、構築の間以外の`add(hold:)`/`add(pointer:)`も拒まれる。specがないkeyはそのままappへ通り、`[binds]`は変わらず効く。

```swift
_ = context.host.add(
    chord: PluginChordSpec(
        keyCode: UInt16(kVK_CapsLock), modifiers: [],
        request: Ipc.Request(command: "caps-overlay:toggle"),
        isEnabled: { [weak self] in self?.enabled ?? false }
    )
)
```

Option tapも同じである。`init(context:)`の中で`context.host.add(optionTap: PluginTapSpec(count:request:isEnabled:))`を呼ぶと、coreがOptionの2回・3回tapを数え、`count`ごとにそのpluginの`request`をdispatcherへ渡す。`count`は2か3だけで、その外と先に登録したpluginのある`count`は拒まれてstderrに1行 (owner、count、規則。先のownerがいる場合は両者のownerとcommand) を出し、そのcountなしで動く。`isEnabled`はhand-overのたびに呼ばれ、falseの`count`は何も渡さない。構築の間以外の`add(optionTap:)`も拒まれる。`Launcher`が`launcher:double-tap`と`launcher:triple-tap`を登録する。

extension点 (`LayoutExtension`/`InputExtension`) は単一所有。`context.host.claim(layoutExtension:)`と`claim(inputExtension:)`が`Bool`を返し、2人目は拒否されてstderrにclaimantの型名が出る。`CapsOverlay`は`CapsOverlayController`で両方を1回だけclaimする。

floating windowはownerごとの主張である。`context.host.claimFloatingWindow(_:)`がそのpluginの名前でwindowをfloatingとして主張し、`releaseFloatingWindow(_:)`が自分の主張を外す。主張はpluginの`stop()`では外れず`start()`の後も残るので、外れるのはpluginが自分で外すときか、`releaseOwnedWindow(_:)`でそのwindowの全ownerの主張が落ちるときだけである。

### barに表示するplugin

`Feature`が`BarPlugin`にもconformすると、`bar` processも構築する。contextは`BarContext`で、`settings`だけを持つ (barはengineも`host`も持たない)。

- `init(context:)`は`BarMain.run`が`Config.load`の後に合成根の順で構築する。`context.settings`は`[plugin.<name>]`のcursorである
- `makeItem(for:)`はslotごとに1回。`.center`と`.leading`はdisplayごとに1つ、`.body`・`.heading`・`.section`はpopupを開くたびに1つずつ
- `start()`はpanelを作った後、plugin順に1回ずつ
- `stop()`は逆向き

itemは`NSView`で、`extent` (`.center`・`.leading`・`.heading`・`.body`は幅、`.section`は高さ)、`onExtentChanged`、`popupTitle`、`press(_:at:)`、`shown()`、`hidden()`を持つ。`popupTitle`はpopupのtitle stripに出すiconとlabel (`PopupTitle`) で、既定はnil。popupのtitleは`.body` itemの`popupTitle`、なければ`.heading`・`.section` itemの順で最初の`popupTitle` (`PopupView.title`)。`extent == 0`のitemは置かれない。`extent`が変わったら`onExtentChanged?()`を呼ぶと、そのsurfaceがlayoutし直される。displayの再構築とpopupの開き直しでは`makeItem(for:)`をもう一度呼び、置かれていたitemには`hidden()`を呼ぶ。`press(_:at:)`のpointはitem自身の座標で、stripは左右のclickを、popupは左clickだけを届ける。`.center`はdisplayのstrip中央に置かれ、plugin順で最初に返した1つだけが置かれる。そのframeへのpressがpopupの開閉handleで、`extent`はlabelのhit幅の2倍 (左右に余白)。`.body`はpopupの左columnで、popupの高さは`.body`があれば44ptのtitle strip + その`extent`、`.body`がなく`.section`だけならその積み上げ (`BarGeometry.popupHeight`)。収まらない`.section`は置かれない。`.body`も`.section`も置かれないpopupは列を持たず、開かない。`.leading`列の右端は中央slotの左端 (notch画面はnotch左端との手前) から8pt内側。barは内蔵のitemを持たず、5つのslotはplugin順に、pluginのitemだけで埋まる。

commandはdaemonのinstanceで走るので、`BarPlugin`だけのpluginはcommandを持てない。barのhostはpluginを1つでも選んだbuildにだけ入る (`Dns`のようなbarだけのpluginが`bar`のために要るから)。pluginが1つもないbuildには`bar`がなく、usageにも載らず、unknown commandとしてexit 2する。既定のplugin順では`BarClock`がclockとcalendar bodyを、`AgentMonitor`がagent cardを、`Dns`がDNS cardを、`ControllerMode`がcontroller cardを供給する。

### repositoryの外のbar plugin

bar pluginも`pluginSources.<Name>`でrepositoryの外から渡せる。directoryの中身は`plugins/<Name>/`のpluginと同じで、`Plugin.swift`の`public final class Feature: BarPlugin`、その`BarItem` (どのslotに置くかを`makeItem(for:)`が決める)、生成済みの`EmbeddedBarAssets.swift`である。`python3 embed-svg.py --write`は`plugins/`の下にしか書かないので、外のpluginは生成したfileを自分でcommitする。`--check`は`plugins/<Name>`がdirectoryでなければ`external/<Name>`を読み、`plugins/`から外したtreeでは`TARGETS`からもその行を外す。`integrations/`は[「nixで使う」](../README.md#nixで使う)のinstall ruleが`external/<Name>/integrations/`から`share/mac-overflow-overview/<Name>/integrations/`へ入れる。

### self-test

self-testはpluginのdirectoryに置く自由関数 (`func name(_ test: inout SelfTest)`) で、`extension Feature: PluginSelfTests`の`static let selfTests: [SelfTestSuite]`に並べる。`overflow-diagnostics --self-test`はcoreのsuiteの後にこれらを走らせる (`SelfTest.run(pluginSuites:)`)。pluginのsuiteはsuite専用のmoduleとしてbuildし、productのplugin moduleには入れない。suiteはpolicyのある側に置く: 既定の67 chord、英数長押しのmove・pan・workspace、Option+wheel/clickの規則は`plugins/InputProfile/SelfTestInputProfile.swift`にあり、coreの`SelfTestKeyBindings.swift`と`SelfTestEngine.swift`は`[binds]`の解決と、specがないときに入力を素通りさせるmechanismだけを持つ。pluginのdirectory内で`extension SelfTest`を書くとそのblockは`OverflowSelfTests`に帰属し、pluginの型を使った時点で`OverflowSelfTests uses <Name>`としてlayer gateが落とす。

### このrepositoryにpluginを足す

1. `plugins/<Name>/`を作り、`Plugin.swift`に`public final class Feature: OverflowPlugin`を書く (barに出すpluginは`BarPlugin`、両方に出すならその両方)
2. `swift package purge-cache`を実行する。SwiftPMのmanifest cacheは`Package.swift`の内容でしか無効化されず、directoryの追加を見ない (nix buildは毎回評価するので不要)
3. `python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift`で合成根を作り直してcommitする (選択なしなので`plugins/`の全directoryが乗る)
4. `python3 tools/layer-gate.py` (`Plugins` rank。pluginは他のpluginを使ってはならない)、`python3 tools/plugin-list.py --check`、`swift build`で確かめる
5. `plugins = []`と`plugins = [ "<Name>" ]`の両方でもbuildする

## 構成

`Sources/OverflowKit/`は機能ごとのfolderに分かれる。self-testは`Sources/OverflowSelfTests/`、CLIは`Sources/CLI/`、pluginは`plugins/`の下のfolderにあり、nixの`plugins`引数がbuild時に選ぶ (repositoryの外のpluginはnix buildが`external/<Name>/`へcopyする)。moduleはcoreの`OverflowKit`と`OverflowSelfTests`とpluginごとの1つである。`Package.swift`は`plugins/`を走査してpluginのtargetを作り、nix buildは選択されたpluginだけを`swiftc`でcompileして1本のbinaryにlinkする。`OverflowSelfTests`は`@testable import OverflowKit`で内部に触れ、`CLI/`は両方と選択されたpluginに依存する。pluginは`modules/api`だけに対してcompileするので、kitのinternalな宣言はpluginから見えない。

表の左のcellはdirectoryで、各fileはそのdirectory内の名前で書く。

| ディレクトリ | ファイルと役割 |
|---|---|
| `Model/` | `Geometry.swift` `Point`/`Box`の基本型と述語。 `Model.swift` C++ `Model`の移植。column構造と挿入規則。 `Audit.swift` 不変条件の語彙とpolicy-freeな`layoutShape`。 `OverviewModel.swift` C++ `OverviewModel`の移植。cardと遷移の幾何。 `Bezier.swift` hyprutils `CBezierCurve`の移植。 `MonitorInfo.swift` monitorのid・workArea・`NSScreen`一覧、barの高さ。 `Presence.swift` presenceの判定。mass vanishを3回まで保留。 |
| `Support/` | `Config.swift` 寛容なTOML parserとcoreのkey表、検証。 `SettingsDocument.swift` parseのissueとconfig読込み。 `PluginSettings.swift` pluginが自分のsectionを読むcursor。 `PluginState.swift` pluginが自分のstateを保存するfile。 `OverviewAppearance.swift` overview描画のpure層。背景、枠、色、角丸。 `InteractionLatencyPolicy.swift` 100ms budgetの分解。 `Ipc.swift` unix socketのJSON lines。 `SingleInstance.swift` `primary.lock`による単一instance。 `Trace.swift` trace seamと8MB×3世代の回転。 `Observers.swift` pluginが購読するeventの型。 `WallpaperCache.swift` 壁紙のdecode cache。 |
| `Spaces/` | `WorkspaceStore.swift` 可視monitor×workspaceのmembershipとsnapshot。 `WorkspaceAudit.swift` workspace class層の不変条件のtagging。 `WorkspaceStoreAudit.swift` monitor×workspaceのshape・id・所有の監査。 `NativeSpaceTopology.swift` native Spaceの読み取りとprojectionの検証。 `NativeSpaceSession.swift` boot UUIDとWindowServer lifetimeの証拠。 `SessionSight.swift` sessionの可用性。lock中はmodelを壊さない。 `SpaceSight.swift` native Spaceの認識とwindow所属の刻印。 |
| `Persistence/` | `StatePersistence.swift` model全体のsnapshot (state.json) の保存と復元。 `StatePersistenceMigration.swift` 旧snapshotの`Snapshot`へのdecode。 |
| `Windows/` | `AXKernel.swift` windowの列挙・識別・採用分類とper-PIDのAX lane。 `WindowCatalog.swift` window scanの台帳。frame差分、intake、floating。 `WindowObserver.swift` AX通知の購読とecho除去、destroy確認。 `Capture.swift` overview表示中だけwindowごとのSCStream。 |
| `Contract/` | `Plugin.swift` daemon pluginのprotocolと`PluginHost`。 `Extension.swift` 単一所有のextension点。 `Transition.swift` 遷移のport (publication・slide・cover)。 `LayoutOverride.swift` layout overrideのport (pin・frame・fill・release・carry)。 `Parking.swift` 駐機cornerと自動選択。 `Chord.swift` chordと修飾子、pluginのchord登録。 `Hold.swift` pluginのhold layer (modal key) の登録。 `KeyNames.swift` key名とchordのtext。 `Pointer.swift` pluginのwheel/clickの登録。 `WindowDecoration.swift` 窓装飾の観測port (snapshot、event)。 `BarItem.swift` barのslotに置くitemのprotocolとpress。 `BarPlugin.swift` bar pluginのprotocolと`BarContext`。 `BarHost.swift` bar hostのprotocolと`PluginTable`。 |
| `OverflowKit/Bar/` | `BarGeometry.swift` status barのpure層。slotとpopupのframe、notch推定。 `StatusBar.swift` `bar`のhost。strip、popup、slotのlayout。pluginありのbuildだけ。 |
| `Engine/` | `CornerRadius.swift` 角丸の解決 (既定・override・server)。 `DropIndicator.swift` overviewのdrop位置の枠。 `Engine.swift` model単一所有者のコア。宣言、起動、layout解決。 `EngineAdmission.swift` intake入口が共有するdestinationの認可。 `EngineAudit.swift` engine全体の不変条件の監査。 `EngineContextWork.swift` display contextのlifetimeと遅延処理。 `EngineCreatedPlacement.swift` 新規windowの置き場所。 `EngineDisplays.swift` displayの再構成とruntime ID・geometry変更。 `EngineEvents.swift` AX eventの受け付けと新規windowの採用。 `EngineFocus.swift` engine起点focusの解決と認可。 `EngineFocusSelection.swift` model上の可視性と選択scope。 `EngineGestures.swift` native drag/resizeのpreviewとrelease。 `EngineMutation.swift` publicationの拒否をcommand結果へ写す。 `EngineNativeFullscreen.swift` native fullscreenの検出・probe・復帰。 `EngineNavigation.swift` workspace切替、pan、window移動、column密度。 `EngineOverview.swift` overview橋渡しとstatus JSON。 `EnginePanel.swift` side panel dockの開閉と予約。 `EnginePersistence.swift` state.jsonの保存・復元・handover。 `EnginePins.swift` layout overrideのregistry。有効なpinの解決、staleなpinの解放、fillの転送。 `EnginePlacement.swift` tiled/floatingの遷移と新規windowの挿入。 `EnginePublication.swift` frame書込み、settle、publicationの拒否判定。 `EngineReconcile.swift` 2秒reconcileとdrift-heal。 `EngineRecovery.swift` recordの回収と駐機逸脱の修復。 `EngineSlide.swift` 遷移port越しのpublicationとcover着地。 `EngineSpace.swift` (display, Space) ごとのworkspace群の退避と復元。 `EngineWindowTransfer.swift` 画面間の配置。 `EngineSelection.swift` solitaryなlayout pinの選択・公開・解除の規則。 `FocusArbiter.swift` focusのintentとactivation echoのguard。 `FrameApplier.swift` frame書込みのowner管理、retry、probe。 `KeyBindings.swift` `[binds]`の解決。 `LayoutPublication.swift` layout publicationのgeneration管理。 `Parker.swift` AeroSpace式corner駐機とmonitorの帰属。 `PluginChords.swift` pluginのchord registry。 `PluginHolds.swift` pluginのhold registry。 `PluginHost.swift` engine操作の入口とcommand・chord・tap・hold・pointerの登録。 `PluginPointers.swift` pluginのpointer registry。 `PluginTaps.swift` pluginのOption tap registry。 `SuspendedDisplays.swift` publicationを止めているdisplayと理由。 `UIOutlets.swift` EngineがUIに求める操作。 `WindowChangeInterpreter.swift` 外部move/resizeの解釈と入力burstの遅延。 `WindowDecorationObserver.swift` 装飾portの実装。 |
| `UI/` | `InputController.swift` event tapの入力。key・wheel・clickのdecode、holdの記録と再送。 `KeyMap.swift` key chordのlookup順。 `OptionTapWatch.swift` Option tapの数え上げ (pure)。 `Overlay.swift` overview panel。選択、drag、keyboard、window枠。 `DisplayTicker.swift` overviewの開閉を動かすdisplay link。 `SidePanelButton.swift` 画面端のtoggle strip。 |
| `Daemon/` | `App.swift` CLIが呼ぶ入口。 `DaemonMain.swift` `daemon`の合成根。 `Invocation.swift` 起動引数のparse。 |
| `OverflowSelfTests/` | `SelfTest.swift` ctestの移植とsuiteの型。 `SelfTestAudit.swift` 不変条件ごとのwitnessとreachability。 `OptionalSuites.swift` barのsuiteの入口 (生成物)。hostがなければ空。 `ScriptedTransitions.swift` 遷移portのscripted double。 `SelfTestBorder.swift` frame配信とhover、overview sidebarの規則。 `SelfTestCapsLock.swift` Caps Lockの消費。 `SelfTestConfigIssues.swift` 寛容なparseのgate。 `SelfTestConfigRender.swift` 設定文のrenderと`--config`のgate。 `SelfTestContract.swift` `@testable`なしのplugin視野。 `SelfTestDelivery.swift` frame着地の予算と順序。 `SelfTestDisplayHealth.swift` displayごとのfocusのscope。 `SelfTestDisplayIsolation.swift` displayの分離と再接続。 `SelfTestDisplayOverrides.swift` displayごとのoverrideの寿命。 `SelfTestDisplayRouting.swift` pointer routingとcorner。 `SelfTestDisplayTransfer.swift` display間のtransferとcache。 `SelfTestEngine.swift` engine core。 `SelfTestFaultsCatalog.swift` catalogのfault injection。 `SelfTestFaultsEngine.swift` engineのfault injection。 `SelfTestFloatingClaims.swift` floating windowの主張のgate。 `SelfTestGen.swift` 決定的な乱数とop stream。 `SelfTestKeyBindings.swift` `[binds]`の解決とchordのtext。 `SelfTestLatency.swift` 100ms budgetの検証ラダー。 `SelfTestLifecycle.swift` lifecycle回帰。 `SelfTestLayoutPins.swift` layout overrideのself-test用のproviderとpinの規則。 `SelfTestModel.swift` model core。 `SelfTestNativeFullscreen.swift` native fullscreenの分類。 `SelfTestNotifications.swift` Appleの通知の受け持ち。 `SelfTestOpenReassert.swift` openの再適用。 `SelfTestOptionTap.swift` Option tap registryと数え上げ。 `SelfTestOverlaySeam.swift` extension越しのengine gate。 `SelfTestPanel.swift` side panelの開閉と予約。 `SelfTestPersistence.swift` state.jsonの版移行。 `SelfTestPlatform.swift` platform分類。 `SelfTestPluginChords.swift` pluginのchord・hold・pointer registry。 `SelfTestPluginCommands.swift` plugin commandの名前空間とdaemonの使うhalf。 `SelfTestProperty.swift` modelのproperty suiteとshrinker。 `SelfTestPropertyEngine.swift` engineのproperty suite。 `SelfTestRestart.swift` 再起動を跨ぐ構造の保持。 `SelfTestRetry.swift` 拒まれたframeのretryとgive-up。 `SelfTestRetrySize.swift` retryが着地したsizeを保つ。 `SelfTestRobustness.swift` robustness suiteのdispatcher。 `SelfTestSettings.swift` `PluginSettings` cursor。 `SelfTestSpace.swift` Spaceのassignmentと往復。 `SelfTestSpaceRouting.swift` native Space越しのrouting。 `SelfTestSpaceTopology.swift` topologyの復元と未知の構成。 `SelfTestSuspension.swift` suspended displayの応答。 `SelfTestSuite.swift` pluginのself-test suiteの型。 `SelfTestTrace.swift` trace seamの隔離。 `SelfTestTransitions.swift` 遷移portなし・ありのpublicationの規則。 `SelfTestWallpaperCache.swift` 壁紙cache。 `SelfTestSolitaryPins.swift` solitaryなlayout pinの規則。 `FakePluginHost.swift` pluginのself-testが使う`PluginHost`のfake。 |
| `OverflowSelfTests/Bar/` | `SelfTestBar.swift` barとslot、popupの幾何。 `SelfTestBarItem.swift` bar itemの契約。 `SelfTestBarPlugin.swift` bar pluginの契約。hostと一緒にだけcompileされる。 |
| `CLI/` | `main.swift` 引数を`--config`、`daemon`、生成根の`bar`、CLIへ振る。 `InstalledPlugins.swift` 合成根 (生成物)。公開名、両halfの型、`InstalledBar`。 |
| `plugins/ActiveBorder/` | `Plugin.swift` 入口。daemon half。`measure-corners` command。 `ActiveBorderController.swift` tickerとquery、枠の配置。 `ActiveBorderRules.swift` 表示とpollの規則。 `ActiveBorderSettings.swift` glowの2 key。 `ActiveBorderView.swift` 枠とglowの描画。 `CornerMeasurement.swift` `measure-corners`の角丸実測。 `SelfTestActiveBorder.swift` self-test。 |
| `plugins/AgentMonitor/` | `Plugin.swift` 入口。daemonとbarの両half。 `AgentMonitor.swift` local coding agentの監視とkittyへのjump。 `AgentCardsItem.swift` stripのagent card列。 `AgentStyle.swift` agent cardのfont。 `AgentMonitorSettings.swift` `remote-hosts`の検証。 `EmbeddedBarAssets.swift` pi/codexのicon (生成物)。 `SelfTestAgentMonitor.swift` self-test。 |
| `plugins/BarClock/` | `Plugin.swift` 入口。bar half。 `ClockItem.swift` `.center`のclock。 `CalendarItem.swift` `.body`のカレンダー。 `ClockStyle.swift` style定数とカレンダーの寸法。 `ClockFormat.swift` clock書式と月計算、notch・slot幅 (pure)。 `SelfTestClock.swift` self-test。 |
| `plugins/CapsOverlay/` | `Plugin.swift` 入口。daemon half。 `CapsOverlay.swift` Caps Lockのoverlay。中央配置とtile退避。 `CapsOverlayRules.swift` caps overlayのpure規則。 `CapsOverlaySettings.swift` `enabled`など3 key。 `SelfTestCapsOverlay.swift` self-test。 |
| `plugins/ControllerMode/` | `Plugin.swift` 入口。bar half。 `ControllerCardItem.swift` controller mode card。 `ControllerModeClient.swift` controller companionのsocket client。 `SelfTestControllerMode.swift` self-test。 |
| `plugins/Dns/` | `Plugin.swift` 入口。bar half。 `BarDns.swift` DNS切り替えとlatency実測。 `DnsHeadingItem.swift` popupの`DNS`見出し。 `DnsSectionItem.swift` DNS provider card 3枚。 `EmbeddedBarAssets.swift` Cloudflare/Googleのicon (生成物)。 `SelfTestDns.swift` self-test。 |
| `plugins/InputProfile/` | `Plugin.swift` 入口。daemon half。chord・hold・pointerの登録。 `ProfileChords.swift` 既定の67 chord表。 `ProfileHold.swift` 英数長押しのmodal layer (move・pan・workspaceの3 map)。 `ProfilePointer.swift` Option+wheelとOption+click。 `SelfTestInputProfile.swift` self-test。 |
| `plugins/Launcher/` | `Plugin.swift` 入口。daemon half。 `LauncherArguments.swift` 起動引数の分割とsocket pathの置換 (pure)。 `LauncherSettings.swift` tap countごとの6 key。 `SelfTestLauncher.swift` self-test。 |
| `plugins/Maximize/` | `Plugin.swift` 入口。daemon half。`fullscreen`。maximizeのlayout override。 `SelfTestMaximize.swift` self-test。 |
| `plugins/Zen/` | `Plugin.swift` 入口。daemon half。`zen`。zenのlayout override。 `SelfTestZen.swift` self-test。 `ZenRules.swift` zenの面積と枠、`[plugin.zen]`。 |
| `plugins/Transitions/` | `Plugin.swift` 入口。daemon half。遷移portの主張。 `TransitionController.swift` portの実装。glide・slide・cover・prewarm。 `TransitionPlan.swift` pan glideの計画 (pure)。 `Animator.swift` CADisplayLinkのbezier補間。 `WorkspaceSlide.swift` displayごとのcover panel。 `WorkspaceSlideProxy.swift` monitorごとのcover。 `SelfTestTransitions.swift` self-test。 |
| `plugins/Wallpaper/` | `Plugin.swift` 入口。daemon half。 `WallpaperPanel.swift` 左端の壁紙picker。 `WallpaperSettings.swift` `directory`の検証。 `SelfTestWallpaperPanel.swift` self-test。 |
| `tests/` | `RuntimeLatencyMonitor.swift` CGWindowListによるframe cluster計測。 `Bench.swift` 開発用の`Bench`。fixtureはAXに書かない。 `BenchScan.swift` window list・settle probe・idle tickの計測。 `DiagnosticsMain.swift` installしない診断binaryの入口 (`--self-test`、`--bench`)。 `InstalledPluginSuites.swift` pluginのsuiteの合成根 (生成物)。 |

## statusの`delivery`

`status`の`delivery`は、frame書込みの結果をengineが保持するstateから導く。

| field | 内容 |
|---|---|
| `settling` | animation、workspace slide proxy、またはpanのpublication待ち (pan.pending) が残っている間true |
| `outstanding` | 書込みを終えていないwindowの配列。要素は`id`、`owner`、`stage` (`write`は未送信、`verify`はprobe待ち) |
| `unplaced` | engineがtargetに置けていないwindowの配列。要素は`id`、`owner`、`reason` (`app-frame`はappが自frameを維持し`requested`と`shown`付き、`write-failure`は連続失敗でtilingから降格) |
| `gaveUp` | engineがtarget書込みのretryを諦めたwindow idの配列 (昇順)。含まれるidはそのcommandのframeが着地していない |

commandの後に`status`をpollし、`delivery.settling == false`、`delivery.outstanding == []`、`delivery.gaveUp == []`になった時点で、そのcommandのframeは着地したと判定する。`gaveUp`が空でなければ、そのidのwindowは着地しておらず、pollを続けても変わらない。deadlineはretryとprobeの定数から導いた3秒である。

`tests/runtime-place-latency.sh`と`status`のcallerがこれを読む。

## Apple の API との対応

Appleがwindow managerのために用意した定数には、WMの受け持ちを1つずつ対応させる。`tools/apple-api-dispositions.tsv`が各定数に`handled` (製品fileが使う)、`covered` (同じ状態を別の定数で受ける)、`excluded` (規則と理由) のどれかを与え、SDKが宣言しないのにsystemが出す名前とSDKにないsubroleの文字列は`tools/apple-api-undeclared.tsv`に、非公開の関数は`tools/apple-api-private.tsv`に置く。SDKが変わったら`tools/apple-api.py --update`がheaderから`tools/apple-api-sdk.tsv`を写し直し、増減した定数を出力するので、増えた分に受け持ちを書く。

## 設計

Appleのwindow serverとそのAPIに対するこのWMの位置づけ、入力からframeまでの流れ、windowの採用と破棄、workspaceの切替、focusのintent (それぞれTLA+ modelのstate chart付き)、pluginの一生、nix build、注意点は[設計](design.md) (英語) にある。図は`docs/diagrams/*.svg`で、`tools/diagrams.py`が`.mmd`から描く。AeroSpace、yabai、rift、yashikiとのchannelの対比は[対比](other-window-managers.md) (英語) にある。
