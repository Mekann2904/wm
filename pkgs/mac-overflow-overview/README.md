# mac-overflow-overview

macOSのtiling window managerである。Hyprlandのoverflow-columns pluginと同じlayout modelを、Accessibility APIと画面外駐機による仮想workspaceで実装する。SIPは無効化しない。複数displayはfixtureで検証済みで、実機受入とsafe parkingは未完了である。

- 使う: このREADME (`nixで使う`、`コマンド`、`設定キー`、`入力`)
- 作る: [開発](docs/development.md) (build、test、gate、pluginの書き方、構成)
- 設計: [設計](docs/design.md) (英語)。AeroSpace・yabai・rift・yashikiとの対比は[対比](docs/other-window-managers.md) (英語)

## nixで使う

`pkgs/mac-overflow-overview.nix`が入口である。pluginのfileは自分のrepositoryに置き、そのdirectoryを属性名込みで渡す。

```nix
moo = pkgs.callPackage ./pkgs/mac-overflow-overview.nix {
  pluginSources.Tabs = ./wm-plugins/Tabs;
  extraFrameworks = [ "CoreImage" ];
  settings = {
    core.visible-columns = 3;
    core.panel.apps = [ { bundle-identifier = "com.vivaldi.Vivaldi"; launch-argument = "--app=panel"; } ];
    binds."cmd+shift+h" = "move left";
    plugin.wallpaper.directory = "~/Pictures";
  };
};
```

