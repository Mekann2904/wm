# mac-overflow-overview

macOS版overflow-columns daemon。Hyprlandのoverflow-columns pluginと同じレイアウトモデルをAX APIと画面外駐機の仮想workspaceで実装し、SIPを無効化しない。複数ディスプレイ設計で、fixtureでの検証は済み、実機受入とsafe parkingは未完了である。

このREADMEは2つの部分からなる。使うは導入から設定までの使い方、作るはrepositoryを変えるための構成・plugin・build・gateである。設計 (英語) は[設計](docs/design.md)、AeroSpace・yabai・rift・yashikiとの対比 (英語) は[対比](docs/other-window-managers.md)にある。

## 使う

### nix で使う

`pkgs/mac-overflow-overview.nix`が入口で、`plugins`、`pluginSources`、`extraFrameworks`、`settings`の4つの引数を取る。pluginのfileは自分のrepositoryに置き、そのdirectoryを属性名込みで渡す。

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

- `pluginSources.<Name>`はpluginのSwift fileを置いたdirectory (または`$out`がそれであるderivation)。名前は属性名で、store pathの末尾ではない。Swiftのidentifier (`[A-Za-z_][A-Za-z0-9_]*`) でなければならず、coreのunit名 (`Model`、`Engine`など)、予約名 (`OverflowKit`、`OverflowSelfTests`、`mac-overflow-overview`)、このrepositoryの`plugins/`にあるdirectory名 (`AgentMonitor`、`BarClock`、`CapsOverlay`、`ControllerMode`、`Dns`、`Launcher`、`Wallpaper`) は使えない。
- `plugins`をunsetにすると、`plugins/`の全directory (sort順) に`pluginSources`の全属性名 (sort順) を足したものをlinkする。`plugins = [ "CapsOverlay" "Tabs" ]`はその並びの選択で、このとき`pluginSources`の名前はすべてlistに入っていなくてはならない。`plugins = []`はcoreだけでbuildできる。
- `extraFrameworks`の各名前はpluginのcompile行とlink行に`-framework <name>`として乗る。`extraSwiftFlags`のような他のescape hatchはない (flagは`-I`を足して境界を動かせるから)。

