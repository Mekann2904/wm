# mac-overflow-overview

macOS版overflow-columns daemon。Hyprlandのoverflow-columns pluginと同じレイアウトモデルを、
AX API + 画面外駐機による仮想workspace (SIP無効化なし) で実装する。

- 複数ディスプレイ設計（fixture検証済み、実機受入とsafe parkingは未完了）

このREADMEは事実を引くための文書である。手順は「nix で使う」と「このrepositoryにpluginを足す」の2節だけである。設計の説明 (英語) は[設計](docs/design.md)に、AeroSpace・yabai・rift・yashikiとの対比 (英語) は[対比](docs/other-window-managers.md)にある。

## nix で使う

設定はderivationの引数である。`pkgs/mac-overflow-overview.nix`が入口で、`plugins`、`pluginSources`、`extraFrameworks`の横に`settings ? null`を取る。Swiftのbuildは`pkgs/mac-overflow-overview-build.nix`にあり、入口はそれを`callPackage`で呼ぶ。

```nix
moo = pkgs.callPackage ./pkgs/mac-overflow-overview.nix {
  pluginSources.Tabs = ./wm-plugins/Tabs;
  extraFrameworks = [ "CoreImage" ];
  settings = {
    core.visible-columns = 3;
    core.layout.inner-gap = 6;
    core."border.corner-radius-overrides"."com.apple.Safari" = 12;
    core.panel.apps = [ { bundle-identifier = "com.vivaldi.Vivaldi"; launch-argument = "--app=panel"; } ];
    binds."cmd+shift+h" = "move left";
    plugin.wallpaper.directory = "~/Pictures";
  };
};
```

pluginのfileは自分のrepositoryに置き、そのdirectoryを属性名込みで渡す。このrepositoryのtracked fileは1つも変えない。