| 引数 | 内容 |
|---|---|
| `plugins` | linkするpluginのlist。unsetなら`plugins/`の全directoryと`pluginSources`の全属性名 (それぞれsort順) をlinkする。`plugins = [ "Dns" "ControllerMode" ]`はその並びで選び、このとき`pluginSources`の名前はすべてlistに入れていなくてはならない。`plugins = []`はcoreだけでbuildする (status barのhostも入らない) |
| `extraFrameworks` | 各名前がpluginのcompile行とlink行に`-framework <name>`として乗る。他のescape hatchはない |
| `settings` | [nixの`settings`引数](#nixのsettings引数)。`null`ならbuildの出力をそのまま返す |

- `pluginSources.<Name>`はpluginのSwift fileを置いたdirectory (または`$out`がそれであるderivation)。名前は属性名で、store pathの末尾ではない。Swiftのidentifier (`[A-Za-z_][A-Za-z0-9_]*`) でなければならず、coreのunit名 (`Model`、`Engine`など)、予約名 (`OverflowKit`、`OverflowSelfTests`、`mac-overflow-overview`)、このrepositoryの`plugins/`にあるdirectory名 (`ActiveBorder`、`AgentMonitor`、`BarClock`、`CapsOverlay`、`ControllerMode`、`Dns`、`InputProfile`、`Launcher`、`Maximize`、`Transitions`、`Wallpaper`、`Zen`) は使えない。

`settings`を渡すと、出力の`bin/mac-overflow-overview`は`--config <storeのconfig.toml>`を先頭に付けてbinaryを起動するwrapperになる。設定を変えると、そのwrapperと`config.toml`だけがbuildし直る。

pluginが`integrations/`を持つと、`share/mac-overflow-overview/<Name>/integrations/`に入る。`AgentMonitor`のpi拡張 `pi-agent-state.ts` は`~/.pi/agent/extensions/`へ置く (現在のfile名は`mac-bar-agent-state.ts`)。

nixは評価の時点で、buildの前に次を拒む。

```text
pluginSources name '9Tabs' is not a Swift identifier
pluginSources names Tabs, which is not in plugins
plugin CapsOverlay exists as both a built-in and an external source
pluginSources.Tabs is neither a path nor a derivation
```

### 有効化する

権限は手動で付与する。AeroSpaceとは同時には稼働できない。

1. System Settings > Privacy & Security > Accessibilityで、登録した`mac-overflow-overview-host.app`へ許可する。
2. 初回の`overview on`が要求するScreen Recordingを許可する。拒否中は、overviewは空で開かずにIPC errorを返す。
3. 初回の壁紙適用が要求するAutomation (System Events) を許可する。拒否中は適用が`daemon.log`に記録されるだけで、他の機能には影響しない。
4. `mac-overflow-overview status`で`accessibilityTrusted`と`screenCaptureAuthorized`が`true`になることを確かめる。

broker appのbundle identifierと署名はdaemonのderivationから分かれている。だから、rebuildでAccessibilityの許可を付け直す必要はない。

## コマンド

`mac-overflow-overview usage`が全commandを出す。主なcommandは次のとおりである。

| command | 内容 |
|---|---|
| `daemon`、`bar` | daemon本体とstatus bar (別process。`bar`はpluginを1つでもlinkしたbuildのみ) |
| `status` | 接続、権限、設定のissue、frameの書き込み状況 |
| `focus <left\|right\|up\|down\|window-id>` | focusを動かす |
| `move <left\|right\|up\|down>` | windowを動かす |
| `workspace <next\|prev\|N> [--monitor DISPLAY_ID]` | workspaceを切り替える |
| `move-node-to-workspace <N\|next\|prev> [--follow]` | windowを別のworkspaceへ移す |
| `pan <+N\|-N>` | 横にpanする |
| `columns <2\|3\|4\|next\|prev>` | 表示するcolumn数を変える |
| `fullscreen [toggle\|on\|off]` | maximize。`Maximize` pluginのcommand (coreの名前のまま) |
| `overview <toggle\|on\|off>` | overview |
| `close` | focused windowを閉じる |
| `panel <toggle\|on\|off\|next\|prev>` | side panel |
| `zen <toggle\|on\|off\|swap window-id>` | zen mode。`Zen` pluginのcommand (coreの名前のまま) |
| `reload-config` | 設定を読み直す |
| `prepare-restart` | 再起動の前に駐機windowを元に戻す |

pluginのcommandは`<plugin>:<verb>`である (`caps-overlay:toggle`、`wallpaper:toggle`、`launcher:double-tap`)。coreのcommand名に`:`は含まれない。`fullscreen`、`zen`、`measure-corners`はcoreからpluginへ移ったcommandで、`:`なしの名前のまま出す。`plugins`から外すとそのcommandは`unknown command`になる。

どのcommandも先頭の2引数を`--config PATH`として受け取る。`PATH`を読むのは`daemon`と`bar`だけである。`--config`は先頭でのみ読み、`PATH`なしの`--config`はusage行をstderrに出してexit 2する。

daemonは`~/Library/Application Support/mac-overflow-overview/`を使う。

- `ipc.sock`: CLIとのsocket
- `state.json`: workspaceの状態 (daemonが自動で保存・復元する)
- `daemon.log`: stderrのredirect (4 MB上限)
- `trace.log`: AX書き込みのlatency (`trace.enabled` という空のfileで有効化。8 MBずつ3世代)
- 設定: nixのwrapperが`--config`で指す`config.toml`。`--config`なしで起動したときは`~/.config/mac-overflow-overview/config.toml` (開発用)

## 設定キー

キーと、そのキーが書くfieldを読む製品fileの数である。`*`はsection全体を受理するentryである。

<!-- config-keys -->
| キー | フィールド | 読む製品ファイル数 |
|---|---|---|
| `animation.duration-ms` | `animationDurationMs` | 5 |
| `border.active-angle` | `border.activeAngle` | 1 |
| `border.active-color` | `border.activeColor` | 2 |
| `border.active-color-secondary` | `border.activeColorSecondary` | 1 |
| `border.corner-radius` | `border.cornerRadius` | 1 |
| `border.corner-radius-overrides*` | `border.cornerRadiusOverrides` | 1 |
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
| `plugin.active-border.glow-color` | `ActiveBorderSettings.glowColor` | 1 |
| `plugin.active-border.glow-radius` | `ActiveBorderSettings.glowRadius` | 1 |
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
| `plugin.zen.width-fraction` | `ZenSettings.widthFraction` | 1 |
| `visible-columns` | `visibleColumns` | 2 |
<!-- /config-keys -->

sectionは、root (最初のheaderの前) と、coreの`[layout]` `[animation]` `[overview]` `[capture]` `[border]` `[border.corner-radius-overrides]` `[panel]` `[panel.app.<name>]` `[zen]`、`[binds]`、pluginの`[plugin.<name>]`である。

`animation.duration-ms = 0` (既定) なら、AeroSpaceと同じく切替が即時である。`overview.sidebar-background`はoverviewのdisplay列の背景色で、既定は`#141414` (`#rrggbb`か`#rrggbbaa`) である。

parseは寛容である。悪い行 (parseできない行、未知のkey、型に合わない値、範囲外の値) はそのkeyだけを既定に戻し、`line N, [section]: ...`のissueを1つ出す。残りの行は適用する。issueは`daemon.log`と`status`の`configIssues`に出る。

`[plugin.active-border]`はtiling中のfocused windowの枠を描くpluginの設定である。`glow-color` (既定は空でhaloはoff) と`glow-radius` (既定は10) を持ち、`plugins`から外すと枠は描かれない。この2つのkeyは以前`[border]`にあった。移行は`[border]`の2行を`[plugin.active-border]`へ書き換えるだけで、既定値も見た目も変わらない。`[border]`の側には残っていないので、そのまま置くと`unknown key`のissueが出る。

`[plugin.<名前>]`はそのpluginだけが読む。pluginが読まなかったkeyは`key `x` was not read`、installしていないpluginのsectionは`section [...] belongs to no installed plugin`になる。`[bar]`はどのpluginのものでもないので、同じ報告になる。

### `[binds]`

`[binds]`は`chord = command`の行を並べる。chordは`cmd`、`ctrl`、`opt`、`shift`を`+`でつないでから1つのkey名へつなぐ (修飾子なしでもよい)。commandはcoreのcommand名か、install済みpluginの`<plugin>:<verb>`とその引数である。`none`はそのchordの割り当てを消す。

```toml
[binds]
"cmd+shift+h" = "move left"
cmd+q = none
caps-lock = "caps-overlay:toggle"
code:76 = "zen toggle"
```

lookupはuserの`[binds]`、`input-profile`のchordの順である。parseできないchordとinstallしていないcommandはissueになってその行が捨てられ、そのchordにはpluginのchordが適用される。coreの既定chord表は空なので、`input-profile`を入れていないbuildでは`[binds]`だけがchordを持つ。

### nixの`settings`引数

`settings`は`core`、`binds`、`plugin`の3つからなる。他のtop-levelの属性は`The option `<name>' does not exist`で落ちる。

- `core`はこのREADMEのkeyである。sectionは`core.<section>.<key>`で、root sectionのkeyは`core`の直下に置く (`core.visible-columns`)。dotを含むsectionは引用符で書く (`core."border.corner-radius-overrides"."com.apple.Safari" = 12`)。`[panel.app.<n>]`は`core.panel.apps`の属性集合のlistで、並び順に`[panel.app.1]`、`[panel.app.2]`になる。
- `binds`はchord textからcommand textへの属性集合である。
- `plugin`はplugin名から、そのpluginのkeyへの属性集合である。このrepositoryのpluginのkeyはschemaが検証する。外部のpluginのsectionは属性集合であればそのままrenderする。

値は`Config.parse`が受理する形で書く。booleanは`true`/`false`、数はnixが出す文字列、文字列とpathは`"`で囲む、listは`["a", "b"]`である。TOMLのbare keyに書けないkey名とchord (`cmd+shift+h`、`com.apple.Safari`) は引用符で囲む。

nixはbuildの前に全optionの値を評価する。未知のkeyは`The option `core.visible-column' does not exist`、型の違う値は`A definition for option `core.visible-columns' is not of type `integer between 2 and 4 (both inclusive)'`で落ちる。どちらもkeyのpath付きである。

wrapperは`--config`を毎回のcommand lineの先頭に置く。変えた設定は次のdaemonの起動から効く。動いているdaemonは起動時の`config.toml`を読み続けるので、切り替えは再起動である。

## 入力

HyprlandのSuperをmacOSのCommandへ写している。OptionはHyprlandのAltに当たる。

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

既定のchordの全体は`input-profile` pluginの表 (`plugins/InputProfile/ProfileChords.swift`) にある。どのchordも`[binds]`で差し替えられ、pluginを入れなければ1つも効かない。

Optionは、0.3秒以内に押して離すと1 tapである。2回tap、3回tapを`launcher` pluginが受け取る (`launcher`の節)。長押しと、Optionを修飾子に使ったchordはtapに数えない。

key名は`a`…`z`、`0`…`9`、`space`、`tab`、`return`、`delete`、`escape`、`help`、`home`、`end`、`page-up`、`page-down`、`forward-delete`、`left`、`right`、`up`、`down`、`f1`…`f20`、`grave`、`minus`、`equal`、`left-bracket`、`right-bracket`、`backslash`、`semicolon`、`quote`、`comma`、`period`、`slash`、`caps-lock`である。それ以外のkeyは`code:<n>`で書く。

## Status bar

`mac-overflow-overview bar`がstatus barを描く。daemonとは別processなので、barのcrashはlayoutに影響しない。barのhostはpluginを1つでもlinkしたbuildにだけ入り、`plugins = []`のbuildでは`bar`はunknown commandになる。

- **表示**: 各displayの上端に透明なstripを置く。高さはnative menu barと同じ57 ptである。中央に`bar-clock`のclock (`%Y/%m/%d %H:%M:%S`) がある。その左にagentのcard列 (Pi/Codexの稼働状況) が右揃えで並ぶ。
- **click**: clockをclickするとpopupが開く。popupの左は`bar-clock`のcalendarで、右にはcontroller cardとDNS cardが乗る。popupの外をclickすると閉じる。DNS cardは`networksetup`でCloudflare/Google/DHCPを切り替え、切り替えた後に読み戻した状態と実測latencyを表示する。
- **agent card**: pi拡張 `pi-agent-state.ts` が報告するlifecycleを最初に使い、報告のないpiはsession fileの末尾から判定する。`[plugin.agent-monitor] remote-hosts`にSSH先を挙げると、同じ拡張がremoteのrecordも書き、barは常時ssh接続で受け取る。

## plugin

同梱するpluginは9つで、nixの`plugins`引数がbuild時に選ぶ。

| 公開名 | half | 何をするか | 設定キー |
|---|---|---|---|
| `active-border` | daemon | tiling中のfocused windowの枠と角丸・glow | `glow-color`、`glow-radius` |
| `agent-monitor` | bar | Pi/Codexのcard列 | `remote-hosts` |
| `bar-clock` | bar | stripのclockとpopupのcalendar | なし |
| `caps-overlay` | daemon | Caps Lockのoverlay | `enabled`、`bundle-identifier`、`launch-argument` |
| `controller-mode` | bar | controller companionのmode card | なし |
| `dns` | bar | DNSの切り替えとlatency | なし |
| `input-profile` | daemon | 既定の67 chord、英数長押しのmodal layer、Option+wheel/click | なし |
| `launcher` | daemon | Option tapでappを起動 | 6 key (下) |
| `wallpaper` | daemon | 壁紙picker (左端のstrip) | `directory` |

pluginの設定は`[plugin.<公開名>]`に置く。既定のplugin順はmodule名のsort順で、`ControllerMode`のcardが`Dns`のcardの上に立つ。`plugins = [ "Dns" "ControllerMode" ]`で順を固定できる。

### launcher

Optionを2回tap、3回tapするとappを起動する。tap countごとに`bundle-identifier`、`argument`、`no-match-argument`を持つ。空の`bundle-identifier`はそのcountを無効にする。

`argument`は空白で区切ってappへ渡す。`unix:<directory>/<pattern>`の形の語は、そのdirectoryで`<pattern>`に一致するsocketのうち最新のものの`unix:` pathに置き換わる (`*`は1つまで)。一致がなければ`argument`全体が`no-match-argument`になり、これが空なら起動しない。

```toml
[plugin.launcher]
double-tap-bundle-identifier = "net.kovidgoyal.kitty"
double-tap-argument = "@ --to unix:/tmp/mykitty-* launch --type=os-window --cwd=current"
double-tap-no-match-argument = "--single-instance"
triple-tap-bundle-identifier = "com.vivaldi.Vivaldi"
triple-tap-argument = "--new-window"
```

この例では、kittyが動いていれば今のdirectoryで新しいOS windowを開き、動いていなければkittyを起動する。`mac-overflow-overview launcher:double-tap`でも同じ起動ができる。

## 制約

- Swift 5.10 + apple-sdk_14でbuildする。
- 3本指swipeの横取りはmacOSが許さないので、再現しない。
- 駐機は所属monitorのcorner単位である。横並びのmulti-monitorでは、隣のmonitorに駐機windowの本体が見える。単体monitorでは問題にならない。
- 駐機windowはMission ControlとCmd+Tabに現れ続ける。
- native fullscreenのappは本物のSpaceを作るので、管理外である。
- native Space (仮想デスクトップ) とは、(display, native Space) ごとに独立したworkspace群を持って併用する。SIPを無効化しないCGSの読み取り専用SPIを使う。focus flipは所有権を変えない。windowを別displayの別のSpaceへ移動したことにしてpanel採用する機能はない。Mission Controlでの未観測の移動は所属を解決できず、元のcontextに残る。永続化は同じWindowServer lifetime内の可視・休眠contextだけを対象とする。