`settings`が`null`なら、そのbuildの出力がそのまま返る。`settings`を渡すと、返る出力はbuildの`bin/`と`share/mac-overflow-overview/config.toml`で、`bin/mac-overflow-overview`は`--config <そのfileのstore path>`を先頭に付けてbuildのbinaryをexecするwrapperである。設定を変えるとそのwrapperと`config.toml`だけがbuildし直り、Swiftのbuildは同じstore pathを再利用する。`settings`の中身は[「nixの`settings`引数」](#nixのsettings引数)にある。

pluginが`integrations/`を持つと、`installPhase`がそれを`share/mac-overflow-overview/<Name>/integrations/`へ入れ、`settings`を渡すwrapperはそれを`config.toml`と並べる。operatorのnix設定は`"${mac-overflow-overview}/share/mac-overflow-overview/AgentMonitor/integrations/pi-agent-state.ts"`をpi拡張として`~/.pi/agent/extensions/`へ置く (このrepositoryに配置はない)。

nixは評価の時点で、buildを始める前に次を拒む。

```text
pluginSources name '9Tabs' is not a Swift identifier
pluginSources names Tabs, which is not in plugins
plugin CapsOverlay exists as both a built-in and an external source
pluginSources.Tabs is neither a path nor a derivation
```

#### 有効化する

権限は手動付与する。初回の`overview on`/`overview toggle`はScreen Recordingの公開API promptを要求し、拒否中は空のoverviewを開かず明示的なIPC errorを返す。

1. System Settings > Privacy & Security > Accessibilityで、登録した`mac-overflow-overview-host.app`へ許可する
2. 初回overviewで要求されるScreen Recordingを許可する
3. 初回の壁紙適用で要求されるAutomation (System Events) を許可する (壁紙picker。拒否中は適用がdaemon.logに記録されるだけで、他機能には影響しない)
4. `mac-overflow-overview status`で`accessibilityTrusted`と`screenCaptureAuthorized`が`true`になることを確認する

broker appのbundle identifierと署名はdaemon derivationから分離されているため、通常のNix rebuildでAccessibility許可を付け直す必要はない。AeroSpaceとは同時稼働できない。

### コマンド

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
- trace: `~/Library/Application Support/mac-overflow-overview/trace.log` (`trace.enabled` marker fileで有効化、AX書込latency計測)。`trace.log`→`trace.log.1`→`trace.log.2`の3世代を8MBずつで回転する
- 設定: `--config PATH`のfile。nix buildに`settings`を渡すとwrapperがstoreの`config.toml`を指す ([「nixの`settings`引数」](#nixのsettings引数))。渡さないbinaryは`~/.config/mac-overflow-overview/config.toml`を読む (開発用)

`status`は`delivery` sectionを持ち、frame書込みの結果をengineが既に保持するstateから導出して返す。

| field | 内容 |
|---|---|
| `settling` | animation、workspace slide proxy、またはpanのpublication待ち (pan.pending) が残っている間true |
| `outstanding` | 書込みを終えていないwindowの配列。要素は`id`、`owner`、`stage` (`write`は未送信、`verify`はprobe待ち) |
| `unplaced` | engineがtargetに置けていないwindowの配列。要素は`id`、`owner`、`reason` (`app-frame`はappが自frameを維持し`requested`と`shown`付き、`write-failure`は連続失敗でtilingから降格) |
| `gaveUp` | engineがtarget書込みのretryを諦めたwindow idの配列 (昇順)。含まれるidはそのcommandのframeが着地していない |

コマンドの後に`status`をpollし、`delivery.settling == false`かつ`delivery.outstanding == []`かつ`delivery.gaveUp == []`になった時点で、そのコマンドが要求したframeは画面に着地したと判定する。`gaveUp`が空でない場合、そのidのwindowには着地しておらず、pollを続けても変わらない。pollにはdeadlineを置き、retryとprobeの定数から導いた3秒を使う。

`status`は直近のconfig読込み (起動時と`reload-config`) のissueを`configIssues`として持つ。`count`がissueの総数、`lines`が最初の20行で、各lineは`line N, [section]: message`の形 (file順)。

### 設定キー

キーと、そのキーが書くフィールドを製品コードのどのファイルが読むか。`*`はsection全体を受理するentry、`(なし)`は代入先のfieldを持たないentry。`plugin.<name>`の行はそのpluginが`PluginSettings` cursorで読むkeyで、fieldはplugin内の設定型のproperty。

sectionは、root (最初のheaderの前) と、coreの`[layout]` `[animation]` `[overview]` `[capture]` `[border]` `[border.corner-radius-overrides]` `[panel]` `[panel.app.<name>]` `[zen]`、それに`[binds]`とpluginの`[plugin.<name>]`。

parseは寛容である。悪い行 (parseできない行、coreのsectionの未知のkey、型に合わない値、誤った名前のsection、範囲外の値) はそのkeyだけをdefaultに戻し、`line N, [section]: ...`のissueを1つ出し、残りは適用される。他のsectionにだけ知られたkeyは`the key belongs to [overview]`と案内する。`[bar]`はどのpluginのsectionでもないため、残っていると`section [bar] belongs to no installed plugin`をdaemonとbarの両方が出す。

pluginの設定は`[plugin.<名前>]`に置き、名前はpluginの公開名 (commandのprefixと同じ) である。`[plugin.<名前>]`はcoreがstoreするだけで判定しない。読むのはそのpluginだけで、型が合わない値とplugin独自の規則に反する値はそのkeyだけがpluginのdefaultに戻り、pluginが一度も読まないkeyは`key `x` was not read`として`configIssues`に載る。installされていないpluginのsection (`[plugin.<名前>.<group>]`を含む) は`section [...] belongs to no installed plugin`として一度だけ報告される。

`[binds]`は`chord = command`の行を並べる。chordは`cmd`、`ctrl`、`opt`、`shift`を`+`でつないでから1つのkey名へ (修飾子なしでもよい。key名は[「入力」](#入力)の表の下に挙げる)。commandはcoreのcommand名かinstall済みpluginの`<plugin>:<verb>`とその引数で、値はquotedでもbareでもよい。`none`はそのchordの割り当てを消す。`[binds]`がなければ既定がすべて残る。lookupはuserのbinding、pluginのchord、既定の順で、userが`none`を書いたchordは何も起こらない。parseできないchord、installしていないcommand、同じchordの2行目 (後の行が勝つ) は`line N, [binds]: ...`のissueになる。前の2つはその行が捨てられ、そのchordには既定が適用される。

```toml
[binds]
"cmd+shift+h" = "move left"
cmd+q = none
caps-lock = "caps-overlay:toggle"
code:76 = "zen toggle"
```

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

#### nixの`settings`引数

`settings`は`core`、`binds`、`plugin`の3つの部分からなる。他のtop-levelの属性は評価の時点に`The option `<name>' does not exist`として落ちる。

- `core`はこのrepositoryのkeyである。sectionは`core.<section>.<key>`で、root sectionのkeyは`core`の直下に置く (`core.visible-columns`)。dotを含むsectionは引用符で書く (`core."border.corner-radius-overrides".<name>`)。`[panel.app.<n>]`は`core.panel.apps`で、属性集合のlistを並び順に`[panel.app.1]`、`[panel.app.2]`へ書き、そのkeyをsectionの下に置く。
- `binds`はchord textからcommand textへの属性集合である。`[binds]`へ`"chord" = "command"`の行として書く。
- `plugin`はplugin名から、そのpluginのkeyへの属性集合である。`[plugin.<name>]`へ書く。このrepositoryのpluginのkeyはschemaが検証する。それ以外の名前 (repositoryの外のplugin) のsectionは属性集合であればそのままrenderし、そのpluginをinstallしていなければdaemonが起動時に`section [plugin.<name>] belongs to no installed plugin`として報じる。

値は`Config.parse`が受理する形で書く。booleanは`true`/`false`、整数と小数はnixが出力する文字列 (このnixでは小数は小数点以下6桁)、文字列とpathは`"`で囲んで`\`と`"`をescape、listはquoted stringの並び (`["a", "b"]`)。TOMLのbare keyに書けないkey名とchord (`cmd+shift+h`、`com.apple.Safari`) は引用符で囲む。

評価は書かれた全optionの値をbuildの前にforceする。未知のkey (`core.visible-column = 3`) は`The option `core.visible-column' does not exist`、型の違う値 (`core.visible-columns = "x"`) は`A definition for option `core.visible-columns' is not of type `integer between 2 and 4 (both inclusive)'`、範囲外の値も同じ形で、いずれもkeyのpath付きである。

wrapperは`--config`を毎回のcommand lineの先頭に置く。変更した設定は次のdaemonの起動から効く。動き続けるdaemonは起動した時のstore generationのpathを読み続けるので、切り替えは再起動である。

### 入力

HyprlandのSuperをmacOSのCommandへ写し、plugin操作のchordを同一にする。OptionはHyprlandのAltに対応する。

| 操作 | macOS / Hyprland対応chord |
|---|---|
| focus | Command+H/J/K/L、Command+矢印 |
| windowを閉じる | Command+Q (Hyprland `mod+Q`相当: アプリ全体の終了ではなくfocused windowのみ閉じる) |
| window移動 | Command+Shift+H/J/K/L、Command+Shift+矢印 |
| window移動 (home row) | 英数長押し+Q/W/E/R (左/上/下/右。autorepeat対応で押しっぱなし・連続入力で連続移動) |
| 横pan (home row) | 英数長押し+A (左)/F (右) |
| workspace前後 (home row) | 英数長押し+S (上/前)/D (下/次)。左上下右対応 |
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

キー名: `a`, `b`, `c`, `d`, `e`, `f`, `g`, `h`, `i`, `j`, `k`, `l`, `m`, `n`, `o`, `p`, `q`, `r`, `s`, `t`, `u`, `v`, `w`, `x`, `y`, `z`, `0`, `1`, `2`, `3`, `4`, `5`, `6`, `7`, `8`, `9`, `space`, `tab`, `return`, `delete`, `escape`, `help`, `home`, `end`, `page-up`, `page-down`, `forward-delete`, `left`, `right`, `up`, `down`, `f1`, `f2`, `f3`, `f4`, `f5`, `f6`, `f7`, `f8`, `f9`, `f10`, `f11`, `f12`, `f13`, `f14`, `f15`, `f16`, `f17`, `f18`, `f19`, `f20`, `grave`, `minus`, `equal`, `left-bracket`, `right-bracket`, `backslash`, `semicolon`, `quote`, `comma`, `period`, `slash`, `caps-lock`、それ以外のkey codeは`code:<n>`。

Option tapはcoreが数えて、そのcountを登録したpluginへchordと同じように渡す。Optionを0.3秒以内押して離すのが1 tapで、2回目は3回目のhandlerがあれば0.3秒待ち、なければ即座に発火する。長押しとOptionを使ったchordはそのtapを捨てる。pluginをinstallしていなければOption tapは何も起きない。

key chordの既定の全体は`KeyBindings.default`にあり、self-testがその67行をfixtureで固定する。

`[binds]` sectionでどのchordでも差し替えられる ([「設定キー」](#設定キー) 参照)。

### Status bar (`bar`コマンド)

`mac-overflow-overview bar`はdaemonと別processでstatus barを描く。barのcrashはlayoutに影響しない。

- **表示**: 背景は無色透明で、各displayの上端にstripを置く。高さはnative menu bar (57pt) に合わせる。native menu barを持たないdisplay (BetterDisplayの仮想screenなど) では`visibleFrame`の上端insetが0のままbarだけ被さるため、`MonitorInfo.barTopReservation`がwork area上端に不足分を予約する。中央slot (`.center`) は`bar-clock` pluginのclockで、全displayのstrip中央、書式`%Y/%m/%d %H:%M:%S`、秒粒度で毎秒再描画する。card列はPi/Codexの稼働状況で、session単位、piはlive pidごと、codexはfresh rolloutごとに1枚、各cardは自身のWORKING/IDLEとsession cwdのbasenameを持つ。card列は中央予約帯の手前に右揃えで置き、右端は中央slotの左端から8pt内側である。window levelはmainMenu (24) で、menu類 (popUpMenu=101) より下。
- **click**: 中央slotをclickするとpopupをtoggleする。popupは44ptのtitle stripと、左の`.body` column・右の`.heading`/`.section` columnを持ち、`.body`と`.section`の両方が空のときは開かない。既定のplugin順では`bar-clock`の`.body` itemがカレンダー (月送り‹ ›、「今日」、日曜始まりグリッド、本日丸付き) で、右のcard列はcontroller cardがDNS cardの上に立ち、`plugins`で順をpinするとその指定順になる。hoverでは開かない。popupは外をclickするまで開いたままである。DNS cardは`networksetup -setdnsservers`でCloudflare/Google/DHCPを切り替え、set後にgetで読み戻した実際の状態を表示する。cardのlatencyはpopupを開くたびに`dig`で測る (min of 2、cache付き)。
- **data源**: clockとカレンダーは`bar-clock` pluginの秒境界timerで塗り直す。agent cardはsession単位で、lifecycleを報告するpi拡張のrecordを最優先し、報告のないpiはsession fileの末尾から判定する。DNS状態は`networksetup -getdnsservers`で読む。
- **remote agent session**: `[plugin.agent-monitor]`の`remote-hosts`に列挙したSSH先でも同じpi拡張がrecordを書き、barはhostごとに常時ssh接続を張って着信即座にcardへ反映する。

### plugin

同梱するpluginは7つで、nixの`plugins`引数がbuild時に選ぶ。

| 公開名 | half | 何をするか | 設定キー |
|---|---|---|---|
| `agent-monitor` | bar | Pi/Codexのcard列 | `remote-hosts` |
| `bar-clock` | bar | stripのclockとpopupのカレンダー | なし |
| `caps-overlay` | daemon | Caps Lockのoverlay | `enabled`、`bundle-identifier`、`launch-argument` |
| `controller-mode` | bar | controller companionのmode card | なし |
| `dns` | bar | DNSの切り替えとlatency | なし |
| `launcher` | daemon | Option tapでappを起動 | `[plugin.launcher]`の6 key |
| `wallpaper` | daemon | 壁紙picker | `directory` |

既定のplugin順はmodule名のsort順で、`ControllerMode`のcardが`Dns`のcardの上に立つ。`plugins = [ "Dns" "ControllerMode" ]`で順をpinできる。pluginの選択とrepositoryの外のpluginの渡し方は[「nix で使う」](#nix-で使う)にある。

#### launcher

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

### 制約

- Swift 5.10 + apple-sdk_14 でビルドする
- 3本指swipeの横取りはmacOSが許さないため再現しない
- 駐機は所属monitorのcorner単位である。横並びmulti-monitorでは隣接monitorに駐機windowの本体が見える。単体monitor運用では問題にならない
- 駐機windowはMission Control/Cmd+Tabに現れ続ける
- native fullscreen appは本物のSpaceを作るため管理外である
- native Space (仮想デスクトップ) とは次の方式で併用する。(display, native Space) ごとに独立したworkspace群を持ち、変更displayだけを差し替える (SIP無効化不要のCGS読み取り専用SPI)。focus flipは所有権を変えない。windowを別displayの異なるSpaceへAX移動したことにしてpanel採用する機能はない。Mission Controlの未観測移動は所属刻印を解決できず、元contextに残る既知の制約である。永続化は同じWindowServer lifetime内の可視・休眠contextを対象とする。切断中の実windowのOSによる移動や、別WindowServer lifetimeへの完全復元は保証しない

## 作る

### 構成

`Sources/OverflowKit/`は機能ごとのfolderに分かれる (`Engine/`、`Model/`、`Windows/`、`Spaces/`、`UI/`、`Bar/`、`Slide/`、`Persistence/`、`Support/`、`Daemon/`、`Contract/`)。self-testは`Sources/OverflowSelfTests/`、CLIは`Sources/CLI/`にある。pluginは`plugins/`の下のfolder (`AgentMonitor/`、`BarClock/`、`CapsOverlay/`、`ControllerMode/`、`Dns/`、`Launcher/`、`Wallpaper/`) に分かれ、nixの`plugins`引数がbuild時に選ぶ。repositoryの外のpluginはnix buildが`external/<Name>/`へcopyする。以下の表のpathは`<unit名>/<unit内の相対path>`である。

moduleはcoreの`OverflowKit`と`OverflowSelfTests`、およびpluginごとの1つである。`Package.swift`は`plugins/`を走査してpluginのtargetを作り、nix buildは選択されたpluginだけを`swiftc`でcompileして1本のbinaryにlinkする。`OverflowSelfTests`は`@testable import OverflowKit`で`OverflowKit`の内部に触れ、`CLI/`は両方と選択されたpluginに依存する。pluginは`modules/api` (`OverflowKit`と`OverflowSelfTests`のmodule) だけに対してcompileするので、kitのinternalな宣言はpluginから見えない。

| ファイル | 役割 |
|---|---|
| `Model/Geometry.swift` | `Point`/`Box`の基本型とcanonicalな述語 |
| `Model/Model.swift` | C++ `Model`の移植。column構造と挿入規則、geometry、viewport |
| `Model/Audit.swift` | 不変条件の語彙とpolicy-freeな`layoutShape`、`WorkspaceState.audit` |
| `Model/OverviewModel.swift` | C++ `OverviewModel`の移植。workspace cardと遷移の幾何 |
| `Model/Bezier.swift` | hyprutils `CBezierCurve`の移植。既定の制御点 |
| `Model/MonitorInfo.swift` | monitorのid・workArea・backingScaleと`NSScreen`からの一覧、barの高さ |
| `Model/Presence.swift` | presenceの判定。listingのmass vanishを3回まで保留する |
| `Engine/LayoutPublication.swift` | animated layout publicationのgeneration管理 |
| `Support/Config.swift` | 寛容なTOML parserとcoreのkey table、検証 |
| `Support/SettingsDocument.swift` / `Support/PluginSettings.swift` | parseのissueとconfig読込み、pluginが自分のsectionを読むcursor |
| `Support/OverviewAppearance.swift` | overview描画のpure層。背景、枠、色、角丸 |
| `Support/InteractionLatencyPolicy.swift` | 100ms budgetのcanonicalな分解 |
| `Windows/AXKernel.swift` | windowの列挙・識別・採用分類とper-PIDのAX lane、focus |
| `Windows/WindowCatalog.swift` | window scanの台帳。frame差分、intake、floatingの主張 |
| `Engine/FrameApplier.swift` | frame書込みのowner管理、retry、probe、着地確認 |
| `Windows/WindowObserver.swift` | AX通知の購読とecho除去、destroy確認、起動watch |
| `Spaces/WorkspaceStore.swift` | 可視monitor×workspaceのmembershipとdisplay contextのsnapshot |
| `Spaces/WorkspaceAudit.swift` | workspace class層の不変条件のtagging |
| `Spaces/WorkspaceStoreAudit.swift` | monitor×workspaceのshape・id一意性・所有の監査 |
| `Persistence/StatePersistence.swift` | model全体のsnapshot (state.json) の保存と復元 |
| `Persistence/StatePersistenceMigration.swift` | 旧snapshotを現行`Snapshot`へdecodeする移行 |
| `Engine/Parker.swift` | AeroSpace式corner駐機と駐機monitorの帰属判定 |
| `Engine/Animator.swift` | CADisplayLinkのbezier補間。書込み失敗でfloating降格 |
| `Slide/WorkspaceSlideProxy.swift` | workspace切替のsnapshot proxyアニメーション |
| `Windows/Capture.swift` | overview表示中だけwindowごとのSCStreamを持つ |
| `UI/Overlay.swift` | monitorごとのoverview panel。選択、drag、keyboard、window枠 |
| `UI/ActiveBorder.swift` | tiling中のfocused window枠と角丸・glow |
| `Engine/CornerRadiusMeasure.swift` | `measure-corners`。角丸の実測 |
| `Engine/Engine.swift` | model単一所有者のコア。宣言、起動、layout解決 |
| `Engine/EngineAudit.swift` | engine全体の不変条件の監査 |
| `Engine/EngineSpace.swift` | (display, native Space) ごとのworkspace群の退避と復元 |
| `Engine/SuspendedDisplays.swift` | publicationを止めているdisplayとその理由 |
| `Engine/EngineContextWork.swift` | display contextのlifetimeと遅延処理のgeneration |
| `Engine/EngineDisplays.swift` | displayの再構成とruntime ID・geometry変更 |
| `Spaces/NativeSpaceTopology.swift` | native Spaceの読み取りとdisplay→Space projectionの検証 |
| `Spaces/NativeSpaceSession.swift` | boot UUIDとWindowServer lifetimeの証拠 |
| `Slide/WorkspaceSlide.swift` | displayごとのproxy panelのlifetime |
| `Engine/EngineSlide.swift` | pan・workspace slideの計画とcover着地 |
| `Engine/EngineAdmission.swift` | 全intake入口が共有するdestinationの認可 |
| `Engine/EnginePublication.swift` | frame書込み、settle、publicationの拒否判定 |
| `Engine/EngineMutation.swift` | publicationの拒否をcommand結果へ写す |
| `Engine/EngineGestures.swift` | native drag/resizeのpreviewとrelease geometry |
| `Engine/DropIndicator.swift` | overviewのdrag配置で出すdrop位置の枠 |
| `Engine/EnginePersistence.swift` | state.jsonの保存・復元・handover |
| `Engine/EngineEvents.swift` | AX eventの受け付けと新規windowの採用、destroy確認 |
| `Engine/EngineFocus.swift` | engine起点focusの解決と認可、外部focus report |
| `Engine/EngineFocusSelection.swift` | model上の可視性と選択scope、focus観測のgeneration |
| `Engine/EngineNavigation.swift` | workspace切替、pan、window移動、column密度 |
| `Engine/EngineMaximize.swift` | maximize。tiling areaのpinとfocus lock |
| `Engine/EngineNativeFullscreen.swift` | native fullscreenの検出・probe・復帰 |
| `AgentMonitor/AgentMonitor.swift` | ローカルcoding agentの監視とkittyへのjump |
| `AgentMonitor/AgentCardsItem.swift` | stripのagent card列 |
| `AgentMonitor/AgentStyle.swift` | agent cardのfont |
| `AgentMonitor/AgentMonitorSettings.swift` | `remote-hosts`の読み取りと検証 |
| `AgentMonitor/EmbeddedBarAssets.swift` | pi/codexのicon定数 (生成物) |
| `CapsOverlay/CapsOverlay.swift` | Caps Lockのoverlay。中央配置とtile退避 |
| `CapsOverlay/CapsOverlayRules.swift` | caps overlayのpure規則 |
| `CapsOverlay/CapsOverlaySettings.swift` | `enabled`・`bundle-identifier`・`launch-argument`の読み取り |
| `Engine/EngineZen.swift` | zen modeのpublication override |
| `Engine/UIOutlets.swift` | EngineがUIに求める操作のprotocol |
| `Contract/Plugin.swift` | daemon pluginのprotocolと`PluginHost` |
| `Contract/Extension.swift` | 単一所有のextension点 |
| `Contract/Parking.swift` | 駐機cornerと自動選択 |
| `Contract/Chord.swift` | chordと修飾子、pluginが登録するchord |
| `Contract/BarItem.swift` | barのslotに置くitemのprotocolとpress |
| `Contract/BarPlugin.swift` | bar pluginのprotocolと`BarContext` |
| `Engine/PluginHost.swift` | pluginのengine操作の入口とcommand・chord・tapの登録 |
| `Engine/PluginChords.swift` | pluginのchord registry |
| `Engine/PluginTaps.swift` | pluginのOption tap registry |
| `Engine/KeyBindings.swift` | key名と既定のchord表、chord textのparse、`[binds]`の解決 |
| `Engine/EngineReconcile.swift` | 2秒reconcileとdrift-heal |
| `Engine/EngineRecovery.swift` | 所有者のないrecordの回収と駐機逸脱の修復 |
| `Spaces/SessionSight.swift` | sessionの可用性。lock中はmodelを壊さない |
| `Spaces/SpaceSight.swift` | native Spaceの認識とwindow所属の刻印 |
| `Engine/EngineOverview.swift` | overview橋渡しとstatus JSON |
| `Engine/EnginePanel.swift` | side panel dockの開閉と予約 |
| `UI/SidePanelButton.swift` | 画面端のtoggle strip |
| `UI/InputController.swift` | event tapの入力。key chordとgestureとwheel |
| `UI/OptionTapWatch.swift` | Option tapの数え上げ (pure) |
| `UI/KeyMap.swift` | key chordのlookup順 |
| `Support/WallpaperCache.swift` | 壁紙のdecode cache |
| `Wallpaper/WallpaperPanel.swift` | 左端の壁紙picker |
| `Wallpaper/WallpaperSettings.swift` | `directory`の読み取りと検証 |
| `Engine/EnginePlacement.swift` | tiled/floatingの遷移と新規windowの挿入 |
| `Engine/EngineWindowTransfer.swift` / `Engine/EngineCreatedPlacement.swift` | 画面間の配置と新規windowの置き場所 |
| `Engine/FocusArbiter.swift` | engine発focusのintentとactivation echoのguard |
| `Engine/WindowChangeInterpreter.swift` | 外部move/resizeの解釈と入力バーストの遅延 |
| `Support/Ipc.swift` | unix domain socketのJSON lines |
| `Support/SingleInstance.swift` | `primary.lock`による単一instance |
| `Support/Trace.swift` | trace seamと8MB×3世代の回転 |
| `Support/Observers.swift` | pluginが購読するeventの型 |
| `Bar/BarGeometry.swift` | status barのpure層。slotとpopupのframe、notch推定 |
| `Bar/StatusBar.swift` | status bar (`bar`)。stripとpopup、slotのlayoutとpress配送 |
| `CLI/main.swift` | 引数を`--config`、`--self-test`、`daemon`、`bar`、CLIへ振る |
| `CLI/InstalledPlugins.swift` | 合成根 (生成物)。pluginの公開名と両halfの型 |
| `Daemon/DaemonMain.swift` / `Daemon/Bench.swift` | `daemon`の合成根と開発用の`Bench` |
| `Daemon/App.swift` | CLIが呼ぶ入口 |
| `Daemon/Invocation.swift` | 起動引数のparse |
| `OverflowSelfTests/SelfTest.swift` / `OverflowSelfTests/SelfTestModel.swift` / `OverflowSelfTests/SelfTestEngine.swift` | ctestの移植とmodel・engine core |
| `OverflowSelfTests/SelfTestLifecycle.swift` / `OverflowSelfTests/SelfTestRestart.swift` / `OverflowSelfTests/SelfTestPlatform.swift` | lifecycle回帰、再起動、platform分類 |
| `OverflowSelfTests/SelfTestDisplayHealth.swift` / `OverflowSelfTests/SelfTestDisplayIsolation.swift` / `OverflowSelfTests/SelfTestDisplayOverrides.swift` / `OverflowSelfTests/SelfTestDisplayRouting.swift` / `OverflowSelfTests/SelfTestDisplayTransfer.swift` | displayごとの分離とrouting、override、transfer |
| `OverflowSelfTests/SelfTestSpace.swift` / `OverflowSelfTests/SelfTestSpaceRouting.swift` / `OverflowSelfTests/SelfTestSpaceTopology.swift` / `OverflowSelfTests/SelfTestSuspension.swift` | Spaceのassignmentと往復、suspended displayの応答 |
| `OverflowSelfTests/SelfTestLatency.swift` / `OverflowSelfTests/SelfTestBorder.swift` / `OverflowSelfTests/SelfTestDelivery.swift` / `OverflowSelfTests/SelfTestOpenReassert.swift` / `OverflowSelfTests/SelfTestRetry.swift` / `OverflowSelfTests/SelfTestRetrySize.swift` / `OverflowSelfTests/SelfTestTrace.swift` | 100ms budgetの検証ラダーとopenの再適用、trace seam |
| `OverflowSelfTests/SelfTestNotifications.swift` | Appleの通知の受け持ちの回帰 |
| `OverflowSelfTests/SelfTestAudit.swift` | 不変条件ごとのwitnessとreachability |
| `OverflowSelfTests/SelfTestGen.swift` | 決定的な乱数とseed付きop stream |
| `OverflowSelfTests/SelfTestProperty.swift` | modelのproperty suiteとshrinker |
| `OverflowSelfTests/SelfTestPropertyEngine.swift` | engineのproperty suite |
| `OverflowSelfTests/SelfTestRobustness.swift` | robustness suiteのdispatcher |
| `OverflowSelfTests/SelfTestFaultsCatalog.swift` | catalogのfault injection |
| `OverflowSelfTests/SelfTestFaultsEngine.swift` | engineのfault injection |
| `OverflowSelfTests/SelfTestPanel.swift` / `OverflowSelfTests/SelfTestMaximize.swift` / `OverflowSelfTests/SelfTestZen.swift` / `OverflowSelfTests/SelfTestNativeFullscreen.swift` / `OverflowSelfTests/SelfTestBar.swift` / `OverflowSelfTests/SelfTestBarItem.swift` | panel、maximize、zen、native fullscreen、barとslot |
| `OverflowSelfTests/SelfTestBarPlugin.swift` | bar pluginの契約 |
| `OverflowSelfTests/SelfTestCapsLock.swift` / `OverflowSelfTests/SelfTestOverlaySeam.swift` | Caps Lockの消費とextension越しのengine gate |
| `OverflowSelfTests/SelfTestPluginCommands.swift` | plugin commandの名前空間 |
| `OverflowSelfTests/SelfTestKeyBindings.swift` | 既定のchord表を固定する67行のfixtureと`[binds]` |
| `OverflowSelfTests/SelfTestPluginChords.swift` | pluginのchord registry |
| `OverflowSelfTests/SelfTestOptionTap.swift` | Option tap registryと数え上げの規則 |
| `OverflowSelfTests/SelfTestFloatingClaims.swift` | floating windowの主張のgate |
| `OverflowSelfTests/SelfTestConfigIssues.swift` / `OverflowSelfTests/SelfTestSettings.swift` | 寛容なparseのgateと`PluginSettings` cursor |
| `OverflowSelfTests/SelfTestConfigRender.swift` | nixの`settings`からrenderした設定文と`--config`のgate |
| `OverflowSelfTests/SelfTestContract.swift` | `@testable`なしでpluginと同じ視野を確かめる |
| `OverflowSelfTests/SelfTestPersistence.swift` / `OverflowSelfTests/SelfTestWallpaperCache.swift` | state.jsonの版移行と壁紙cache |
| `OverflowSelfTests/SelfTestSuite.swift` | pluginのself-test suiteの型 |
| `AgentMonitor/Plugin.swift` / `BarClock/Plugin.swift` / `CapsOverlay/Plugin.swift` / `ControllerMode/Plugin.swift` / `Dns/Plugin.swift` / `Launcher/Plugin.swift` / `Wallpaper/Plugin.swift` | pluginの入口ごとのhalfと所有物 |
| `AgentMonitor/SelfTestAgentMonitor.swift` / `CapsOverlay/SelfTestCapsOverlay.swift` / `ControllerMode/SelfTestControllerMode.swift` / `Dns/SelfTestDns.swift` / `Launcher/SelfTestLauncher.swift` / `Wallpaper/SelfTestWallpaperPanel.swift` | pluginのself-test |
| `BarClock/ClockItem.swift` | `.center`のclock |
| `BarClock/CalendarItem.swift` | `.body`のカレンダー |
| `BarClock/ClockStyle.swift` | clockのstyle定数とカレンダーの寸法 |
| `BarClock/ClockFormat.swift` | clock書式と月計算、notch・slot幅 (pure) |
| `BarClock/SelfTestClock.swift` | clock pluginのself-test |
| `Dns/BarDns.swift` | DNS切り替えとlatency実測 |
| `Dns/DnsHeadingItem.swift` | popupの`DNS`見出し |
| `Dns/DnsSectionItem.swift` | DNS provider card 3枚 |
| `Dns/EmbeddedBarAssets.swift` | Cloudflare/Googleのicon定数 (生成物) |
| `Launcher/LauncherArguments.swift` | 起動引数の分割とsocket pathの置換 (pure) |
| `Launcher/LauncherSettings.swift` | tap countごとの6 keyの読み取り |
| `ControllerMode/ControllerModeClient.swift` | controller companionへのsocket client |
| `ControllerMode/ControllerCardItem.swift` | controller mode card |
| `tests/RuntimeLatencyMonitor.swift` | CGWindowListによるframe cluster計測 |

### pluginを書く

pluginはdirectory 1つと、それが作るSwift module 1つである (directory名がmodule名)。barは`Sources/OverflowKit/Bar/`のcoreで、pluginではない。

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

#### 拒まれるもの

compilerが拒むもの。plugin moduleは`modules/api` (`OverflowKit`と`OverflowSelfTests`) だけに対してcompileされ、別のpluginのmoduleは`modules/plugins/`に置かれる。だから`Engine`をはじめkitのinternalな宣言は`import OverflowKit`の後にも存在せず (`cannot find type 'Engine' in scope`)、pluginが別のpluginをimportすることもできない (`no such module 'CapsOverlay'`)。`checkPhase`はこの2つと、`tests/fixture-plugin/`を`modules/api`だけに対してcompileすることを毎回確かめる。

textでしか閉じられないものを`tools/plugin-list.py --check`が両方のrootの全Swift fileに課す。

- `Plugin.swift`に`public final class Feature`は1つだけで、`OverflowPlugin`、`BarPlugin`、またはその両方にconformする。どちらにもconformしない`Feature`はfileとlineを添えて拒まれる
- `@testable`も`@_spi`も書かない (`OverflowKit`は`OverflowSelfTests`のために`-enable-testing`でcompileされるので、`@testable import OverflowKit`はinternalをすべて晒す)
- `audience`が`cli`の宣言 (`App`とそのmember) を書かない。CLIのentry pointで、compilerはpluginからこれを見せてしまう

pluginから見えるのは`tools/plugin-api.tsv`の`audience`が`plugin`の行だけ。この表は`OverflowKit`と`OverflowSelfTests`のpublicな宣言とpublicな型のmemberを1行ずつ並べたもの (`tools/plugin-api.py --write`) で、このrepositoryの2つのversion間でdiffすればそれがpluginへの移行costである。

build treeでは`tools/plugin-list.py --check`が選択の各名前を`plugins/<Name>`と`external/<Name>`の2つのrootで解決し、見つかったどちらにも同じ規則を課す。pluginを外すとmoduleごとlinkされないので、そのcommandはusageにもdaemonのdispatchにも現れない。

#### daemonが呼ぶ順

- `init(context:)`は`DaemonDelegate.init`で生成する。`context`は`config`、`host`、`settings`を持つ。pluginはここでchordを登録する
- `start()`は`applicationDidFinishLaunching`でlist順に1回ずつ
- `prewarm()`は起動0.1秒後
- `stop()`は`stopServices`でlistの逆順
- `reload(context:)`は`reload-config`のたび

commandは`static let commands: [PluginCommandSpec]`に`Feature.make("usage", on: Feature.self) { feature, args in ... }`で宣言する。名前は`usage`の先頭語で、`<plugin>:<verb>`である。`<plugin>`はpluginの公開名で、`tools/plugin-list.py`がmodule名から導く (`CapsOverlay`なら`caps-overlay`、`HTTPServer`なら`httpserver`)。`<verb>`は小文字・数字・`-`の空でない並び。coreのcommand名 (`status`など) に`:`はなく、pluginはそれを名前に使えない。daemonは`DaemonDelegate.init`で、まずinstall済みの各pluginの`commands`を`engine.add(command:owner:)`で`PluginCommands`へ登録し、それからどのpluginの`init(context:)`も`engine.serving(<plugin>)`のもとで呼ぶ。規則を満たさない名前と同じ名前の2回目の登録はstderrに1行 (plugin名・usage・規則) を出して拒まれ、pluginはそのcommandなしで動く。

chordも同じである。`init(context:)`の中で`context.host.add(chord: PluginChordSpec(keyCode:modifiers:request:isEnabled:))`を呼ぶ。`keyCode`はCarbonの`kVK_…`の値、`modifiers`は`ChordModifiers` (`command`、`alternate`、`control`、`shift`。eventのflagsとの完全一致)、`request`はそのchordが発火するcommand、`isEnabled`はlookupのたびに呼ばれる。既定のchord (`KeyBindings.default`)、英数key (key code 102。coreのmodal layer)、先に登録したpluginのあるchordは拒まれてstderrに1行 (owner、chord、規則。先に登録したpluginがある場合は両者のownerとcommand) を出し、pluginはそのchordなしで動く。構築の間以外の`add(chord:)`も拒まれる。lookupはuserの`[binds]`、pluginのchord、既定の順で、`[binds]`のcommand名にはinstall済みpluginの宣言したcommand名が使える (chordを持たないcommandも)。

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

floating windowはownerごとの主張である。`context.host.claimFloatingWindow(_:)`がそのpluginの名前でwindowをfloatingとして主張し、`releaseFloatingWindow(_:)`が自分の主張を外す。主張はpluginの`stop()`では外れず`start()`の後も残るので、外れるのはpluginが自分で外すときか、`releaseOwnedWindow(_:)`でそのwindowの全ownerの主張が落ちるときだけである。

#### barに表示するplugin

`Feature`が`BarPlugin`にもconformすると、`bar` processもそのpluginを構築する。contextは`BarContext`で、`settings`だけを持つ (engine・`host`はdaemonのもので、barは持たない)。

- `init(context:)`は`BarMain.run`が`Config.load`の後に合成根の順で構築する。`context.settings`は`[plugin.<name>]`のcursorである
- `makeItem(for:)`はslotごとに1回。`.center`と`.leading`はdisplayごとに1つ、`.body`・`.heading`・`.section`はpopupを開くたびに1つずつ
- `start()`はpanelを作った後、plugin順に1回ずつ
- `stop()`は逆向き

itemは`NSView`で、`extent` (`.center`・`.leading`・`.heading`・`.body`は幅、`.section`は高さ)、`onExtentChanged`、`popupTitle`、`press(_:at:)`、`shown()`、`hidden()`を持つ。`popupTitle`はpopupのtitle stripに出すiconとlabel (`PopupTitle`) で、既定はnil。popupのtitleは`.body` itemの`popupTitle`、なければ`.heading`・`.section` itemの順で最初の`popupTitle` (`PopupView.title`)。`extent == 0`のitemにはframeもpressも与えられないので、何も出さないpluginは0を返せばよい。`extent`が変わったら`onExtentChanged?()`を呼ぶと、そのsurfaceがlayoutし直される。displayの再構築 (画面の追加・削除) とpopupの開き直しでは`makeItem(for:)`をもう一度呼び、置かれていたitemには`hidden()`を呼んで手放す。`press(_:at:)`のpointはitem自身の座標で、stripは左右のclickを、popupは左clickだけを届ける。`.center`はdisplayのstrip中央に置かれ、plugin順で最初に返した1つだけが置かれる。そのframeへのpressがpopupの開閉handleで、`extent`はlabelのhit幅を2倍した値 (labelの左右に余白が付く)。`.body`はpopupの左columnで、popupの高さは`.body`があれば44ptのtitle strip + その`extent`、`.body`がなく`.section`だけならその積み上げで決まる (`BarGeometry.popupHeight`)。収まらない`.section`は置かれない。`.body`も`.section`も置かれないpopupは列を持たず、開かない。`.leading`列の右端は中央slotの左端 (notch画面はnotch左端との手前) から8pt内側。barは内蔵のitemを持たず、5つのslotはplugin順に、pluginのitemだけで埋まる。

commandはdaemonのinstanceで走るので、`BarPlugin`だけのpluginはcommandを持てない。`plugins = []`のbuildではbarにpluginのitemが1つも乗らず、stripは空で、中央slotも置かれないからpopupは開かない。既定のplugin順では`BarClock`が中央のclockとpopupのcalendar bodyを供給する。agent cardは`AgentMonitor`、DNS cardは`Dns`、controller cardは`ControllerMode` pluginにある。

#### repositoryの外のbar plugin

bar pluginも`pluginSources.<Name>`でrepositoryの外から渡せる。directoryの中身は`plugins/<Name>/`のpluginと同じで、`Plugin.swift`の`public final class Feature: BarPlugin`、その`BarItem` (`.leading`・`.heading`・`.section`のどれに置くかを`makeItem(for:)`が決める)、生成済みの`EmbeddedBarAssets.swift`である。`python3 embed-svg.py --write`は`plugins/`の下にしか書かない (外のdirectoryはoperatorのものだから触らない) ので、外のpluginは生成した`EmbeddedBarAssets.swift`を自分でcommitして持ってくる。`embed-svg.py --check`は`plugins/<Name>`がdirectoryでなければ`external/<Name>`を読むので、pluginを`plugins/`から外すtreeでは`TARGETS`からもその行を外す。`integrations/`は[「nix で使う」](#nix-で使う)のinstall ruleが`external/<Name>/integrations/`から`share/mac-overflow-overview/<Name>/integrations/`へ入れる。

#### self-test

self-testはpluginのdirectoryに置く自由関数 (`func name(_ test: inout SelfTest)`) で、`extension Feature: PluginSelfTests`の`static let selfTests: [SelfTestSuite]`に並べる。`--self-test`はcoreのsuiteの後にこれらを走らせる (`SelfTest.run(pluginSuites:)`)。pluginのdirectory内で`extension SelfTest`を書くと、そのblockは`OverflowSelfTests`に帰属し、pluginの型を使った時点で`OverflowSelfTests uses <Name>`としてlayer gateが落とす。

#### このrepositoryにpluginを足す

1. `plugins/<Name>/`を作り、`Plugin.swift`に`public final class Feature: OverflowPlugin`を書く (barに出すpluginは`BarPlugin`、両方に出すならその両方)。
2. `swift package purge-cache`を実行する。SwiftPMのmanifest cacheは`Package.swift`の内容でしか無効化されず、directoryの追加を見ない (nix buildは毎回評価するので不要)。
3. `python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift`で合成根を作り直してcommitする (選択なしなので`plugins/`の全directoryが乗る)。
4. `python3 tools/layer-gate.py` (`Plugins` rank。pluginは他のpluginを使ってはならない)、`python3 tools/plugin-list.py --check`、`swift build`で確かめる。
5. `plugins = []`と`plugins = [ "<Name>" ]`の両方でもbuildする。nix buildは`plugins`をunsetにすれば`plugins/<Name>/`を自動で選ぶ。

### 開発

#### self-testの実行

```bash
nix-build -E 'with import <nixpkgs> {}; callPackage ./pkgs/mac-overflow-overview.nix {}'
result/bin/mac-overflow-overview --self-test
```

`checkPhase`も`--self-test`を実行する。AXとScreenCaptureKitの実機挙動は手動確認である。installされたbinaryは、そのbinaryの`../share/mac-overflow-overview/AgentMonitor/integrations/pi-agent-state.ts` (installされたcopy) を読み、checkoutでは`plugins/AgentMonitor/integrations/pi-agent-state.ts`を読んでpi拡張の報告形式を確かめる。`--self-test`と`--bench`は`Sources/OverflowSelfTests/` (`OverflowSelfTests`) に入る。

#### runtime test

runtime regression testは実機とscreen unlockを要する。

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

いずれもscreen lock中はskip (exit 2) する。lock中もmodelは無傷で残る (`SessionSight`が盲目中の破壊を禁止する) ため、unlock後の追従を`runtime-recovery.sh`が、`prepare-restart`での再起動を跨ぐ構造の保持を`runtime-restart.sh`が検証する。`runtime-place-latency.sh`はkittyとkitten (remote control) を必要とし、複数monitor接続時は`--monitor DISPLAY_ID`で対象を選ぶ (2枚以上で省略するとexit 2)。予算はdefault 100msで`TILING_MS`で調整する。

#### 開発のloop

SwiftPMはpackage rootの上のdirectoryを見られないので、開発中は`plugins/<Name>`へsymlinkを張る。終わったらtracked fileを戻してsymlinkを外す。

```sh
ln -s ~/cfg/wm-plugins/Tabs pkgs/mac-overflow-overview/plugins/Tabs
python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift
swift package purge-cache && swift build && .build/debug/mac-overflow-overview --self-test
git checkout Sources/CLI/InstalledPlugins.swift && rm pkgs/mac-overflow-overview/plugins/Tabs
```

`plugin-list.py`は選択を渡さなければ`plugins/`の全directory (symlinkを含む) を選択として扱う。`Sources/CLI/InstalledPlugins.swift`はcommitされた生成物で、nix buildは毎回それを`plugins/`の内容と突き合わせてから、選択で上書きしたものをbuildする (2つ目のlistではない)。だからloopの最後の行で両方を戻し、tracked fileかsymlinkのどちらかを残すと`python3 tools/plugin-list.py --check`が落ちる。

Releaseはnixのcallだけで、どちらの経路でもこのrepositoryのtracked fileは編集しない。このrepositoryのcheckoutから自分のpluginだけをbuildして確かめるには次のようにする。

```sh
nix-build -E 'with import <nixpkgs> {}; callPackage ./pkgs/mac-overflow-overview.nix { pluginSources.Tabs = ./wm-plugins/Tabs; }'
result/bin/mac-overflow-overview usage
result/bin/mac-overflow-overview --self-test
```

`python3 tools/concurrency-warnings.py --out DIR`は`-strict-concurrency=complete`で`-emit-sil -wmo`をcompileし、診断を行・ファイル・summaryに分ける (`-typecheck`はSILの隔離検査を飛ばすので使わない)。`@MainActor`などの注釈はまだ足していない。

#### gate

`checkPhase`は次のgateを走らせる。

- `python3 tools/layer-gate.py`はmoduleごとのSILと各ファイルが書いた型名からディレクトリ間の参照を読み、層順序 (`Model`, `Support`, `Spaces`, `Windows`/`Persistence`/`Slide`, `Contract`, `Bar`, `Engine`, `UI`, `Daemon`/`OverflowSelfTests`, `Plugins`, `CLI`) の上向き参照が`tools/layer-baseline.tsv`に載った対以外にないことを確かめる。`Plugins`は`plugins/`の各ディレクトリが入る予約rankで、pluginが別のpluginを名指すと`plugin A uses plugin B`として落ちる。載った対が解消されたら行を消す。毎回、`Model/`に`Engine`を書き足したコピー、`Model/`に`CapsOverlay.Feature`を書き足したコピー、`Wallpaper/`に`CapsOverlay.Feature`を書き足したコピーをgateが拒むことも確かめる。
- `python3 tools/readme-tables.py --check`は構成の表が`Sources/`と`plugins/`と`tests/`の全ファイルを1回ずつ挙げ、設定キーの表が`Config.swift`のキーと`plugins/`の`PluginSettings` accessor呼び出しのkeyと一致し、`--list KEY --config DIR`がそのkeyを読む製品fileを出し、READMEのリンクが解決し、READMEが61440 byte以下であることを確かめる。設定キーの表は`--write --config DIR` (DIRは`tools/config-usage.py --out`の出力) で作り直す。
- `python3 tools/nix-settings.py --check`は`tools/nix-settings.py --write`が`Config.swift`のキー表と`plugins/`のaccessorから`pkgs/mac-overflow-overview-settings.nix`を作る。keyを足すとき、defaultや範囲を変えるとき、pluginを足すときに生成し直し、作り直したmoduleがcommitされたfileと違えば落ちる。
- `python3 tools/config-render-check.py`は`tests/nix-config-fixture.nix`の`settings`をrenderして`SelfTestConfigRender.swift`のliteralと突き合わせ、`refused`の2つがkeyのpathを含む評価errorで落ちることも確かめる。`--write`がliteralを書き直す。`nix-instantiate`を要るのでlocal gateである。
- `python3 tools/apple-api.py --check`はSDKの定数ごとに受け持ちが1つあり、`handled`の証拠のfileがその定数を使い、`covered`の先が`handled`で、製品fileがSDKの値を文字列で書き直さないことを確かめる。SDKが変わったら`--update`が定数を写し直す。毎回、受け持ちの行を1つ消したコピーを拒むことも確かめる。
- `python3 tools/plugin-api.py --check`は`tools/plugin-api.tsv`をtext走査で作り直して突き合わせ (`--write`で書き直す)、`modules/api`だけに対して`Engine`、`DaemonMain`、plugin moduleを名指す3つのprobeが拒まれ、`tests/fixture-plugin/`がcompileできることを確かめる。
- `python3 embed-svg.py --check`はpluginの`Assets/*.svg`とcommitされた`EmbeddedBarAssets.swift`を`plugins/<Name>`、なければ`external/<Name>`で比べる。
- `python3 tools/window-managers.py --check`は3つのTSVから`docs/other-window-managers.md`の表と対比図5枚を作り、一致を確かめる。`--write`が作り直す。
- `python3 tools/diagrams.py --check --pele PATH`は`docs/diagrams/*.mmd`を描いたSVGがsourceと一致し、`docs/*.md`が全SVGを表示することを確かめる。`--write`が描き直し、peleは`tools/pele.nix`でbuildする。

`tools/window-managers.py --verify-source <project>=<dir>`は`path:line`がそのcommitのtreeにあることを確かめる。

### Apple の API との対応

Appleがwindow managerのために用意した定数の一つ一つに、WMの受け持ちを対応させる。`tools/apple-api-dispositions.tsv`が各定数に`handled` (製品fileが使う)、`covered` (同じ状態を別の定数で受ける)、`excluded` (規則と理由) のどれかを1つ与える。SDKが宣言しないのにsystemが出す名前とSDKにないsubroleの文字列は`tools/apple-api-undeclared.tsv`に、非公開の関数は`tools/apple-api-private.tsv`に置く。XcodeのSDKが変わったら`tools/apple-api.py --update`がSDKのheaderから`tools/apple-api-sdk.tsv`を写し直し、増えた定数と減った定数を出力するので、増えた分に受け持ちを書く。

現在の数は`python3 tools/apple-api.py --check`が出す (547定数、55 handled、25 covered、467 excluded)。

### 設計

Appleのwindow serverとそのAPIに対するこのWMの位置づけ、入力からframeまでの流れ、windowの採用と破棄、workspaceの切替、focusのintent (それぞれTLA+ modelのstate chart付き)、pluginの一生、nix build、注意点は[設計](docs/design.md) (英語) にある。図は`docs/diagrams/*.svg`である。AeroSpace、yabai、rift、yashikiが同じchannelをどう使っているかとの対比は[対比](docs/other-window-managers.md) (英語) にある。