- `pluginSources.<Name>`はpluginのSwift fileを置いたdirectory (または`$out`がそれであるderivation)。名前は属性名で、store pathの末尾ではない。Swiftのidentifier (`[A-Za-z_][A-Za-z0-9_]*`) でなければならず、coreのunit名 (`Model`、`Engine`など)、予約名 (`OverflowKit`、`OverflowSelfTests`、`mac-overflow-overview`)、このrepositoryの`plugins/`にあるdirectory名 (`AgentMonitor`、`BarClock`、`CapsOverlay`、`ControllerMode`、`Dns`、`Launcher`、`Wallpaper`) は使えない。
- `plugins`をunsetにすると、`plugins/`の全directory (sort順) に`pluginSources`の全属性名 (sort順) を足したものをlinkする。`plugins = [ "CapsOverlay" "Tabs" ]`はその並びの選択で、このとき`pluginSources`の名前はすべてlistに入っていなくてはならない。`plugins = []`はcoreだけでbuildできる。
- `extraFrameworks`の各名前はpluginのcompile行とlink行に`-framework <name>`として乗る。`extraSwiftFlags`のような他のescape hatchはない (flagは`-I`を足して境界を動かせるから)。
- `settings`が`null`なら、そのbuildの出力がそのまま返る。`settings`を渡すと、返る出力はbuildの`bin/`以外の各top-level entryへのlink、`bin/` (binary以外の各fileへのlinkと`bin/mac-overflow-overview`。buildのbinaryを`--config <そのfileのstore path>`付きでexecする`makeWrapper`のwrapper)、`share/mac-overflow-overview/config.toml` (`pkgs/mac-overflow-overview-config.nix`の`toConfigText`が`settings`を生成されたschema `pkgs/mac-overflow-overview-settings.nix`に対して評価してから書く) である。設定を変えるとそのwrapperと`config.toml`だけがbuildし直り、Swiftのbuildは同じstore pathを再利用する。`settings`の中身は[「nixの`settings`引数」](#nixのsettings引数)に書く。

- pluginが`integrations/`を持つと、buildの`installPhase`がそれを`share/mac-overflow-overview/<Name>/integrations/`へ入れる (`AgentMonitor`なら`share/mac-overflow-overview/AgentMonitor/integrations/pi-agent-state.ts`)。repositoryの外のpluginも`external/<Name>/integrations/`から同じpathへ入る。`settings`を渡すwrapperはbuildの`share/`をlinkせず`$out/share/`へmergeするので、そのfileは`config.toml`と並ぶ。operatorのnix設定はそのstore pathを`"${mac-overflow-overview}/share/mac-overflow-overview/AgentMonitor/integrations/pi-agent-state.ts"`として参照し、pi拡張として`~/.pi/agent/extensions/`へ置く (このrepositoryに配置はない。現在の配置先は`~/.pi/agent/extensions/mac-bar-agent-state.ts`)。

nixは評価の時点で、buildを始める前に次を拒む。

```text
pluginSources name '9Tabs' is not a Swift identifier
pluginSources names Tabs, which is not in plugins
plugin CapsOverlay exists as both a built-in and an external source
pluginSources.Tabs is neither a path nor a derivation
```

### 有効化する

stable Accessibility broker appとlaunchd agentを登録して有効化する。brokerは更新されるdaemonをsymlink先から子processとして一度だけ起動し、restart policyはlaunchdが所有する。再起動 (generation置換) では`prepare-restart`を先に送り、恒久停止のSIGTERMは駐機windowを復帰させる。AeroSpaceとは同時稼働できない。

権限は手動付与する。初回の`overview on`/`overview toggle`はScreen Recordingの公開API promptを要求し、拒否中は空のoverviewを開かず明示的なIPC errorを返す。overviewを閉じている間はSCStreamを一切保持しない。開いている間だけ画面外駐機windowも含むlive streamを開始し、閉じた瞬間に停止・破棄するため、通常作業中にmacOSのScreen Recording privacy indicatorを残さない。overview表示中のindicatorはmacOSが所有するprivacy境界であり、公開APIから抑止できない。

1. System Settings > Privacy & Security > Accessibilityで、登録した`mac-overflow-overview-host.app`へ許可する
2. 初回overviewで要求されるScreen Recordingを許可する
3. 初回の壁紙適用で要求されるAutomation (System Events) を許可する (壁紙picker。拒否中は適用がdaemon.logに記録されるだけで、他機能には影響しない)
4. `mac-overflow-overview status`で`accessibilityTrusted`と`screenCaptureAuthorized`が`true`になることを確認する

broker appのbundle identifierと署名はdaemon derivationから分離されているため、通常のNix rebuildでAccessibility許可を付け直す必要はない。TCCはNixで安全に宣言できないmacOS user stateなので、この初回許可だけは手動境界とする。未許可時のbrokerは一度だけpromptしてstatus 77で終了し、独自pollingを行わない。再試行とthrottlingはlaunchdが所有する。

## コマンド

```text
mac-overflow-overview daemon
mac-overflow-overview bar
mac-overflow-overview status
mac-overflow-overview focus <left|right|up|down|window-id>
mac-overflow-overview workspace <next|prev|N> [--monitor DISPLAY_ID]
mac-overflow-overview move <left|right|up|down>
mac-overflow-overview move-node-to-workspace <N|next|prev> [--follow]
mac-overflow-overview pan <+N|-N>
mac-overflow-overview columns <2|3|4|next|prev> [--monitor DISPLAY_ID]
mac-overflow-overview fullscreen [toggle|on|off]
mac-overflow-overview overview <toggle|on|off>
mac-overflow-overview close
mac-overflow-overview panel <toggle|on|off|next|prev>
mac-overflow-overview zen <toggle|on|off|swap window-id>
mac-overflow-overview measure-corners
mac-overflow-overview prepare-restart
mac-overflow-overview reload-config
mac-overflow-overview caps-overlay:toggle
mac-overflow-overview caps-overlay:status
mac-overflow-overview wallpaper:toggle
mac-overflow-overview wallpaper:on
mac-overflow-overview wallpaper:off
```

pluginのcommandは`<plugin>:<verb>`で、`<plugin>`はpluginの公開名 (module名から導いたkebab-case)。coreのcommand名に`:`は含まれない。

どのsubcommandも先頭の2引数を`--config PATH`として受け取り、残りをそのsubcommandの引数として渡す。`daemon`と`bar`は`PATH`を読み、`--self-test`と`--bench`とone-shot commandは受け取って無視する。`--config`は先頭でのみ読み、`PATH`なしの`--config`はusage行 (`usage: mac-overflow-overview [--config PATH] [--self-test] [daemon | bar | <command> ...]`) をstderrに出してexit 2する。usage行は未知のflagのときも同じく出る。

daemonは次のfileを使う。

- socket: `~/Library/Application Support/mac-overflow-overview/ipc.sock`
- 状態: `~/Library/Application Support/mac-overflow-overview/state.json` (daemonが自動保存・復元)
- ログ: `~/Library/Application Support/mac-overflow-overview/daemon.log` (stderr redirect、4MB cap)
- trace: `~/Library/Application Support/mac-overflow-overview/trace.log` (`trace.enabled` marker fileで有効化、AX書込latency計測)。traceは`trace.log`→`trace.log.1`→`trace.log.2`の3世代を回転する (1世代8MB+最大1行、合計24MB上限)。capに達すると最も古い世代を捨てて書き続け、停止しない。再起動時は現在の`trace.log`のサイズから数え直し、満杯なら最初のtrace行で回転する。
- 設定: `--config PATH`のfile。nix buildに`settings`を渡すとwrapperがstoreの`config.toml`を指す ([「nixの`settings`引数」](#nixのsettings引数))。渡さないbinaryは`~/.config/mac-overflow-overview/config.toml`を読む (開発用)。

`status`は`delivery` sectionを持ち、frame書込みの結果をengineが既に保持するstateから導出して返す (新しいwriterやcounterは持たない)。

| field | 内容 |
|---|---|
| `settling` | animation、workspace slide proxy、またはpanのpublication待ち (pan.pending) が残っている間true |
| `outstanding` | 書込みを終えていないwindowの配列。要素は`id`、`owner`、`stage` (`write`は未送信、`verify`はprobe待ち) |
| `unplaced` | engineがtargetに置けていないwindowの配列。要素は`id`、`owner`、`reason` (`app-frame`はappが自frameを維持し`requested`と`shown`付き、`write-failure`は連続失敗でtilingから降格) |
| `gaveUp` | engineがtarget書込みのretryを諦めたwindow idの配列 (昇順)。含まれるidはそのcommandのframeが着地していない |

コマンドの後に`status`をpollし、`delivery.settling == false`かつ`delivery.outstanding == []`かつ`delivery.gaveUp == []`になった時点で、そのコマンドが要求したframeは画面に着地したと判定する。`gaveUp`が空でない場合、そのidのwindowには着地しておらず、pollを続けても変わらない。`delivery.unplaced`はその時点でengineが置いていないwindowを示す。pollにはdeadlineを置く。retryとprobeの定数から導いた3秒を使う。

`status`は直近のconfig読込み (起動時と`reload-config`) のissueを`configIssues`として持つ。`count`がissueの総数、`lines`が最初の20行で、各lineは`line N, [section]: message`の形 (file順)。

## 設定キー

キーと、そのキーが書くフィールドを製品コードのどのファイルが読むか。`*`はsection全体を受理するentry、`(なし)`は代入先のfieldを持たないentry。`plugin.<name>`の行はそのpluginが`PluginSettings` cursorで読むkeyで、fieldはplugin内の設定型のproperty。読むファイル名は`python3 tools/readme-tables.py --list KEY --config DIR`で出る。

sectionは、root (最初のheaderの前) と、coreの`[layout]` `[animation]` `[overview]` `[capture]` `[border]` `[border.corner-radius-overrides]` `[panel]` `[panel.app.<name>]` `[zen]`、それに`[binds]`とpluginの`[plugin.<name>]`。

parseは寛容である。悪い行 (parseできない行、coreのsectionの未知のkey、型に合わない値、誤った名前のsection、範囲外の値) はそのkeyだけをdefaultに戻し、`line N, [section]: ...`のissueを1つ出し、残りは適用される。他のsectionにだけ知られたkeyは`the key belongs to [overview]`と案内する。`[bar]`はどのpluginのsectionでもないため、残っていると`section [bar] belongs to no installed plugin`をdaemonとbarの両方が出す。daemonは起動時と`reload-config`時に各issueを一度だけstderr (`daemon.log`) とtraceに書き、`status`の`configIssues`に載せる。

`[plugin.<name>]`はcoreはstoreするだけで判定しない。読むのはそのpluginだけで、型が合わない値とplugin独自の規則に反する値はそのkeyだけがpluginのdefaultに戻り、pluginが一度も読まないkeyは`key `x` was not read`として同じく`configIssues`に載る。`[plugin.caps-overlay]`の`enabled`、`bundle-identifier`、`launch-argument`を読むのは`CapsOverlaySettings`である。

`[binds]`は`chord = command`の行を並べる。chordは`cmd`、`ctrl`、`opt`、`shift`を`+`でつないでから1つのkey名へ (修飾子なしでもよい。key名は[「入力」](#入力)の既定の表の下に挙げる)。commandはcoreのcommand名かinstall済みpluginの`<plugin>:<verb>`とその引数で、値はquotedでもbareでもよい。`none`はそのchordの割り当てを消す。`[binds]`がなければ既定がすべて残る。lookupはuserのbinding、pluginのchord、既定の順で、userが`none`を書いたchordは何も起こらない。parseできないchord、installしていないcommand、同じchordの2行目 (後の行が勝つ) は`line N, [binds]: ...`のissueになる。前の2つはその行が捨てられ、そのchordには既定が適用される。

```toml
[binds]
"cmd+shift+h" = "move left"
cmd+q = none
caps-lock = "caps-overlay:toggle"
code:76 = "zen toggle"
```

pluginの設定は`[plugin.<名前>]`に置く。名前はpluginの公開名 (commandのprefixと同じ)。pluginは自分のsectionをcursor越しに読み、読まなかったkeyは`key foo was not read`として報告される。installされていないpluginのsection (`[plugin.<名前>.<group>]`を含む) は`section [...] belongs to no installed plugin`として一度だけ報告される。

<!-- config-keys -->
| キー | フィールド | 読む製品ファイル数 |
|---|---|---|
| `animation.duration-ms` | `animationDurationMs` | 5 |
| `border.active-angle` | `border.activeAngle` | 1 |
| `border.active-color` | `border.activeColor` | 2 |
| `border.active-color-secondary` | `border.activeColorSecondary` | 1 |
| `border.corner-radius` | `border.cornerRadius` | 1 |
| `border.corner-radius-overrides*` | `border.cornerRadiusOverrides` | 1 |
| `border.glow-color` | `border.activeGlowColor` | 1 |
| `border.glow-radius` | `border.activeGlowRadius` | 1 |
| `border.inactive-color` | `border.inactiveColor` | 1 |
| `border.size` | `border.size` | 2 |
| `capture.frame-interval-ms` | `captureFrameIntervalMs` | 1 |
| `capture.idle-frame-interval-ms` | `captureIdleFrameIntervalMs` | 1 |
| `layout.inner-gap` | `innerGap` | 7 |
| `layout.outer-gap` | `outerGap` | 7 |
| `overview.maximum-scale` | `overviewMaximumScale` | 2 |
| `overview.sidebar-background` | `overviewSidebarBackground` | 1 |
| `panel.width` | `panel.width` | 2 |
| `panel.width-fraction` | `panel.widthFraction` | 1 |
| `plugin.agent-monitor.remote-hosts` | `AgentMonitorSettings.remoteHosts` | 1 |
| `plugin.caps-overlay.bundle-identifier` | `CapsOverlaySettings.bundleIdentifier` | 1 |
| `plugin.caps-overlay.enabled` | `CapsOverlaySettings.enabled` | 1 |
| `plugin.caps-overlay.launch-argument` | `CapsOverlaySettings.launchArgument` | 1 |
| `plugin.launcher.double-tap-argument` | `Tap.argument` | 1 |
| `plugin.launcher.double-tap-bundle-identifier` | `Tap.bundleIdentifier` | 1 |
| `plugin.launcher.double-tap-no-match-argument` | `Tap.noMatchArgument` | 1 |
| `plugin.launcher.triple-tap-argument` | `Tap.argument` | 1 |
| `plugin.launcher.triple-tap-bundle-identifier` | `Tap.bundleIdentifier` | 1 |
| `plugin.launcher.triple-tap-no-match-argument` | `Tap.noMatchArgument` | 1 |
| `plugin.wallpaper.directory` | `WallpaperSettings.directory` | 1 |
| `zen.width-fraction` | `zen.widthFraction` | 1 |
| `visible-columns` | `visibleColumns` | 2 |
<!-- /config-keys -->

`animation.duration-ms = 0` (default) でAeroSpaceと同じ完全な即時切替になる。

`overview.sidebar-background`はoverviewのdisplay列の背景色で、既定は`#141414`。値は`#rrggbb`か`#rrggbbaa`で、読めない値はdefaultに戻してissueを記録する。

### nixの`settings`引数

`settings`は次の3つの部分からなる。他のtop-levelの属性は評価の時点に`The option `<name>' does not exist`として落ちる。

- `core` — このrepositoryのkey。sectionは`core.<section>.<key>`で、root sectionのkeyは`core`の直下に置く (`core.visible-columns`)。dotを含むsectionは引用符で書く (`core."border.corner-radius-overrides".<name>`)。`[panel.app.<n>]`は`core.panel.apps`で、属性集合のlistを並び順に`[panel.app.1]`、`[panel.app.2]`へ書き、そのkeyをsectionの下に置く。
- `binds` — chord textからcommand textへの属性集合。`[binds]`へ`"chord" = "command"`の行として書く。
- `plugin` — plugin名から、そのpluginのkeyの属性集合。`[plugin.<name>]`へ書く。このrepositoryのpluginのkeyはschemaが検証する。それ以外の名前 (repositoryの外のplugin) のsectionは属性集合であればそのままrenderし、そのpluginをinstallしていなければdaemonが起動時に`section [plugin.<name>] belongs to no installed plugin`として報じる。

値は`Config.parse`が受理する形で書く。booleanは`true`/`false`、整数と小数はnixが出力する文字列 (このnixでは小数は小数点以下6桁)、文字列とpathは`"`で囲んで`\`と`"`をescape、listはquoted stringの並び (`["a", "b"]`)。TOMLのbare keyに書けないkey名とchord (`cmd+shift+h`、`com.apple.Safari`) は引用符で囲む。sectionとkeyはnixが属性を列挙する順に書かれ、rendererはsortしない (root sectionが先、次に`core`、`binds`、`plugin`の順)。`panel.apps`の要素だけはlistの並び順のまま。

`toConfigText`は`settings`をrenderの前に、生成されたmodule `pkgs/mac-overflow-overview-settings.nix`に対して評価する。moduleは`tools/nix-settings.py --write`が`Config.swift`のキー表と`plugins/`の`PluginSettings` accessor呼び出しから作る。読み方は上の設定キーの表と同じ (`tools/config-usage.py`) なので、keyごとに1つのoptionが立ち、その型とdefaultが乗る。`core`はsubmoduleで、root sectionのkeyとsectionがそのままoption、`layout`、`overview`、`panel`のようなsectionはそれぞれsubmodule、`core.panel.apps`は`[panel.app.<n>]`のkeyを持つsubmoduleのlist、`border.corner-radius-overrides`のような任意のkeyを取るsectionは`attrsOf`である。`binds`は`attrsOf str`。`plugin`はsubmoduleで、このrepositoryのplugin名 (`caps-overlay`、`dns`、`wallpaper`。`tools/layout.py`がmodule名から導く) はそのpluginのkeyのsubmodule、設定を読まないpluginは空のsubmodule、それ以外の名前は`attrsOf anything`である。型はキー表のparse関数から決まる。整数keyは`types.ints.<範囲>`、小数keyは`types.number` (整数も受理する。`Config.doubleValue`が`6`を読むから)、文字列keyは`str`またはpath、文字列のlistは`listOf str`。範囲は`validate`の`atLeast`、`inside`、`!(a...b).contains`の3つの形から読み、読めたものだけが型に乗る (`visible-columns`は`ints.between 2 4`、`panel.width`は`numbers.between 160 4096`、`layout.inner-gap`は`numbers.nonnegative`)。各optionはdefaultを持ち、`(import ./pkgs/mac-overflow-overview-settings.nix { inherit lib; }).config`が全部のdefaultを返す。`toConfigText`は評価で得た`config`ではなく`settings`をrenderするので、fileにはoperatorが書いたkeyだけが乗り、残りはdaemonのdefaultのままである。評価は書かれた全optionの値をforceするので、buildの前に落ちる。未知のkey (`core.visible-column = 3`) は`The option `core.visible-column' does not exist`、型の違う値 (`core.visible-columns = "x"`) は`A definition for option `core.visible-columns' is not of type `integer between 2 and 4 (both inclusive)'`、範囲外の値も同じ形で、いずれもkeyのpath付きである。`core.layout = 3`のようなsectionへの誤った値も`A definition for option `core.layout' is not of type `submodule'`として落ちる。renderer自身の検証はその後の番兵で、`attrsOf anything`に任された外部のpluginのsectionの値の形だけを担う (`settings.plugin.tabs is an integer; the settings of a plugin are an attribute set of keys`)。

wrapperは`--config`を毎回のcommand lineの先頭に置く。`daemon`と`bar`は渡されたpathを読み (`reload-config`も同じpathを読み直す)、`--self-test`とone-shot command (`status`など) は受け取って無視する。変更した設定は次のdaemonの起動から効く。動き続けるdaemonは起動した時のstore generationのpathを読み続けるので、切り替えは再起動である。`~/.config/mac-overflow-overview/config.toml`は開発用と、`--config`なしで手でbinaryを動かすときだけのpathである。

`python3 tools/config-render-check.py`は`tests/nix-config-fixture.nix`の`settings`を`nix-instantiate --eval --strict --json`でrenderし、`SelfTestConfigRender.swift`のliteral (self-testが`Config.parse`で読み、値を1つずつ確かめる) と突き合わせる。違えばdiffを出してexit 1、`--write`がliteralを書き直す。その後でfixtureの`refused` (未知のkey 1つと型の違う値 1つ) をそれぞれ評価し、2つともkeyのpathを含む評価errorで落ちたときだけexit 0になる。これがschemaの証明である。derivationの中に`nix-instantiate`はないので、これはlocal gateであり`checkPhase`には入らない。

## 入力

HyprlandのSuperをmacOSのCommandへ写し、plugin操作のchordを同一にする。OptionはHyprlandのAltに対応する。

| 操作 | macOS / Hyprland対応chord |
|---|---|
| focus | Command+H/J/K/L、Command+矢印 |
| windowを閉じる | Command+Q (Hyprland `mod+Q`相当: アプリ全体の終了ではなくfocused windowのみ閉じる) |
| window移動 | Command+Shift+H/J/K/L、Command+Shift+矢印 |
| window移動 (home row) | 英数長押し+Q/W/E/R (左/上/下/右 — autorepeat対応で押しっぱなし・連続入力で連続移動) |
| 横pan (home row) | 英数長押し+A (左)/F (右) |
| workspace前後 (home row) | 英数長押し+S (上/前)/D (下/次) — 左上下右対応 |
| workspace前後 | Option+左右矢印 |
| windowをworkspace前後へ移動してfollow | Option+Shift+左右矢印 |
| workspace 1..10 | Command+数字、Option+数字 (`0`は10) |
| workspace 1..10へwindow移動 | Command+Control+数字、Option+Control+数字 |
| maximize | Option+F (Hyprland `ALT + F`、`fullscreen` mode 1) |
| overview | Command+Tab |
| 表示column数 | Command+Option+2/3/4 |
| 横pan | Option+wheel / Option+2本指scroll (axis 2優先) |
| workspace click移動 | Option+左/右click (Shiftでwindow移動+follow) |
| overview内card移動 | overview表示中のwheel / 2本指scroll (上下) |
| caps overlay | Caps Lockでtoggle。表示=中央配置+全tile退避+activate、非表示=退避解除+corner parking (通常windowはそのまま・退避/復帰は即時切替)。OS caps機能は完全停止 (大文字入力なし・LED不点灯)。Caps Lockは`caps-overlay` pluginが登録するchordで、pluginをinstallしていなければCaps Lockは素通りする |

Option tapはcoreが数えて、そのcountを登録したpluginへchordと同じように渡す。Optionを0.3秒以内押して離すのが1 tapで、2回目は3回目のhandlerがあれば0.3秒待ち、なければ即座に発火する。長押しとOptionを使ったchordはそのtapを捨てる。pluginをinstallしていなければOption tapは何も起きない (`add(optionTap:)`)。

key chordの既定はdataである。`Sources/OverflowKit/Engine/KeyBindings.swift`の`KeyBindings.default`が1行に1つのchordを持つ。次の表はそこから生成する (`python3 tools/readme-tables.py --write`。`--check`が表を`KeyBindings.default`と、self-testがそのtableと等しいと確かめた67行のfixtureと照合する)。

<!-- default-bindings -->
| chord | command |
|---|---|
| `cmd+h` | `focus left` |
| `cmd+l` | `focus right` |
| `cmd+k` | `focus up` |
| `cmd+j` | `focus down` |
| `cmd+left` | `focus left` |
| `cmd+right` | `focus right` |
| `cmd+up` | `focus up` |
| `cmd+down` | `focus down` |
| `cmd+shift+h` | `move left` |
| `cmd+shift+l` | `move right` |
| `cmd+shift+k` | `move up` |
| `cmd+shift+j` | `move down` |
| `cmd+shift+left` | `move left` |
| `cmd+shift+right` | `move right` |
| `cmd+shift+up` | `move up` |
| `cmd+shift+down` | `move down` |
| `opt+left` | `workspace prev` |
| `opt+right` | `workspace next` |
| `opt+shift+left` | `move-node-to-workspace prev --follow` |
| `opt+shift+right` | `move-node-to-workspace next --follow` |
| `cmd+tab` | `overview toggle` |
| `cmd+q` | `close` |
| `opt+f` | `fullscreen toggle` |
| `opt+z` | `zen toggle` |
| `cmd+1` | `workspace 1` |
| `opt+1` | `workspace 1` |
| `cmd+2` | `workspace 2` |
| `opt+2` | `workspace 2` |
| `cmd+3` | `workspace 3` |
| `opt+3` | `workspace 3` |
| `cmd+4` | `workspace 4` |
| `opt+4` | `workspace 4` |
| `cmd+5` | `workspace 5` |
| `opt+5` | `workspace 5` |
| `cmd+6` | `workspace 6` |
| `opt+6` | `workspace 6` |
| `cmd+7` | `workspace 7` |
| `opt+7` | `workspace 7` |
| `cmd+8` | `workspace 8` |
| `opt+8` | `workspace 8` |
| `cmd+9` | `workspace 9` |
| `opt+9` | `workspace 9` |
| `cmd+0` | `workspace 10` |
| `opt+0` | `workspace 10` |
| `cmd+ctrl+1` | `move-node-to-workspace 1` |
| `ctrl+opt+1` | `move-node-to-workspace 1` |
| `cmd+ctrl+2` | `move-node-to-workspace 2` |
| `ctrl+opt+2` | `move-node-to-workspace 2` |
| `cmd+ctrl+3` | `move-node-to-workspace 3` |
| `ctrl+opt+3` | `move-node-to-workspace 3` |
| `cmd+ctrl+4` | `move-node-to-workspace 4` |
| `ctrl+opt+4` | `move-node-to-workspace 4` |
| `cmd+ctrl+5` | `move-node-to-workspace 5` |
| `ctrl+opt+5` | `move-node-to-workspace 5` |
| `cmd+ctrl+6` | `move-node-to-workspace 6` |
| `ctrl+opt+6` | `move-node-to-workspace 6` |
| `cmd+ctrl+7` | `move-node-to-workspace 7` |
| `ctrl+opt+7` | `move-node-to-workspace 7` |
| `cmd+ctrl+8` | `move-node-to-workspace 8` |
| `ctrl+opt+8` | `move-node-to-workspace 8` |
| `cmd+ctrl+9` | `move-node-to-workspace 9` |
| `ctrl+opt+9` | `move-node-to-workspace 9` |
| `cmd+ctrl+0` | `move-node-to-workspace 10` |
| `ctrl+opt+0` | `move-node-to-workspace 10` |
| `cmd+opt+2` | `columns 2` |
| `cmd+opt+3` | `columns 3` |
| `cmd+opt+4` | `columns 4` |

キー名: `a`, `b`, `c`, `d`, `e`, `f`, `g`, `h`, `i`, `j`, `k`, `l`, `m`, `n`, `o`, `p`, `q`, `r`, `s`, `t`, `u`, `v`, `w`, `x`, `y`, `z`, `0`, `1`, `2`, `3`, `4`, `5`, `6`, `7`, `8`, `9`, `space`, `tab`, `return`, `delete`, `escape`, `help`, `home`, `end`, `page-up`, `page-down`, `forward-delete`, `left`, `right`, `up`, `down`, `f1`, `f2`, `f3`, `f4`, `f5`, `f6`, `f7`, `f8`, `f9`, `f10`, `f11`, `f12`, `f13`, `f14`, `f15`, `f16`, `f17`, `f18`, `f19`, `f20`, `grave`, `minus`, `equal`, `left-bracket`, `right-bracket`, `backslash`, `semicolon`, `quote`, `comma`, `period`, `slash`, `caps-lock`、それ以外のkey codeは`code:<n>`。
<!-- /default-bindings -->

`[binds]` sectionでどのchordでも差し替えられる (「設定キー」参照)。

## Status bar (`bar`コマンド)

same binaryの`mac-overflow-overview bar` processがstatus barを描く (daemonと別processなのでcrash影響がlayoutと分離する)。

- **表示**: 背景は無色透明 (`BarBackground.backgroundAlpha`は0) で、各displayの上端にstripを置く。高さは実測のnative menu bar (WindowServer layer 24 = 57pt) に一致させる。native menu barを持たないdisplay (BetterDisplayの仮想screen等) は`visibleFrame`の上端insetが0のままbarだけ被さるため、`MonitorInfo.barTopReservation`がwork area上端に不足分を予約する (24ptのscaled menu barなら33pt。insetがbar高以上なら予約なし)。中央slot (`.center`) は`bar-clock` pluginのclockで、全displayのstrip中央、書式`%Y/%m/%d %H:%M:%S`、秒粒度で毎秒再描画する。card列 (Pi/Codexの稼働状況、`AgentMonitor/AgentMonitor.swift`) はsession単位で、piはlive pidごと、codexはfresh rolloutごとに1枚ずつ、各cardは自身のWORKING/IDLEと識別label (session cwdのbasename) を持つ。card列はメニュー項目が描かれない中央予約帯 (notch画面はnotch左端、それ以外は中央slot) の手前に右揃えで置き、右端は中央slotの左端から8pt内側 (`BarGeometry.leadingFrames`)。bar processはdaemonに依存しない。window levelはmainMenu (24) で、menu類 (popUpMenu=101) よりは下。
- **click**: 中央slotをclickするとpopupをtoggleする。popupは44ptのtitle stripと、左の`.body` column・右の`.heading`/`.section` columnを持ち、`.body`と`.section`の両方が空のときは開かない (`BarGeometry.popupColumns`)。title stripは`.body` itemの`popupTitle`、なければ`.heading`・`.section` itemの順で最初の`popupTitle`を描き、どれも返さなければ線だけを描く (`PopupView.title`)。既定のplugin順では`BarClock`の`.body` itemがカレンダー (月送り‹ ›、「今日」、日曜始まりグリッド、本日丸付き)、右のcard列はcontroller cardがDNS cardの上に立ち、`plugins`で順をpinするとその指定順になる。hoverでは開かない。popupはpopup外をclickするまで開いたまま (outside click dismiss)。DNS cardは`networksetup -setdnsservers`でCloudflare/Google/DHCPを切り替え、set後にgetで読み戻した実際の状態を表示する。card右端の実測latencyはpopupを開くたびに`dig`で測る (min of 2、cache付き。詳細は`Dns/BarDns.swift`)。
- **data源**: clockとカレンダーのhero clockは`bar-clock` pluginの秒境界timerで塗り直す。agent monitorはlifecycle報告とsession file検出の多層構成で、cardはsession単位 (`AgentMonitor/AgentMonitor.swift`)。
  1. lifecycle報告: `~/.pi/agent/extensions/`へ置くpi拡張 (`AgentMonitor` pluginの`integrations/pi-agent-state.ts`。installされたbinaryでは`share/mac-overflow-overview/AgentMonitor/integrations/pi-agent-state.ts`、checkoutでは`plugins/AgentMonitor/integrations/pi-agent-state.ts`) がlifecycle eventごとに`~/.local/state/mac-overflow-overview/agents/<pid>.json`へworking/idleとcwdを報告する。報告がある間はbarはそれだけを信じる。pi cardはlive pidごとに1枚。
  2. session file末尾検出: 拡張install前に起動したpi (reportのないpid) はlibprocでcwdを取り、そのcwdの最新session fileの末尾から判定する。turn開始eventを外部hookに露出しないcodex (`notify`は`agent-turn-complete`のみ) はfresh rolloutごとに1枚で、末尾エントリから判定する (working表示はmtime鮮度3分、card存続は同10分)。

  起動プロセス発見・recordの生存確認・crash残留record掃除は`ps -axo pid=,command=`の15s周期走査である。DNS状態は`networksetup -getdnsservers`で読む。
- **remote agent session**: `[plugin.agent-monitor] remote-hosts` (config.toml。nixのplugin設定が生成する) に列挙したSSH先でも、同じ拡張 (`homeConfigurations.remote`が配置) がrecordを書く。barはhostごとに常時ssh接続を張り、remote側の1s変化検出loop (liveness判定はremote側の`kill -0`、globは使わない) が`---`終端frameでstreamするrecordを着信即座にcardへ反映する (~1s。localの15s scanと同等)。接続断はexponential backoffで再接続し、最終frameは90s保持する。`[bar]` sectionはどのpluginにも属さないため、残っていると`section [bar] belongs to no installed plugin`を出す。
- 出力一致契約 (書式・glyph codepoint・色alpha) はself-test (`SelfTestBar.swift`) が値そのままで固定する。

## 構成

`Sources/OverflowKit/`は機能ごとのfolderに分かれる (`Engine/`、`Model/`、`Windows/`、`Spaces/`、`UI/`、`Bar/`、`Slide/`、`Persistence/`、`Support/`、`Daemon/`、`Contract/`)。self-testは`Sources/OverflowSelfTests/`、CLIは`Sources/CLI/`に置く。pluginは`plugins/`の下のfolder (`AgentMonitor/`、`BarClock/`、`CapsOverlay/`、`ControllerMode/`、`Dns/`、`Launcher/`、`Wallpaper/`) に分かれ、nixの`plugins`引数がbuild時に選ぶ (repositoryの外のpluginはnix buildが`external/<Name>/`へcopyする。以下の表はこのrepositoryのfileだけを挙げる)。以下の表のpathは`<unit名>/<unit内の相対path>`である。

<!-- sources-counts -->
| ディレクトリ | 層 | ファイル数 |
|---|---|---|
| `Model/` | 1 | 7 |
| `Support/` | 2 | 10 |
| `Spaces/` | 3 | 7 |
| `Persistence/` | 4 | 2 |
| `Slide/` | 4 | 2 |
| `Windows/` | 4 | 4 |
| `Contract/` | 5 | 6 |
| `Bar/` | 6 | 2 |
| `Engine/` | 7 | 39 |
| `UI/` | 8 | 6 |
| `Daemon/` | 9 | 4 |
| `OverflowSelfTests/` | 9 | 51 |
| `AgentMonitor/` | 10 | 7 |
| `BarClock/` | 10 | 6 |
| `CapsOverlay/` | 10 | 5 |
| `ControllerMode/` | 10 | 4 |
| `Dns/` | 10 | 6 |
| `Launcher/` | 10 | 4 |
| `Wallpaper/` | 10 | 4 |
| `CLI/` | 11 | 2 |
| `tests/` | - | 1 |
<!-- /sources-counts -->

moduleはcoreの`OverflowKit`と`OverflowSelfTests`、およびpluginごとの1つ。`Package.swift`は`plugins/`を走査してpluginのtargetを作る。`OverflowSelfTests`は`@testable import OverflowKit`により`OverflowKit`の内部に触れる。`CLI/`はexecutableで両方と選択されたpluginに依存する。nix buildは選択されたpluginだけを`swiftc`でcompileして1本のbinaryにlinkする。`@testable`のために`OverflowKit`は`-enable-testing`でcompileする (`Package.swift`の`unsafeFlags`)。pluginはflagなしで、nix buildでは`modules/api` (`OverflowKit`と`OverflowSelfTests`のmodule) だけに対してcompileするので、kitのinternalな宣言はpluginから見えない。

| ファイル | 役割 |
|---|---|
| `Model/Geometry.swift` | `Point`/`Box`基本型とcanonical述語 (`overlaps`/`clamped(into:)`/`visibleWithinWidth`/`insetBy`) |
| `Model/Model.swift` | C++ `Model` の正確なSwift移植。column構造、挿入規則、geometry、viewport |
| `Model/Audit.swift` | 不変条件の語彙 (`Invariant`/`AuditFinding`/`WorkspaceAddress`)、policy-freeな`layoutShape`と`groupRangeFits`、`WorkspaceState.audit` |
| `Model/OverviewModel.swift` | C++ `OverviewModel` の移植。workspace cardと遷移の幾何 |
| `Model/Bezier.swift` | hyprutils `CBezierCurve` の移植。`default`制御点 (0.0,0.75),(0.15,1.0) |
| `Model/MonitorInfo.swift` | monitorのid (`MonitorId`)・UUID・workArea/frame (`Box`)・backingScaleと、`NSScreen`からの一覧 (`MonitorInfo.all()`)、displayの同一性、barの高さ (`barHeight` 57) |
| `Model/Presence.swift` | presenceの判定器: listingのmass vanishを3回まで保留する`PresencePolicy.verdict` (catalogとrowが共有する唯一の規則) |
| `Engine/LayoutPublication.swift` | C++ `LayoutPublicationCoordinator` の移植。animated layout publicationのgeneration管理 (commit 33b384a相当) |
| `Support/Config.swift` | 寛容なTOML parser: coreのkey table (`key("section", "key", \Config.field, parse)` の1行1key) と検証。`inner-gap`/`outer-gap`=Hyprland gaps、`[border]`=border_size/col.active_border/col.inactive_border。悪い行はそのkeyだけをdefaultに戻してissueにする |
| `Support/SettingsDocument.swift` / `Support/PluginSettings.swift` | parse結果の`ConfigIssue`/`ConfigLoad`/`ConfigIssueReport` (行とsection付きのissue、誰もclaimしないsectionの報告、status用の20行要約) と、pluginが自分の`plugin.<name>` sectionを読むcursor (`PluginSettings`: bool/int/double/string/stringArray、未読key、plugin自身の`fail`) |
| `Support/OverviewAppearance.swift` | overview描画のpure層: 表示可否の判定、backdropの不透明度、枠の幅と角丸、`#rrggbb`の色、枠の描画 (`CGContext`) |
| `Support/InteractionLatencyPolicy.swift` | 100ms budgetのcanonical分解 (input/animation/AX/probe/retry/検証ラダー/reassert/proxy期限) |
| `Windows/AXKernel.swift` | window列挙・識別(`_AXUIElementGetWindow`とSkyLight角丸queryがprivate)・採用分類 (`classifyCreated`単一分類器)、per-PID AX lane、focus |
| `Windows/WindowCatalog.swift` | window scanの台帳: 既知frameの差分・layout surface intake・floatingの主張 (ownerごとに記録し、`floatingWindowIDs`はそのunion) ・scan generation |
| `Engine/FrameApplier.swift` | per-PID latest-target ownership、request identityによるcontext取消 (queued write/retry/probe/遅延result)、独立retry timer、bounded frame publication、verified publication (着地probe・制約受容)、shutdown flush。書込順序は駐機windowはresize-first (不可視なうちにsize更新)、dock panel (右端anchored) は右方向移動時position-first (中間状態が常に右端に張り付く) |
| `Windows/WindowObserver.swift` | AXObserver (作成/破棄/移動/リサイズ/focus)、echo除去、destroyのprobe-first検証 (単一window生存probe ladder)、`NSWorkspace`起動watch (新規appのcreated通知取りこぼし防止)、created通知elementの即時分類 (新規window採用のhot path)、app-level登録の通知種別毎commitと指数backoff |
| `Spaces/WorkspaceStore.swift` | 可視monitor×workspaceのcanonical membership、display contextのsnapshot/install、欠番skipの前後移動、monitor再構成。point lookupとoperation-local assignment導出 |
| `Spaces/WorkspaceAudit.swift` | workspaceのclass層の不変条件 (floating/focus/maximize/zen/floating frame) と`WorkspaceState.audit`のtagging |
| `Spaces/WorkspaceStoreAudit.swift` | monitor×workspaceのshape・id一意性・active index・workspace windowの一意所有 |
| `Persistence/StatePersistence.swift` | model全体のsnapshot (state.json) 保存・復元。rebuild・crash後のworkspace構造維持 |
| `Persistence/StatePersistenceMigration.swift` | 旧snapshot (v1–v3のmonitor/workspace形) を現行`Snapshot`へdecodeする移行 |
| `Engine/Parker.swift` | AeroSpace式corner駐機 (所属monitor単位、~1px覗き許容。駐機cornerは`Contract/Parking.swift`の`ParkCorner`が選ぶ) と駐機monitor帰属判定。`Parker`はinternal |
| `Engine/Animator.swift` | CADisplayLink bezier補間 (duration 0なら即時適用)、書込み失敗でfloating降格。animationはpublication generationを携帯する |
| `Slide/WorkspaceSlideProxy.swift` | workspace切替のsnapshot proxyアニメーション (単一CA layer treeで全windowを同時移動)。panel再利用・prewarm・並列capture・連続切替の即時着地 (`finishNow`)。coverは`Engine.slideCoverRegion` (開いているside panel dockの外側で終わる) |
| `Windows/Capture.swift` | overview表示中だけwindowごとのSCStream (`desktopIndependentWindow`)を所有し、閉じたら全stream停止 |
| `UI/Overlay.swift` | monitorごとのNSPanel overview、選択・drag・keyboard・drag配置予覧 (card列は実在workspaceのみ)、Hyprlandと同じwindow枠 (active gradient/inactive、スケール追従)。panelはclose後も破棄せず再利用し、起動時に不可視prewarm — 新規panelのfirst compositeはmainを80-160ms塞ぐため ([設計の「遅延」](docs/design.md#動き)参照) |
| `UI/ActiveBorder.swift` | 通常tiling中のfocused window枠 (Hyprland `col.active_border`相当): click-through panelが実際のframeを追跡しactive gradientのringを重ねる。角丸解決 (per-app override > window server実測 > default) とglow haloもここ。side panel最大化中はringを隠す (最大化panelがtiling全体を覆うため) |
| `Engine/CornerRadiusMeasure.swift` | `measure-corners`: 管理windowの角丸実測 (1回だけのSCScreenshotManager capture + alpha角の四半円フィット)。macOS 26+のserver実測値の検証と古いmacOSでの実測用 |
| `Engine/Engine.swift` | model単一所有者のコア。宣言・起動/設定・レイアウト解決。以下のextensionは同じownerのImplementationであり、別model authorityではない |
| `Engine/EngineAudit.swift` | engine全体の不変条件 (workspace群・focus/pinned/panel/archived/panel decisionのcross-collection) |
| `Engine/EngineSpace.swift` | (display, native Space) ごとのworkspace群を退避・復元。focus markerから所有権を分離し、変更displayだけをinstall。可視性/destination gate・foreign prune |
| `Engine/SuspendedDisplays.swift` | publication停止中のdisplay集合。停止理由 (確認待ち・非user Space・不明topology) を値として持ち、保存可否は不明topologyの有無で判定 |
| `Engine/EngineContextWork.swift` | display context lifetime、遅延処理のgeneration、display-local pan burst state、queued AX/gesture/intent/publicationの選択的閉鎖 |
| `Engine/EngineDisplays.swift` | display UUIDを照合した対象限定の再構成、休眠context保持、runtime ID/geometry変更 |
| `Spaces/NativeSpaceTopology.swift` | managed display snapshotの読取専用SPIと完全なdisplay→Space projectionの検証。unknown/fullscreenはpublication停止 |
| `Spaces/NativeSpaceSession.swift` | 公開sysctl/libprocのboot UUID・WindowServer lifetime evidence。runtime Space IDのsession跨ぎ誤復元を拒否 |
| `Slide/WorkspaceSlide.swift` | displayごとのproxy panel/capture/completion lifetime |
| `Engine/EngineSlide.swift` | pan/workspace slideの計画 (`panSlidePlan`・`panEdgeFrame`・`parkedSide`) とcover着地、in-flight frameの追跡 |
| `Engine/EngineAdmission.swift` | 全intake入口が共有するvalidated destination planning。不可視/foreign/destination不一致をcommit前に拒否 |
| `Engine/EnginePublication.swift` | frame書込・animation completion・publication settle・parking。既知destinationで認可し、全graphのwindow別走査を避ける |
| `Engine/EngineMutation.swift` | publicationの拒否 (`PublicationRefusal`) をcommand結果 (`applied`/`unchanged`/`refusedSuspended`) へ写す |
| `Engine/EngineGestures.swift` | native drag/resizeのpreview・release geometry・drop indicator。origin/lifetimeはWindowChangeInterpreterが所有 |
| `Engine/DropIndicator.swift` | overviewのdrag配置で出すdrop位置の枠panel (BoxをAppKit座標へ反転して表示) |
| `Engine/EnginePersistence.swift` | state.json snapshotの保存・復元・handover (`StateWriter` latest-wins) |
| `Engine/EngineEvents.swift` | AX eventの受け付け・新規window採用・destroy確認 (window server生存probe) |
| `Engine/EngineFocus.swift` | engine起点focusのtarget解決/認可/model更新/intent enqueueを同期で集約。拒否はfocus不変。外部focus reportの承認・focused-page規則・方向focus |
| `Engine/EngineFocusSelection.swift` | model上の可視性、明示選択のscope、非同期focus観測のgeneration検証 |
| `Engine/EngineNavigation.swift` | workspace切替・pan・window移動・column密度 |
| `Engine/EngineMaximize.swift` | maximize (Hyprland `fullscreen` mode 1 core相当): `Workspace.maximized`フラグ、tiling area pin、focus lock、move no-op |
| `Engine/EngineNativeFullscreen.swift` | native fullscreenの検出 (`fullscreenShaped`・flag不一致)・probe・復帰。frameとmonitorから判定するpure層とengine操作 |
| `AgentMonitor/AgentMonitor.swift` | ローカルcoding agent monitor (lifecycle報告優先 + session file末尾検出fallback。cardはkindではなくsession単位) と`KittyJump` |
| `AgentMonitor/AgentCardsItem.swift` | barの`.leading` slotに置くagent card列 (`BarItem`)。visibleなsessionごとに178×46のcardを描き、`extent`はcard数、pressはcardのsession indexとして報告する |
| `AgentMonitor/AgentStyle.swift` | agent cardのfont (Hack Nerd Fontのtitle/detail/status) |
| `AgentMonitor/AgentMonitorSettings.swift` | plugin設定: `remote-hosts`を`PluginSettings` cursorから読む。空または空白を含むhostはdefaultに戻してissueを記録する |
| `AgentMonitor/EmbeddedBarAssets.swift` | `plugins/AgentMonitor/Assets/*.svg` (pi/codex) を`embed-svg.py`でbase64化したicon定数 |
| `CapsOverlay/CapsOverlay.swift` | caps overlay: Caps Lock toggle、中央配置、tile退避、workspace model外管理。`LayoutExtension`と`InputExtension`を単一所有し、engineの操作は`PluginHost`越しにだけ呼ぶ |
| `CapsOverlay/CapsOverlayRules.swift` | caps overlayのpure規則: capture要否、zen所有、key window選択のladder |
| `CapsOverlay/CapsOverlaySettings.swift` | caps overlay pluginの設定: `enabled`、`bundle-identifier`、`launch-argument`を`PluginSettings` cursorから読む (`CapsOverlaySettings`)。空のbundle identifierはdefaultに戻してissueを記録する |
| `Engine/EngineZen.swift` | zen mode: `Workspace.zen`フラグで対象windowを中央揃え領域 (panel予約なし) 中央·所定幅 (default 0.6) にpinし、他windowをcorner駐機に退けるpublication-only override。focus gate・pan退出・overview選択commitのzen swap・dockのz軸raise |
| `Engine/UIOutlets.swift` | EngineがUIに求める操作のprotocol (`OverviewPresenting`/`ActiveBorderPresenting`)。実装は`UI/`が持ち、EngineはUIの型名を書かない |
| `Contract/Plugin.swift` | pluginのprotocol (`OverflowPlugin`/`PluginCommandSpec`/`PluginContext`/`PluginHost`)。pluginから見える語彙で、public surfaceは`tools/plugin-api.tsv`に記録される |
| `Contract/Extension.swift` | 単一所有のextension点 (`LayoutExtension`/`InputExtension`) |
| `Contract/Parking.swift` | 駐機corner (`ParkCorner`) と、他ディスプレイのはみ出し帯と交差しない側の自動選択 |
| `Contract/Chord.swift` | chord (`Chord`: 修飾子集合とkey code) と`ChordModifiers` (`command`、`alternate`、`control`、`shift`。event flagsからの変換はこの4つのmaskだけを取る)。`PluginChordSpec`はpluginが登録するchord (key code、修飾子、request、`isEnabled`) |
| `Contract/BarItem.swift` | barの3つのslot (`BarSlot`: leading、heading、section) に置くitemのprotocol (`BarItem`: 幅または高さの`extent`とその変更通知、pressの受け取り、表示・非表示の通知) とpressの種類 (`BarPress`)。public surfaceは`tools/plugin-api.tsv`に記録される |
| `Contract/BarPlugin.swift` | barのpluginのprotocol (`BarPlugin`: `init(context:)`、`start`、`stop`、slotごとにitemを返す`makeItem(for:)`) とそのcontext (`BarContext`: `settings`だけ)。public surfaceは`tools/plugin-api.tsv`に記録される |
| `Engine/PluginHost.swift` | `PluginHostHandle` (pluginごとに1つ。`PluginHost`の操作を`Engine`へ転送し、floating windowの主張と解放だけはそのpluginの名前で出す) と`Engine`側の実装。pluginのengine操作はここを通る。commandの登録は`PluginCommands` (`<plugin>:<verb>`の規則と同じ名前の再登録を拒む)、chordの登録は`PluginChords`、Option tapの登録は`PluginTaps`で、`serving(_:_:)`で囲んだpluginの構築の間だけそのpluginのものになる |
| `Engine/PluginChords.swift` | pluginのchord registry (`PluginChords`)。既定のchordと、先に登録したpluginのあるchordは拒む (stderrに1行、ownerとcommandを並べる)。lookupは登録したchordと修飾子の完全一致で、`isEnabled`がfalseのchordは何も返さない |
| `Engine/PluginTaps.swift` | pluginのOption tap registry (`PluginTaps`)。tap countは2か3だけで、その外と先に登録したpluginのあるcountは拒む (stderrに1行、ownerとcount、先のownerはcommandも並べる)。`request(count:)`は未登録と`isEnabled`がfalseのcountに何も返さない |
| `Engine/KeyBindings.swift` | keymapのdata: key名 (`KeyNames`)、既定のchord表 (`KeyBindings.default`)、chord textのparseと表示、`[binds]`の解決 (`resolve`: userのtableと、落とした行のissue) |
| `Engine/EngineReconcile.swift` | 2秒reconcile・盲目guard・採用・drift-heal・画面再構築 |
| `Engine/EngineRecovery.swift` | 所有者のないtiled/floating recordの回収と、非active workspaceの駐機逸脱修復。既存layout・選択・所有者は保持 |
| `Spaces/SessionSight.swift` | session可用性の真理 (`CGSSessionScreenIsLocked` / `kCGSSessionOnConsoleKey`): 画面ロック・FUS中はAX盲目と断定し、model破壊 (除去・heal・書込失敗demotion) を禁止 |
| `Spaces/SpaceSight.swift` | native Space認識: `CGSGetActiveSpace` (dlsym解離・SIP無効化不要) によるactive Space読み取りと`SpaceTracker` (`activeSpaceDidChangeNotification`監視)。window所属はdaemon所有の刻印 (採用時にactive Space idをrecordへ付け、AX書込では所属不変)。`CGSCopySpacesForWindows`はmacOS 26で所属を返さない実測のため不使用。unknown membershipはforeignではない (単一context fallback) |
| `Engine/EngineOverview.swift` | overview橋渡し (drop plan共有)・status JSON |
| `Engine/EnginePanel.swift` | サイドパネルdock: 採用・開閉・予約 (`tilingArea`から幅を差引き)・rubber-band snap-back・workspace slide cover領域 (`slideCoverRegion` — slide proxyがdockを覆わない) |
| `UI/SidePanelButton.swift` | 画面端常駐のtoggle strip (borderless panel、clickで開閉)。右端=side panel dock、左端=壁紙picker |
| `UI/InputController.swift` | event tapの入力: Caps Lockの消費と補正再送 (`IOHIDSetModifierLockState`)、英数長押しのhome-row chord、gesture/click、wheelのworkspace移動。key chordは`KeyMap`に聞き、Option tapは`OptionTapWatch`で数えて、登録したpluginのrequestを`keyHandler`へ渡す |
| `UI/OptionTapWatch.swift` | Option tapのPUREな数え上げ (`OptionTapWatch`)。長押し (0.3秒超) とchord使用はそのtapを捨て、2回目は3回目のhandlerがあれば0.3秒待ち、なければ即座に2を返す。応答は`idle`・`wait`・`fire(count)` |
| `UI/KeyMap.swift` | key chordのlookup。userの`[binds]`、pluginのchord、既定の順で1回で引く (`KeyMap`) |
| `Support/WallpaperCache.swift` | desktop pictureの共用decode cache (slide proxyのcoverとoverview背景で同一fileを1枚だけ保持)。URL+mtime+単調boundキー、decodeはモニタ物理解像度上限のImageIO downsample ([設計の「メモリ」](docs/design.md#動き)参照) |
| `Wallpaper/WallpaperPanel.swift` | 左端の壁紙picker: daemon所有のoverlay NSPanel。`[plugin.wallpaper] directory`の画像list (thumbnailはImageIOでbackground decode)、clickで全desktopへ適用 (System Events経由のosascript)、現在の壁紙はactive gradient枠で強調、outside click・選択で閉じる |
| `Wallpaper/WallpaperSettings.swift` | wallpaper pluginの設定: `directory`を`PluginSettings` cursorから読む。絶対pathでも`~` pathでもなければpluginのdefault (無効) に戻してissueを記録 |
| `Engine/EnginePlacement.swift` | tiled/floating遷移・新規window挿入 (`insertWindow`/`applyInsertion`、pointer計画の共有入口) |
| `Engine/EngineWindowTransfer.swift` / `Engine/EngineCreatedPlacement.swift` | 可視画面間の明示的な配置、ポインター画面への新規配置、title/slide待機中のdisplay選択保持。背景admissionとは分離 |
| `Engine/FocusArbiter.swift` | engine発focusのintent管理・activation echo guard・ bounded再assert |
| `Engine/WindowChangeInterpreter.swift` | 外部move/resize分類 (drag/resize解釈)・`DeferredBatch` (入力バースト中の一括遅延) |
| `Support/Ipc.swift` | unix domain socket JSON lines (server + client) |
| `Support/SingleInstance.swift` | `primary.lock`のflockで単一instanceを保証し、保持者の実行fileを照合する |
| `Support/Trace.swift` | trace seam: `trace.enabled`と環境変数で有効化、8MB×3世代の回転、latencyのms整形 |
| `Support/Observers.swift` | pluginが購読するeventの型 (`Observers`/`ObserversOf<Value>`)。`add`はpublic、`send`はinternalで、main threadだけで使う |
| `Bar/BarGeometry.swift` | status barのPURE層: 中央slotとside columnのframe、popupの幅・高さ・列数、notch推定・badge形状。glyph/codepoint含めhelperとの一致契約はSelfTestが固定 |
| `Bar/StatusBar.swift` | status bar (`bar`): 画面ごとのtop strip NSPanel、pluginの`.center` item、5つのslot (`BarSlot`) のlayoutとpress配送 (`BarWatch`のpureな押下判定)、`.center`のpressで開くgeneric popup (badgeと、置いたitemの`popupTitle`を描くtitle strip、`.body`・`.heading`・`.section`の配置とpress配送、`columns > 0`のときだけ開く)、flock単一instance。bar halfを持つpluginを構築し、そのitemをplugin順にslotへ並べ、plugin順に`start`・逆順に`stop`する。内蔵パネル稼働中は内蔵のみ表示 (外部専用構成は全画面) |
| `CLI/main.swift` | `--config PATH`を先頭で受け取ってから`--self-test` / `daemon` / `bar` / CLIへ振る。SIGTERM復帰、flock単一instance。`Invocation`はinternalなので`@testable import OverflowKit`で触れる |
| `CLI/InstalledPlugins.swift` | `tools/plugin-list.py --emit-swift`が生成する合成根。buildが選んだpluginの公開名と、daemon half (`OverflowPlugin`) とbar half (`BarPlugin`) の型、pluginのself-test suiteを持つ |
| `Daemon/DaemonMain.swift` / `Daemon/Bench.swift` | `daemon` コマンドの合成根 (`DaemonMain` と `NSApplicationDelegate`) と開発用の `Bench` |
| `Daemon/App.swift` | CLIが呼ぶ入口 (`App.runDaemon`/`App.runBar`/`App.runBench`)。`runDaemon`と`runBar`はどちらも合成根のlistをそのまま受け取る。`DaemonMain`・`BarMain`・`Bench`はinternalで、`App`を名指せるのはCLIだけ |
| `Daemon/Invocation.swift` | 起動引数のparse (`Invocation.parse`)。先頭の2引数から`--config PATH`を取って残りをそのまま返し、`--config`は先頭でのみ読む (`PATH`がなければ拒む) |
| `OverflowSelfTests/SelfTest.swift` / `OverflowSelfTests/SelfTestModel.swift` / `OverflowSelfTests/SelfTestEngine.swift` | Hyprland版ctestの移植とmodel/engine core (column挿入・geometry・publication generation・float/workspace保持) |
| `OverflowSelfTests/SelfTestLifecycle.swift` / `OverflowSelfTests/SelfTestRestart.swift` / `OverflowSelfTests/SelfTestPlatform.swift` | engine入口のlifecycle回帰 (native Space往復・focus flip・gate)、再起動/Cmd+Q/close、platform分類 (wine loader除外・box unmap・画像) |
| `OverflowSelfTests/SelfTestDisplayHealth.swift` / `OverflowSelfTests/SelfTestDisplayIsolation.swift` / `OverflowSelfTests/SelfTestDisplayOverrides.swift` / `OverflowSelfTests/SelfTestDisplayRouting.swift` / `OverflowSelfTests/SelfTestDisplayTransfer.swift` | displayの分離・routing・override・transfer: 画面ごとのcontextを越えてfocus/publicationが干渉しないこと |
| `OverflowSelfTests/SelfTestSpace.swift` / `OverflowSelfTests/SelfTestSpaceRouting.swift` / `OverflowSelfTests/SelfTestSpaceTopology.swift` / `OverflowSelfTests/SelfTestSuspension.swift` | display contextのassignment/focus、native switchのepoch、managed snapshotの往復、suspended displayの応答 |
| `OverflowSelfTests/SelfTestLatency.swift` / `OverflowSelfTests/SelfTestBorder.swift` / `OverflowSelfTests/SelfTestDelivery.swift` / `OverflowSelfTests/SelfTestOpenReassert.swift` / `OverflowSelfTests/SelfTestRetry.swift` / `OverflowSelfTests/SelfTestRetrySize.swift` / `OverflowSelfTests/SelfTestTrace.swift` | 100ms budgetの検証ラダー (retry・border tick・delivery owed write)、openの0.6秒再適用、trace seam |
| `OverflowSelfTests/SelfTestNotifications.swift` | Appleの通知の受け持ちの回帰 (window通知の名前→event、app通知の登録と再試行、titleの読み直しのcoalesce、sleepとsessionによるscanの停止と再開、roleが`AXWindow`でない作成要素の分類) |
| `OverflowSelfTests/SelfTestAudit.swift` | 不変条件ごとのwitnessとreachability、合法なtransientのpositive test |
| `OverflowSelfTests/SelfTestGen.swift` | 決定的なsplitmix64乱数とseed付きop stream |
| `OverflowSelfTests/SelfTestProperty.swift` | modelのproperty suite (20 seed × 150 op)、greedy shrinker、`MOO_PROPERTY_SEED` replay |
| `OverflowSelfTests/SelfTestPropertyEngine.swift` | engineのproperty suite (`FixtureWorld`、6 seed × 60 op、pid帯とAX laneの返却) |
| `OverflowSelfTests/SelfTestRobustness.swift` | robustness系suiteのdispatcher (unitごとに1行を足す) |
| `OverflowSelfTests/SelfTestFaultsCatalog.swift` | catalogのfault injection: 部分listing・live windowの欠落・mass vanishのladder・H20の猶予 (windowList seam経由) |
| `OverflowSelfTests/SelfTestFaultsEngine.swift` | engineのfault-injection test (drag rollbackが他のwindowの移動を巻き戻さないこと、origin の復元、commit済み移動の非復元) |
| `OverflowSelfTests/SelfTestPanel.swift` / `OverflowSelfTests/SelfTestMaximize.swift` / `OverflowSelfTests/SelfTestZen.swift` / `OverflowSelfTests/SelfTestNativeFullscreen.swift` / `OverflowSelfTests/SelfTestBar.swift` / `OverflowSelfTests/SelfTestBarItem.swift` | panel dock、maximize/zen/native fullscreen、status bar、barの3 slot (`BarItem`) のlayoutとpress配送 |
| `OverflowSelfTests/SelfTestBarPlugin.swift` | bar pluginの契約 (plugin順の`start`と逆順の`stop`、slotごとのitemの並びとzero extent、barのconfig report、daemonのhalf分割) |
| `OverflowSelfTests/SelfTestCapsLock.swift` / `OverflowSelfTests/SelfTestOverlaySeam.swift` | Caps Lock chordの有無による消費判定と補正flag、layout/input extension越しのengine gate (overlay frame・newcomer・retreat・zen・release)、claimの単一所有、`parkFrame(windowSize:)`が同じ寸法のrecordと同じframeを返すこと |
| `OverflowSelfTests/SelfTestPluginCommands.swift` | pluginのcommand名前空間の規則 (`<plugin>:<verb>`、core名・他pluginのprefix・空や大文字のverbの拒否、同じ名前の再登録の拒否) と`Ipc.coreCommandNames`の両方向の固定 |
| `OverflowSelfTests/SelfTestKeyBindings.swift` | keymapのdata: 既定のchord表が67行のfixture (`DefaultChordFixture`。READMEの既定の表はここから照合する) と等しいこと、key名、chord text、`[binds]`の行の保持と解決 (quoted/bare、`none`、installしていないcommand、二重登録)、`KeyMap`のlookup順 |
| `OverflowSelfTests/SelfTestPluginChords.swift` | pluginのchord registry (登録・owner・disabled・修飾子の完全一致・既定のchordと重複の拒否とその行) と、`Engine.serving`の間だけ`add(chord:)`が受かること |
| `OverflowSelfTests/SelfTestOptionTap.swift` | pluginのOption tap registry (2と3の登録・disabled・未登録のcount・範囲外の拒否とその行・重複の拒否とその行・`Engine.serving`の間だけ`add(optionTap:)`が受かること) と、`OptionTapWatch`の規則 (2 tapの即時発火と0.3秒の待ち、3 tap、長押しとchordのreset) |
| `OverflowSelfTests/SelfTestFloatingClaims.swift` | floating windowの主張のgate: 2人のownerが1つのwindowを主張して両方が記録されること、片方の解放でもう片方が残ること、最後のownerの解放、主張していないownerの解放が何も変えないこと、`releaseOwnedWindow`で全ownerの主張が落ちること、ownerなしの主張の拒否とその1行、同じengineへの2つのhandleが各自の名前で主張し自分の名前でだけ解放すること、主張がhandleより長生きすること、scanと採用がunionを読むこと |
| `OverflowSelfTests/SelfTestConfigIssues.swift` / `OverflowSelfTests/SelfTestSettings.swift` | 寛容なparseのgate (悪い値・範囲・captureのcross pair・未知keyのhint・parseできない行・誤った名前のsection・legacy `[panel]` key・claimされないsection・fixture config) と`PluginSettings` cursor (fallback・malformed value・未読key・`fail`)、statusの`configIssues` |
| `OverflowSelfTests/SelfTestConfigRender.swift` | nixの`settings`からrenderした設定文 (`tools/config-render-check.py`が書くliteral) を`Config.parse`で読むgate (root key、section、dotted section、`panel.app.<n>`の並びとkey、plugin sectionのbooleanとquoted string、小数、list、`[binds]`の2つのchord、issueなし) と、`--config PATH`のparseのgate (先頭で読む、default path、`PATH`なしの拒否、先頭以外は通常の引数) |
| `OverflowSelfTests/SelfTestContract.swift` | `@testable`なしで`import OverflowKit`するself-test file。pluginと同じ視野で`Ipc.Request`のpublic initを確認する |
| `OverflowSelfTests/SelfTestPersistence.swift` / `OverflowSelfTests/SelfTestWallpaperCache.swift` | state.jsonのflushと版移行、共用wallpaper cache (bound計算・hit/再decode契約・実decode上限) |
| `OverflowSelfTests/SelfTestSuite.swift` | pluginのself-test suiteの型 (`SelfTestSuite`/`PluginSelfTests`)。`SelfTest.run(pluginSuites:)`はcoreのsuiteの後にpluginのsuiteを走らせる |
| `AgentMonitor/Plugin.swift` / `BarClock/Plugin.swift` / `CapsOverlay/Plugin.swift` / `ControllerMode/Plugin.swift` / `Dns/Plugin.swift` / `Launcher/Plugin.swift` / `Wallpaper/Plugin.swift` | pluginの入口。`AgentMonitor`はbar-only (`BarPlugin`) で`CodingAgentMonitor`とcard列を所有する。`ControllerMode`はbar-only (`BarPlugin`) でcompanionのlocal socket clientを所有し、popupの`.section` slotにcontroller card 1枚を返す (設定なし、popupが開いている間だけ1秒ごとに照会する)。`BarClock`はbar-only (`BarPlugin`) で1秒timerとstripのclock item・popupのcalendar bodyを所有する (設定なし、`.center`と`.body` slotにそれぞれ1つ返す)。`Dns`はbar-only (`BarPlugin`) でDNS切り替えとlatency実測を所有し、popupの`DNS`見出し (`.heading`) とprovider card 3枚 (`.section`) を返す (設定なし)。`CapsOverlay`は`CapsOverlayController`を所有し、layout/input extensionを1回だけclaimし、Caps Lock (key code 57) のchordを登録して`caps-overlay:toggle`と`caps-overlay:status`を宣言する。`Launcher`はOption tapの2回と3回を`PluginTapSpec` (count、request、`isEnabled`) で登録し、`launcher:double-tap`と`launcher:triple-tap`を宣言する。`Wallpaper`は壁紙picker (`WallpaperPanelController`) と左端stripを所有し、`wallpaper:toggle`、`wallpaper:on`、`wallpaper:off`を宣言する |
| `AgentMonitor/SelfTestAgentMonitor.swift` / `CapsOverlay/SelfTestCapsOverlay.swift` / `ControllerMode/SelfTestControllerMode.swift` / `Dns/SelfTestDns.swift` / `Launcher/SelfTestLauncher.swift` / `Wallpaper/SelfTestWallpaperPanel.swift` | pluginのself-test (agent cardのclick/dismissと設定、caps overlayのpure規則、controller cardのmode解析・slot・press、claimの単一所有、起動引数のsocket置換とno-match・not-found、設定をcursorから読む規則、壁紙pickerのframe・listing・scroll・hit test・apply script)。自由関数を`Feature.selfTests`に並べ、`InstalledPlugins`経由で走る |
| `BarClock/ClockItem.swift` | `bar-clock` pluginがstripの`.center` slotに置くclock (`BarItem`)。labelを自身のfontと色で中央に描き、`extent`はlabelのhit幅の2倍、notch深さをwindowのscreenから求め、自身のdirty rectだけを再描画する |
| `BarClock/CalendarItem.swift` | `bar-clock` pluginがpopupの`.body` slotに置くcalendar (`BarItem`)。hero clock・長い日付・月見出しと`‹`/`›`/`Today`・曜日行・今日丸付きのgridを描き、`extent`は456、pressは自身の月を1か月進退させTodayで今月へ戻す |
| `BarClock/ClockStyle.swift` | `bar-clock` pluginのstyle定数: font family・font size・text alpha・label gap・文字色と、calendar bodyの寸法 (title strip 44、hero 116、header 44、weekday 30、row 42、`extent` 456) |
| `BarClock/ClockFormat.swift` | `bar-clock` pluginのPURE層: clockの書式・カレンダーの月計算と、notch判定・slot幅・dirty rect・text上端inset |
| `BarClock/SelfTestClock.swift` | `bar-clock` pluginのself-test (clock書式、カレンダーの月計算、slotとnotchの幾何、fontと寸法の定数、slot、itemのextentと月送り) |
| `Dns/BarDns.swift` | `dns` pluginのDNS切り替え: `networksetup` get/setと`dig`/`scutil`によるlatency実測 (pure層はself-test固定) |
| `Dns/DnsHeadingItem.swift` | `dns` pluginがpopupのtitle stripに置く`DNS`見出し (`BarItem`)。network iconと`DNS`を描き、`extent`はその描画幅 |
| `Dns/DnsSectionItem.swift` | `dns` pluginがpopupの`.section` slotに置くDNS provider card 3枚 (`BarItem`)。選択とlatencyを保持して描き、`extent`は164、pressはproviderとして報告し、`shown()`でfeatureに読み直しを頼む |
| `Dns/EmbeddedBarAssets.swift` | `plugins/Dns/Assets/*.svg` (Cloudflare/Google) を`embed-svg.py`でbase64化した`DnsAssets`のicon定数 (nix buildのbuildPhaseが生成) |
| `Launcher/LauncherArguments.swift` | `launcher` pluginのPURE層: 起動引数の分割と`unix:<directory>/<pattern>`の置換 (patternの`*`は1つ、matchがなければno-match引数)、socketの一覧の更新時刻順、起動のworking directory |
| `Launcher/LauncherSettings.swift` | `launcher` pluginの設定: tap countごとの`bundle-identifier`・`argument`・`no-match-argument`の6 keyを`PluginSettings` cursorから読む (`LauncherSettings`)。空のbundle identifierはそのcountを無効にするだけでissueではない |
| `ControllerMode/ControllerModeClient.swift` | `controller-mode` pluginがpopupのcontroller cardからcontroller companionへmode状態照会・切替を行うlocal socket client |
| `ControllerMode/ControllerCardItem.swift` | `controller-mode` pluginがpopupの`.section` slotに置くcontroller mode card (`BarItem`)。modeを保持して描き、`extent`は58、pressはtoggleとして報告し、`shown()`でfeatureにpollingを頼む |
| `tests/RuntimeLatencyMonitor.swift` | CGWindowList frame cluster計測。Nix checkでpure cluster self-testを実行 |

## plugin

pluginはdirectory 1つと、それが作るSwift module 1つ (directory名がmodule名)。置き場所は2つで、形も規則も同じ。このrepositoryのpluginは`plugins/<Name>/`に置く (`Package.swift`が`plugins/`を走査してSwiftPMのtargetを作る)。repositoryの外で書かれたpluginは、nix buildが`pluginSources.<Name>`のsourceをbuild treeの`external/<Name>/`へcopyする。`external/`はこのrepositoryには存在せず (`.gitignore`が無視する)、SwiftPMも`README.md`の構成の表も見ない。どちらのpluginもdaemonと同じbinaryにlinkされ、`OverflowKit`には入らない。`bar`は`Sources/OverflowKit/Bar/`のcoreで、pluginではない (別processの`bar`コマンド)。

入口は`Plugin.swift`の`public final class Feature` 1つだけで、`OverflowPlugin` (daemon half)、`BarPlugin` (bar half)、またはその両方にconformする (`tools/plugin-list.py`がそう要求する)。状態は`Feature`が所有し、engineの操作は`PluginContext.host` (`PluginHost`) 越しにだけ呼ぶ。daemonがpluginごとに1つのhandleを作り、`init(context:)`にも`reload(context:)`にも同じものを渡す。最小のfileは次の1つで、`tests/fixture-plugin/`にself-test付きの例がある。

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

compilerが拒むもの。plugin moduleは`modules/api` (`OverflowKit`と`OverflowSelfTests`) だけに対してcompileされ、別のpluginのmoduleは`modules/plugins/`に置かれる。だから`Engine`をはじめkitのinternalな宣言は`import OverflowKit`の後にも存在せず (`cannot find type 'Engine' in scope`)、pluginが別のpluginをimportすることもできない (`no such module 'CapsOverlay'`)。`checkPhase`はこの2つと、`tests/fixture-plugin/`を`modules/api`だけに対してcompileすることを毎回確かめる。

textでしか閉じられないものを`tools/plugin-list.py --check`が両方のrootの全Swift fileに課す。

- `Plugin.swift`に`public final class Feature`は1つだけで、`OverflowPlugin`、`BarPlugin`、またはその両方にconformする。どちらにもconformしない`Feature`はfileとlineを添えて拒まれる
- `@testable`も`@_spi`も書かない (`OverflowKit`は`OverflowSelfTests`のために`-enable-testing`でcompileされるので、`@testable import OverflowKit`はinternalをすべて晒す)
- `audience`が`cli`の宣言 (`App`とそのmember) を書かない。CLIのentry pointで、compilerはpluginからこれを見せてしまう

pluginから見えるのは`tools/plugin-api.tsv`の`audience`が`plugin`の行だけ。この表は`OverflowKit`と`OverflowSelfTests`のpublicな宣言とpublicな型のmemberを1行ずつ並べたもの (`tools/plugin-api.py --write`) で、このrepositoryの2つのversion間でdiffすればそれがpluginへの移行costである。

build treeでは`tools/plugin-list.py --check`が選択の各名前を`plugins/<Name>`と`external/<Name>`の2つのrootで解決し、見つかったどちらにも同じ規則を課す。pluginを外すとmoduleごとlinkされないので、そのcommandはusageにもdaemonのdispatchにも現れない。

### daemonが呼ぶ順

- `init(context:)` — `DaemonDelegate.init`で生成する。`context`は`config`、`host`、`settings`を持つ。pluginはここでchordを登録する
- `start()` — `applicationDidFinishLaunching`でlist順に1回ずつ
- `prewarm()` — 起動0.1秒後
- `stop()` — `stopServices`でlistの逆順
- `reload(context:)` — `reload-config`のたび

commandは`static let commands: [PluginCommandSpec]`に`Feature.make("usage", on: Feature.self) { feature, args in ... }`で宣言する。名前は`usage`の先頭語で、`<plugin>:<verb>`である。`<plugin>`はpluginの公開名で、`tools/plugin-list.py`がmodule名から導く (`CapsOverlay`なら`caps-overlay`、`HTTPServer`なら`httpserver`)。`<verb>`は小文字・数字・`-`の空でない並び。coreのcommand名 (`status`など) に`:`はなく、pluginはそれを名前に使えない。daemonは`DaemonDelegate.init`で、まずinstall済みの各pluginの`commands`を`engine.add(command:owner:)`で`PluginCommands`へ登録し、それからどのpluginの`init(context:)`も`engine.serving(<plugin>)`のもとで呼ぶ。規則を満たさない名前と同じ名前の2回目の登録はstderrに1行 (plugin名・usage・規則) を出して拒まれ、pluginはそのcommandなしで動く。`perform`は`engine.commands`をcoreのswitchより先に引く。CLIのusageも同じ`commands`から作る。

chordも同じである。`init(context:)`の中で`context.host.add(chord: PluginChordSpec(keyCode:modifiers:request:isEnabled:))`を呼ぶ。`keyCode`はCarbonの`kVK_…`の値、`modifiers`は`ChordModifiers` (`command`、`alternate`、`control`、`shift`。eventのflagsとの完全一致)、`request`はそのchordが発火するcommand、`isEnabled`はlookupのたびに呼ばれる。 既定のchord (`KeyBindings.default`)、英数key (key code 102。coreのmodal layer)、先に登録したpluginのあるchordは拒まれてstderrに1行 (owner、chord、規則。先に登録したpluginがある場合は両者のownerとcommand) を出し、pluginはそのchordなしで動く。構築の間以外の`add(chord:)`も拒まれる。lookupはuserの`[binds]`、pluginのchord、既定の順で、`[binds]`のcommand名にはinstall済みpluginの宣言したcommand名が使える (chordを持たないcommandも)。

```swift
_ = context.host.add(
    chord: PluginChordSpec(
        keyCode: UInt16(kVK_CapsLock), modifiers: [],
        request: Ipc.Request(command: "caps-overlay:toggle"),
        isEnabled: { [weak self] in self?.enabled ?? false }
    )
)
```

Option tapも同じである。`init(context:)`の中で`context.host.add(optionTap: PluginTapSpec(count:request:isEnabled:))`を呼ぶと、coreがOptionの2回・3回tapを数え、`count`ごとにそのpluginの`request`をdispatcherへ渡す。`count`は2か3だけで、その外と先に登録したpluginのある`count`は拒まれてstderrに1行 (owner、count、規則。先に登録したpluginがある場合は両者のownerとcommand) を出し、pluginはそのcountなしで動く。`isEnabled`はhand-overのたびに呼ばれ、falseの`count`は何も渡さない。構築の間以外の`add(optionTap:)`も拒まれる。`Launcher`が`launcher:double-tap`と`launcher:triple-tap`の2つを登録する。

extension点 (`LayoutExtension`/`InputExtension`) は単一所有。`context.host.claim(layoutExtension:)`と`claim(inputExtension:)`が`Bool`を返し、2人目は拒否されてstderrにclaimantの型名が出る。`CapsOverlay`は`CapsOverlayController`で両方を1回だけclaimする。

floating windowはownerごとの主張である。`context.host.claimFloatingWindow(_:)`がそのpluginの名前でwindowをfloatingとして主張し、`releaseFloatingWindow(_:)`が自分の主張を外し、`isFloatingWindow(_:)`が全ownerのunionを答える。主張は`Bool`を返し、別のownerが既にfloatingとしたwindowも主張できて両方が残る。`CapsOverlay`は`init`で自分の他の主張を外してからpersisted windowを、掴んだときはそのwindowを自分の名前で主張し、持ち替えるときと手放すときに前のwindowを外す。主張はpluginの`stop()`では外れず`start()`の後も残るので (overlay windowはpluginの再起動を越えてfloatingのまま)、外れるのはpluginが`releaseFloatingWindow(_:)`で自分の主張を外すときか、`releaseOwnedWindow(_:)`でそのwindowの全ownerの主張が落ちるときだけである。ownerなしの主張 (handleを経由するpluginからは出ない) だけがfalseを返してstderrに1行を出す。

### launcher

`Launcher`はOption tapの2回と3回でappを起動するpluginである。daemon halfで、`[plugin.launcher]`の6 keyを読む (`LauncherSettings`)。tap countごとに`bundle-identifier`、`argument`、`no-match-argument`を持ち、空の`bundle-identifier`はそのcountを無効にするだけでissueではない。

`argument`は空白で区切ってappへ渡す。`unix:<directory>/<pattern>`の形の語は、そのdirectoryの`<pattern>`に一致するsocketのうち更新時刻が最も新しいものの`unix:` pathに置き換わる。`<pattern>`の`*`は1つまでで、`*`がなければその名前だけに一致する。どの`<pattern>`にも一致がなければ、引数list全体が`no-match-argument` (これも空白区切り) になり、これが空なら起動しない。起動は`/`ではなくhome directoryを作業directoryにする (`launchd`のcwd対策)。

```toml
[plugin.launcher]
double-tap-bundle-identifier = "net.kovidgoyal.kitty"
double-tap-argument = "@ --to unix:/tmp/mykitty-* launch --type=os-window --cwd=current"
double-tap-no-match-argument = "--single-instance"
triple-tap-bundle-identifier = "com.vivaldi.Vivaldi"
triple-tap-argument = "--new-window"
```

commandは`launcher:double-tap`と`launcher:triple-tap`で、そのcountを1回起動する (`mac-overflow-overview launcher:double-tap`)。起動できないときは`launcher: app not found: <bundle-identifier>`で失敗する。

### barに表示するplugin

`Feature`が`BarPlugin`にもconformすると、`bar` processもそのpluginを構築する。contextは`BarContext`で、`settings`だけを持つ (engine・`host`・`events`はdaemonのもので、barは持たない)。

- `init(context:)` — `BarMain.run`が`Config.load`の後に合成根の順で構築する。`context.settings`は`[plugin.<name>]`のcursorである
- `makeItem(for:)` — slotごとに1回。`.center`と`.leading`はdisplayごとに1つ、`.body`・`.heading`・`.section`はpopupを開くたびに1つずつ
- `start()` — panelを作った後、plugin順に1回ずつ
- `stop()` — 逆向き

itemは`NSView`で、`extent` (`.center`・`.leading`・`.heading`・`.body`は幅、`.section`は高さ)、`onExtentChanged`、`popupTitle`、`press(_:at:)`、`shown()`、`hidden()`を持つ。`popupTitle`はpopupのtitle stripに出すiconとlabel (`PopupTitle`) で、既定はnil。popupのtitleは`.body` itemの`popupTitle`、なければ`.heading`・`.section` itemの順で最初の`popupTitle` (`PopupView.title`)。`extent == 0`のitemにはframeもpressも与えられないので、何も出さないpluginは0を返せばよい。`extent`が変わったら`onExtentChanged?()`を呼ぶと、そのsurfaceがlayoutし直される。displayの再構築 (画面の追加・削除) とpopupの開き直しでは`makeItem(for:)`をもう一度呼び、置かれていたitemには`hidden()`を呼んで手放す。`press(_:at:)`のpointはitem自身の座標で、stripは左右のclickを、popupは左clickだけを届ける。`.center`はdisplayのstrip中央に置かれ、plugin順で最初に返した1つだけが置かれる。そのframeへのpressがpopupの開閉handleで、`extent`はlabelのhit幅を2倍した値 (labelの左右に余白が付く)。`.body`はpopupの左columnで、popupの高さは`.body`があれば44ptのtitle strip + その`extent`、`.body`がなく`.section`だけならその積み上げで決まる (`BarGeometry.popupHeight`)。収まらない`.section`は置かれない。`.body`も`.section`も置かれないpopupは列を持たず、開かない。`.leading`列の右端は中央slotの左端 (notch画面はnotch左端との手前) から8pt内側。barは内蔵のitemを持たず、5つのslotはplugin順に、pluginのitemだけで埋まる。

commandはdaemonのinstanceで走るので、`BarPlugin`だけのpluginはcommandを持てない。`plugins = []`のbuildではbarにpluginのitemが1つも乗らず、stripは空で、中央slotも置かれないからpopupは開かない。既定のplugin順では`BarClock`が中央のclockとpopupのcalendar bodyを供給する。agent cardは`AgentMonitor`、DNS cardは`Dns`、controller cardは`ControllerMode` pluginにある。

### repositoryの外のbar plugin

bar pluginも`pluginSources.<Name>`でrepositoryの外から渡せる。directoryの中身は`plugins/<Name>/`のpluginと同じで、`Plugin.swift`の`public final class Feature: BarPlugin`、その`BarItem` (`.leading`・`.heading`・`.section`のどれに置くかを`makeItem(for:)`が決める)、生成済みの`EmbeddedBarAssets.swift`である。`python3 embed-svg.py --write`は`plugins/`の下にしか書かない (外のdirectoryはoperatorのものだから触らない) ので、外のpluginは生成した`EmbeddedBarAssets.swift`を自分でcommitして持ってくる。nix buildの`embed-svg.py --check`は`plugins/<Name>`がdirectoryでなければ`external/<Name>`を読み、`Assets/`と`EmbeddedBarAssets.swift`をそのrootで比べる (`pkgs/mac-overflow-overview-build.nix`のpluginのcompile loopと同じ規則)。どちらのrootにもないmoduleは`<Name>: neither plugins/<Name> nor external/<Name> is a directory`で落ちる。だからpluginを`plugins/`から外すtreeでは`embed-svg.py`の`TARGETS`からもその行を外す (表はtreeが持つmoduleを挙げる)。`integrations/`は[「nix で使う」](#nix-で使う)のinstall ruleが`external/<Name>/integrations/`から`share/mac-overflow-overview/<Name>/integrations/`へ入れる。

`plugins/AgentMonitor`を外したcopyで3つの形をbuildして測った。

- 選択なし + `pluginSources.AgentMonitor = <外のdirectory>` — `AgentMonitor`はlinkされ、合成根は`(name: "agent-monitor", daemon: nil, bar: AgentMonitor.Feature.self)`を最後に持つ。`--self-test`はそのsuite (97 `check`) を走らせ、`share/mac-overflow-overview/AgentMonitor/integrations/pi-agent-state.ts`は外のcopyと同一byteで入る
- `plugins = [ "AgentMonitor" ]` + 同じsource — そのpluginだけがlinkされ、合成根はその1行だけになる
- `plugins = []` + sourceなし — pluginは1つもlinkされず、`$out`は`bin/`だけになる (`share/`がない)

### self-test

self-testはpluginのdirectoryに置く自由関数 (`func name(_ test: inout SelfTest)`) で、`extension Feature: PluginSelfTests`の`static let selfTests: [SelfTestSuite]`に並べる。`--self-test`はcoreのsuiteの後にこれらを走らせる (`SelfTest.run(pluginSuites:)`)。pluginのdirectory内で`extension SelfTest`を書くと、そのblockは`OverflowSelfTests`に帰属し、pluginの型を使った時点で`OverflowSelfTests uses <Name>`としてlayer gateが落とす。

### このrepositoryにpluginを足す

1. `plugins/<Name>/`を作り、`Plugin.swift`に`public final class Feature: OverflowPlugin`を書く (barに出すpluginは`BarPlugin`、両方に出すならその両方)。
2. `swift package purge-cache`を実行する。SwiftPMのmanifest cacheは`Package.swift`の内容でしか無効化されず、directoryの追加を見ない (nix buildは毎回評価するので不要)。
3. `python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift`で合成根を作り直してcommitする (選択なしなので`plugins/`の全directoryが乗る)。
4. `python3 tools/layer-gate.py` (`Plugins` rank。pluginは他のpluginを使ってはならない)、`python3 tools/plugin-list.py --check`、`swift build`で確かめる。
5. `plugins = []`と`plugins = [ "<Name>" ]`の両方でもbuildする。nix buildは`plugins`をunsetにすれば`plugins/<Name>/`を自動で選ぶ。

## 開発

### self-testの実行

```bash
nix-build -E 'with import <nixpkgs> {}; callPackage ./pkgs/mac-overflow-overview.nix {}'
result/bin/mac-overflow-overview --self-test
```

`checkPhase`が`--self-test`を実行する。Hyprland版ctestの互換性testに加え、bezier移植・config parser (寛容なparseのissueとplugin設定のcursor、nixの`settings`からrenderした設定文、`--config PATH`のparseを含む)・駐機geometry・workspace navigation・IPC parserのtestを含む。AXとScreenCaptureKitの実機挙動は手動確認。`--self-test`のtraceは一時ディレクトリへ書き、liveの`trace.log`と`trace.enabled`には触れない。installされたbinaryの`--self-test`は、そのbinaryの`../share/mac-overflow-overview/AgentMonitor/integrations/pi-agent-state.ts` (installされたcopy) を読み、checkoutでは`plugins/AgentMonitor/integrations/pi-agent-state.ts`を読んでpi拡張の報告形式を確かめる。

`--self-test`と`--bench`は`Sources/OverflowSelfTests/` (`OverflowSelfTests`) に入る。

### runtime test

runtime regression test (実機・screen unlock済みが必要。Hyprland版`tests/`と同じ位置付け):

```bash
pkgs/mac-overflow-overview/tests/runtime-snapback.sh    # pan後のviewport snap-back検出
pkgs/mac-overflow-overview/tests/runtime-recovery.sh    # unlock後の再採用・幽霊掃除
pkgs/mac-overflow-overview/tests/runtime-restart.sh     # daemon再起動 (prepare-restart) 前後の構造一致
pkgs/mac-overflow-overview/tests/runtime-spaces.sh     # daemonが報告するspaceとCGSのactive spaceの一致
pkgs/mac-overflow-overview/tests/runtime-place-latency.sh  # open/move/pan/workspace/columns/closeの遅延予算
pkgs/mac-overflow-overview/tests/runtime-fullscreen.sh  # maximize toggle・focus lock・復帰 (Hyprland版runtime-unmaximize.sh対応)
pkgs/mac-overflow-overview/tests/runtime-panel.sh       # サイドパネルdockの開閉・予約・workspace非干渉
pkgs/mac-overflow-overview/tests/runtime-wallpaper.sh  # 壁紙pickerの開閉・左端配置 (適用は手動確認)
```

いずれもscreen lock中はskip (exit 2)。lock中もmodelは無傷で残る (`SessionSight`が盲目中の破壊を禁止) ため、unlock後にmodelが追従していることを`runtime-recovery.sh`が、`prepare-restart`での再起動を跨いでworkspace構造が保たれることを`runtime-restart.sh`が検証する。

`runtime-place-latency.sh`はkittyとkitten (remote control) を必要とする。複数monitor接続時は`--monitor DISPLAY_ID`で対象を選ぶ (1枚接続時は省略可。2枚以上で省略すると接続中のidを出してexit 2)。trigger process起動から最終frameまでのend-to-end遅延の予算はdefault 100msで、`TILING_MS`で調整する。

### 開発のloop

SwiftPMはpackage rootの上のdirectoryを見られないので、開発中は`plugins/<Name>`へsymlinkを張る。終わったらtracked fileを戻してsymlinkを外す。

```sh
ln -s ~/cfg/wm-plugins/Tabs pkgs/mac-overflow-overview/plugins/Tabs
python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift
swift package purge-cache && swift build && .build/debug/mac-overflow-overview --self-test
git checkout Sources/CLI/InstalledPlugins.swift && rm pkgs/mac-overflow-overview/plugins/Tabs
```

`plugin-list.py`は選択を渡さなければ`plugins/`の全directory (symlinkを含む) を選択として扱う。`Sources/CLI/InstalledPlugins.swift`はこのrepositoryのpluginについてcommitされた生成物で、nix buildは毎回それを`plugins/`の内容と突き合わせてから、選択で上書きしたものをbuildする (2つ目のlistではない)。だからloopの最後の行で両方を戻す。tracked fileかsymlinkのどちらかを残すと`python3 tools/plugin-list.py --check`が落ちる。

Releaseはnixのcallだけで、どちらの経路でもこのrepositoryのtracked fileは編集しない。このrepositoryのcheckoutから自分のpluginだけをbuildして確かめるには次のようにする。

```sh
nix-build -E 'with import <nixpkgs> {}; callPackage ./pkgs/mac-overflow-overview.nix { pluginSources.Tabs = ./wm-plugins/Tabs; }'
result/bin/mac-overflow-overview usage
result/bin/mac-overflow-overview --self-test
```

`python3 tools/concurrency-warnings.py --out DIR`は`-strict-concurrency=complete`でコンパイルし、診断を行ごとに`concurrency-warnings.tsv`、ファイルごとの数 (`-by-file.tsv`)、ディレクトリ・種類・上位ファイルのsummaryに分ける。`-typecheck`はSILの隔離検査を飛ばす (実測でsending系が0件、`-emit-sil -wmo`では91件) ので、`-emit-sil -wmo`でコンパイルする。`@MainActor`などの注釈はまだ足していない。

### gate

`checkPhase`はその前に`tools/layer-gate.py`を走らせる。moduleごとのSILと各ファイルが書いた型名からディレクトリ間の参照を読み、層順序 (`Model`, `Support`, `Spaces`, `Windows`/`Persistence`/`Slide`, `Contract`, `Bar`, `Engine`, `UI`, `Daemon`/`OverflowSelfTests`, `Plugins`, `CLI`) の上向き参照が`tools/layer-baseline.tsv`に載った対以外にないことを確かめる。`Plugins`は`plugins/`の各ディレクトリが入る予約rankで (`external/`は読まない)、pluginが別のpluginを名指すと`plugin A uses plugin B`として落ちる。載った対が解消されたら行を消す (消さないと失敗する)。毎回、`Model/`に`Engine`を書き足したコピー、`Model/`に`CapsOverlay.Feature`を書き足したコピー、`Wallpaper/`に`CapsOverlay.Feature`を書き足したコピーをgateが拒むことも確かめる。`python3 tools/layer-gate.py --compare-xref DIR`は`tools/xref.py`の出力との差を並べる。

`checkPhase`は次に`tools/readme-tables.py --check`を走らせる。構成の表が`Sources/`と`plugins/`と`tests/`の全ファイルを1回ずつ挙げ、ディレクトリごとの層とファイル数のblockが木と一致し、設定キーの表が`Config.swift`のキーと`plugins/`の`PluginSettings` accessor呼び出しのkeyと一致することを確かめる。表のblockは`--write --config DIR` (DIRは`tools/config-usage.py --out`の出力) で作り直す。

`checkPhase`はその横で`tools/nix-settings.py --check`を走らせる。`pkgs/mac-overflow-overview-settings.nix`は`tools/nix-settings.py --write`が作る生成物で、`Config.swift`にkeyを足すとき、pluginが`PluginSettings`で読むkeyを足すとき、defaultや範囲を変えるときに生成し直す。build treeの`Config.swift`と`plugins/`から作り直したmoduleがcommitされたfileと違えばbuildが落ちる ([「nixの`settings`引数」](#nixのsettings引数))。生成にnixは要らないが、moduleを評価する証明 (`tools/config-render-check.py`) には`nix-instantiate`が要るので、そちらはlocal gateである。

`checkPhase`は次に`tools/apple-api.py --check`を走らせる。SDKの定数のどれにも受け持ちが1つあり、`handled`の証拠のfileがその定数を実際に使い、`covered`の先が`handled`で、製品fileがSDKの値を文字列で書き直さず、SDKにも`tools/apple-api-undeclared.tsv`にもない`AX`の名前を使わないことを確かめる。毎回、受け持ちの行を1つ消したコピーをgateが拒むことも確かめる。XcodeのSDKが変わったら`--update`が増えた定数と減った定数を出力し、増えた分には受け持ちを書く。

`checkPhase`は次に`tools/plugin-api.py --check`を走らせる。`tools/plugin-api.tsv`は`OverflowKit`と`OverflowSelfTests`のpublicな宣言とpublicな型のmemberを1行ずつ並べた表で、`--check`はtext走査で作り直した表と突き合わせる (`--write`で書き直す)。pluginが見えるのはこの表のうち`audience`が`plugin`の行だけ。続いて`modules/api`だけに対して`Engine`、`DaemonMain`、plugin moduleを名指す3つのprobeを`swiftc -typecheck`し、3つとも拒まれることと、`tests/fixture-plugin/`が`modules/api`だけに対してcompileできることを確かめる。
`tools/diagrams.py --write`は`docs/diagrams/*.mmd`をpeleでSVGに描き、`--check`は各SVGがsourceと一致し、`docs/*.md`が全SVGを表示することを確かめる。peleは`tools/pele.nix`でbuildする (`nix-build -E 'with import <nixpkgs> {}; callPackage ./tools/pele.nix {}'`)。

`tools/window-managers.py --write`は`docs/window-manager-sources.tsv` (project、読んだcommit、license) と`docs/window-manager-apis.tsv` (projectごとに同じ26のAPI familyを1行ずつ) と`docs/window-manager-behaviour.tsv` (projectごとに同じ8つのaspectを1行ずつ、証拠の種類は`source`、`doc`、`url`、`absence`の4つ) から`docs/other-window-managers.md`の表と対比図5枚 (`<project>-and-macos.mmd`) を作る。`--check`は表と図が3つのTSVと一致することを確かめ、`--verify-source <project>=<dir>`はusedの行とbehaviourの`source`・`doc`行の`path:line`がそのcommitのtreeにあって、comment行でなく、行のanchorを含むこと、`absence`行の正規表現がそのtreeで1件も当たらないことを確かめる。


## Apple の API との対応

Appleがwindow managerのために用意した定数の一つ一つに、WMの受け持ちを対応させる。`tools/apple-api.py --update`がSDKのheader (Accessibilityの通知・action・属性・role・subrole、`NSWorkspace`・`NSApplication`・`NSScreen`の通知) から定数を`tools/apple-api-sdk.tsv`に写す。`tools/apple-api-dispositions.tsv`が各定数に`handled` (製品fileが使う)、`covered` (同じ状態を別の定数で受ける)、`excluded` (規則と理由) のどれかを1つ与える。SDKが宣言しないのにsystemが出す名前と、SDKにないsubroleの文字列は`tools/apple-api-undeclared.tsv`に置く。`--write-readme`が次のblockを書き直す。

<!-- apple-api -->
| group | 対応 | 同一の状態を別で受理 | 対象外 | 計 |
|---|---|---|---|---|
| Accessibility の通知 | 17 | 4 | 16 | 37 |
| Accessibility の通知の userInfo key | 0 | 2 | 2 | 4 |
| NSWorkspace の通知 | 14 | 1 | 6 | 21 |
| NSApplication の通知 | 1 | 0 | 18 | 19 |
| NSScreen の通知 | 0 | 0 | 1 | 1 |
| Accessibility の action | 2 | 0 | 8 | 10 |
| Accessibility の属性 | 14 | 10 | 129 | 153 |
| Accessibility の role | 2 | 3 | 53 | 58 |
| Accessibility の subrole | 4 | 5 | 28 | 37 |
| Accessibility の属性値 (向きと並び順) | 0 | 0 | 6 | 6 |
| Accessibility の関数の option | 1 | 0 | 0 | 1 |
| Accessibility の error code | 0 | 0 | 16 | 16 |
| Accessibility の attributed text | 0 | 0 | 24 | 24 |
| Accessibility の web content | 0 | 0 | 160 | 160 |
| 計 | 55 | 25 | 467 | 547 |

一対一の表は `tools/apple-api-dispositions.tsv`。`python3 tools/apple-api.py --check` が突き合わせる。
<!-- /apple-api -->

## 制約

- Swift 5.10 + apple-sdk_14 でビルドする
- 3本指swipeの横取りはmacOSが許さないため再現しない
- 駐機は所属monitorのcorner単位。横並びmulti-monitorでは
  隣接monitorに駐機windowの本体が見える。単体monitor運用では問題にならない
- 駐機windowはMission Control/Cmd+Tabに現れ続ける
- native fullscreen appは本物のSpaceを作るため管理外
- native Space (仮想デスクトップ) とは次の方式で併用する: (display, native Space) ごとに独立したworkspace群を持ち、変更displayだけを差し替える (SIP無効化不要のCGS読み取り専用SPI)。focus flipは所有権を変えない。windowを別displayの異なるSpaceへAX移動したことにしてpanel採用する機能はない。Mission Controlの未観測移動は所属刻印を解決できず、元contextに残る既知の制約。永続化は同じWindowServer lifetime内の可視・休眠contextを対象とする。切断中の実windowのOSによる移動や、別WindowServer lifetimeへの完全復元は保証しない

## 設計

Appleのwindow serverとそのAPIに対するこのWMの位置づけ、入力からframeまでの流れ、windowの採用と破棄、workspaceの切替、focusのintent (それぞれTLA+ modelのstate chart付き)、pluginの一生、nix build、注意点は[設計](docs/design.md) (英語) にある。図は`docs/diagrams/*.svg`で、Mermaidのsource (`*.mmd`) をObsidianが使うpele (`tools/pele.nix`) で描いたもの。`python3 tools/diagrams.py --check`がSVGとsourceの一致を確かめる。AeroSpace、yabai、rift、yashikiが同じchannelをどう使っているかとの対比は[対比](docs/other-window-managers.md) (英語) にある。
