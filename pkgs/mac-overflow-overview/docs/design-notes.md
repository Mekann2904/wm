# mac-overflow-overviewの設計記録

このfileは`mac-overflow-overview`の設計の理由を置く。READMEは引くための事実を置く。各節は、現在のcodeの動作 (`path:line`は`pkgs/mac-overflow-overview/`からの相対path) 、維持すべき規則、経緯の順に書く。実測の数値は当時のtraceによる。

## 節の一覧

- layoutとpublication
  - [適用frameの整列とpanの一致](#適用frameの整列とpanの一致)
  - [layout publication (描画管理)](#layout-publication-描画管理)
  - [ウィンドウの余白と枠 (Hyprland gaps/border parity)](#ウィンドウの余白と枠-hyprland-gapsborder-parity)
  - [corner駐機の座標](#corner駐機の座標)
  - [maximize (Hyprland `fullscreen` mode 1 parity)](#maximize-hyprland-fullscreen-mode-1-parity)
  - [サイドパネル](#サイドパネル)
  - [zen mode](#zen-mode)
  - [caps overlay](#caps-overlay)
- plugin
  - [plugin を unit にする](#plugin-を-unit-にする)
  - [plugin の名前と command と chord](#plugin-の名前と-command-と-chord)
  - [設定の寛容な読み込み](#設定の寛容な読み込み)
  - [keymap の表](#keymap-の表)
  - [floating window の所有と desktop image の sampling](#floating-window-の所有と-desktop-image-の-sampling)
- overviewとdrag
  - [overview描画とdrag配置予覧](#overview描画とdrag配置予覧)
  - [overviewのcard列とworkspace生成](#overviewのcard列とworkspace生成)
- windowの作成、破棄、dragの解釈
  - [windowの作成、破棄、dragの解釈](#windowの作成破棄dragの解釈)
  - [kittyのfocused-window書き込みの黙殺](#kittyのfocused-window書き込みの黙殺)
- workspace切替
  - [animation中のイベント経路のgate](#animation中のイベント経路のgate)
  - [workspace切替の追従性と詰まり](#workspace切替の追従性と詰まり)
  - [ワークスペース切替の変な拡大縮小と再レンダリング](#ワークスペース切替の変な拡大縮小と再レンダリング)
- 永続化
  - [daemon再起動での状態維持 (state persistence)](#daemon再起動での状態維持-state-persistence)
- monitor
  - [外部ディスプレイへの配置](#外部ディスプレイへの配置)
  - [列数 (Cmd+Option+2/3/4) のディスプレイ単位化](#列数-cmdoption234-のディスプレイ単位化)
- 遅延
  - [表示までの遅延](#表示までの遅延)
  - [panelの再利用とprewarm](#panelの再利用とprewarm)
  - [main threadからのAX呼び出しの退避](#main-threadからのax呼び出しの退避)
  - [100ms応答・単一publication契約](#100ms応答単一publication契約)
- メモリ
  - [メモリ内訳と壁紙decodeの統合](#メモリ内訳と壁紙decodeの統合)
- tiling
  - [自動タイリングの信頼性 (実測で確認した修正込み)](#自動タイリングの信頼性-実測で確認した修正込み)
- 入力の経路
  - [入力の経路](#入力の経路)
  - [グローバルコマンドのポインタールーティング](#グローバルコマンドのポインタールーティング)
- barと壁紙
  - [Status barの設計](#status-barの設計)
  - [壁紙picker](#壁紙picker)
  - [solid-black mode](#solid-black-mode)
- buildとtest
  - [self-test の隔離](#self-test-の隔離)
  - [`OverflowKit`の`-enable-testing`のcost](#overflowkitの-enable-testingのcost)
  - [回帰testの内容](#回帰testの内容)
  - [runtime-place-latency.shの計測](#runtime-place-latencyshの計測)

## 適用frameの整列とpanの一致

`Engine.alignBoxPreservingSize` (`Sources/OverflowKit/Engine/Engine.swift:483`) は、frameの位置とsizeを別々に丸める。Hyprland pluginの`Model.alignBoxToPixels` (`Sources/OverflowKit/Model/Model.swift:917`) は左右の端を独立に丸める。端を独立に丸めると、gapありの等分幅 (497.5pxなど) がslot依存の整数幅になる。slot 0は498、slot 1は497である。panのたびにwindowが1px resizeされ、terminalが全内容を再描画する。2026-08-20の実測では、1710pxの画面で853と852が反転した。sizeを丸めればwindow frameはslotによらず一定で、moveだけのpanでは再描画が走らない。右端のcolumnは最大で (column数 - 1) pxだけworkAreaを超える。

panのpage選択は`Model.pageAtViewport` (`Sources/OverflowKit/Model/Model.swift:859`) のanchor snapと同じである。pageを選べない場合は (手動splitで、交差するcolumn数が表示数を下回る場合) 、最初に交差するcolumnへflushさせ、左端がcolumnの途中で切れないようにする。`pan +N`と`pan -N`は`Engine.pan(monitorID:direction:steps:)` (`Sources/OverflowKit/Engine/EngineNavigation.swift:312`) の`steps`引数で、1回のmutationとして適用される。

経緯。2026-08-20に、端の独立丸めから位置とsizeの独立丸めへ変えた。同日に、pageの選択と`steps`の適用をpluginと同じにそろえた。

## layout publication (描画管理)

`LayoutPublicationCoordinator` (`Sources/OverflowKit/Engine/LayoutPublication.swift:29`) は、Hyprland plugin 33b384aの同名のclassからgeneration規律だけを移植したものです。compositorのtransaction経路は移植していない。macOSにはAXへの一括適用APIがないからです。

- animated relayout、workspace切替、panは、開始時に`LayoutGenerationSequence` (`Sources/OverflowKit/Engine/LayoutPublication.swift:17`) からgenerationを受け取り、`Animator`のanimationに携帯させる。
- animationの完了は`LayoutGenerationSequence.complete` (`Sources/OverflowKit/Engine/LayoutPublication.swift:45`) が判定する。自然完了は`.committed`、supersedeと即時snapは`.cancelled` (`:6-7`) である。
- 判定は3つある。`.commit` (`:13`) はそのpublicationのtargetが適用された状態なので、settle pass (park、relayout、raise) を走らせる。`.fallback` (`:14`) は最新のpublicationが中断された場合 (reload-configなどの即時snap) なので、全体をsettleする。`.ignore` (`:12`) はsupersede済みの旧publicationの完了なので、何もしない。
- durationが0でも、publicationは必ず1回だけcompleteする。`Animator`が即時のcommitted完了をscheduleする。beginしたgenerationとcompleteは1対1になる。

経緯。以前は、supersedeされたanimationの完了にも無条件でpark、relayoutAll、raisePassを実行していた。連続操作中に、進行中のslideへ目標frameの書き込み、駐機、z-order操作が割り込むglitchがあった。`.ignore`の判定で解消した。

## ウィンドウの余白と枠 (Hyprland gaps/border parity)

余白。Hyprlandは`Space::recheckWorkArea`で`general:gaps_out`分だけtilingのwork areaを内側へ縮め、pluginのalgorithm全体がそのboxに対して動く。macOS版は`Engine.tilingArea(for:)` (`Sources/OverflowKit/Engine/Engine.swift:410`) が同じ規則を持つ。keyは`[layout] inner-gap` (window間、Hyprlandの`gaps_in`) と`[layout] outer-gap` (work areaの縁、`gaps_out`) の2つで、`Sources/OverflowKit/Support/Config.swift:226-227`が定義し、`:446-447`が0以上を検証する。windowの配置もoverviewのcardも同じgeometryになる。`Engine.layoutGeometry` (`Sources/OverflowKit/Engine/Engine.swift:451`) のboxはpluginの`geometryFor(state, Box{0,0,w,h})`と同じcontent-relativeの座標で、screen座標への変換 (frameの書き込み、drop indicator、再構築) だけがtiling areaの原点を加算する。corner駐機 (`Sources/OverflowKit/Engine/Parker.swift`) とdrag判定は、生のworkAreaを使う。

枠。macOSは他のprocessのwindowの内容をcompositeできない。枠はringであって内容ではないので、座標はdaemonが把握している。overviewは各previewにpluginと同じ位置に枠を描く。`[border]`のkeyは`Sources/OverflowKit/Support/Config.swift:228-235`の8つである。`size`、`active-color`、`active-color-secondary`、`active-angle`、`inactive-color`、`corner-radius`はHyprlandの`border_size`、`col.active_border`、`col.inactive_border`に対応する。既定値は`Sources/OverflowKit/Support/Config.swift:16-23`にある。`size`は3pxで、Hyprlandの2pxより1px太い。他のappのwindowに重ねるringは、compositor内の同じ幅のborderより細く見えるからである。activeは45°で`#7aa2f7`から`#bb9af7`へのgradient、inactiveは`#292e42`である。`glow-color`と`glow-radius`はHyprlandにない追加で、focused windowのringのまわりにblurのhaloを溢れさせる。`glow-color`が空文字 (既定) なら無効である。

overviewのpreviewは常にflatである。focused windowだけがactiveのgradientで、他はinactive色である。選択枠はpluginの`renderSelection`と同じactive色で、幅は`max(2, round(size * scale))` (`Sources/OverflowKit/Support/OverviewAppearance.swift:21`) である。

## corner駐機の座標

macOSのWindowServerは、windowを完全に画面外へ動かそうとすると大きな可視のsliverを強制する。2026-08の実測では、左右は40px、下は28pxであった。AeroSpaceと同じく、bottomのcornerと1ptだけ交差する座標に置く。`Sources/OverflowKit/Engine/Parker.swift:10-22`が座標を出す。左下は`(left - width + 1, bottom - 1)`、右下は`(right - 1, bottom - 1)`である。cornerは`ParkCorner` (`Sources/OverflowKit/Contract/Parking.swift:1-3`) が選ぶ。完全に外へ押し出して、40×28ptのclampを誘発してはならない。

- 横panはHyprlandの`windowsMove`と同じ横glideでanimationする。`Engine.panSlidePlan` (`Sources/OverflowKit/Engine/EngineSlide.swift:57`) は、進入するcolumnを進行方向のside edgeに1ptだけ交差する位置へ置いてから横へ滑らせる。退場するcolumnは反対側のside edgeの1px stripまで滑る。publication完了のsettleがcorner駐機のframeを書く。cornerもstripも1ptのsliverなので、両者の間の移動は視認できない。cornerを直接endpointにすると、下の角から斜めに出入りする。
- workspaceの端を越えるcrossは、workspace切替と同じ縦slideでpublishする。
- 3列や2列の表示で、focusedのtiled windowが新しいpageの外へ出たときは、cornerに隠れたwindowをmacOSのkey windowのまま残さず、新しいpageのanchorへfocusを移す。`Engine.panFocusHandoffNeeded` (`Sources/OverflowKit/Engine/EngineFocus.swift:565`) が判定する。両方のpageに残るwindowのfocusは維持する。
- viewportはcolumn幅の倍数へsnapする。clampされた座標から復帰するときにviewportが40pxずれると、左端に隙間ができて、前のcolumnが覗く。
- focused windowは必ずrevealする。macOSは新規windowを最前面に置き、AXに下げるAPIはない。revealはpublication時の`Engine.selectFocusedPage` (`Sources/OverflowKit/Engine/EngineFocus.swift:464`) に集める。`.focused` eventのacknowledgeでは即時revealしない。echo抜けでviewportが引き戻されるからである。

`AXRaise`は条件付きで使う。`FocusArbiter.raiseEligible(assignedIndex:activeIndex:)` (`Sources/OverflowKit/Engine/FocusArbiter.swift:126-129`) は、windowがactive workspaceに割り当てられているときだけraiseを許す。同じappの複数のwindowへ無条件に`AXRaise`を実行すると、model上のfocused IDが変わらなくてもWindowServerのkey windowが瞬時に切り替わり、入力途中のkey eventが別のwindowへ送られる。zen modeは、panelをzen windowの上へraiseする (`Sources/OverflowKit/Engine/EngineZen.swift:34-47`)。`AXMinimized`は読み取りだけに使う (`Sources/OverflowKit/Windows/AXKernel.swift:247`)。`AXMinimized`による隠蔽は往復250〜275msのanimationが付き、100msの切替を損なうので採用しなかった (2026-08の実測)。focusの追従と2秒周期のreconcile (`Sources/OverflowKit/Engine/Engine.swift:355`) で、最前面のwindowは常に画面内に残る。

経緯。2026-08-20にcorner駐機を導入し、旧raise passとz-orderの自己修復をやめた。その後に、raiseは`FocusArbiter`の条件付きに変わり、zen modeがpanelのraiseを追加した。

## maximize (Hyprland `fullscreen` mode 1 parity)

`fullscreen`コマンド (Option+F、`mac-overflow-overview fullscreen [toggle|on|off]`) は、Hyprlandの`hl.dsp.window.fullscreen({ mode = 1 })` (maximize) を再現する。Hyprlandではmaximizeはcompositor coreの担当で、pluginはlayoutを提供するだけである。macOS版ではengineがcoreの分も持つ (`Sources/OverflowKit/Engine/EngineMaximize.swift`)。

- frame。最大化したwindowのscreen上のboxは常にtiling areaである。`Engine.resolveTargetBoxes` (`Sources/OverflowKit/Engine/Engine.swift:497`) はそのwindowのboxだけを差し替える。model上のcolumn slotは保持されるので、pan、column数の変更、隣のwindowの移動は裏でreflowし続ける。
- workspaceに1個。別のwindowをmaximizeすると、既存のmaximizeは自動で解除される。解除時はslotのcolumn boxを再publishして元に戻す。状態は`WorkspaceState.maximized` (`Sources/OverflowKit/Spaces/WorkspaceStore.swift:9`) で、state.jsonに保存して復元する (`:177`)。`status`の各workspaceに`maximized`として出る。
- focus lock。最大化中は、方向focus、follow-mouse、pan後のfocus handoffは裏のwindowへ届かない (`Sources/OverflowKit/Engine/EngineFocus.swift:82`)。macOSはappが自分でfocusを奪えるので、AXからの外部のfocus報告は受け入れる。奪い合いになるからである。次のfocusコマンドでmaximizeへ戻る。
- 移動はno-op。最大化したwindow自身の`move`は無視する。title barのdragも持ち上げず、dropでtiling areaへsnap-backする。workspaceの移動 (`move-node-to-workspace`、overviewのdrag) では、maximizeは移動先のworkspaceへ付いていく。
- overview。最大化したwindowは、見えているpageの領域をslotとは別に描き、他のpreviewの上に重ねる (`Sources/OverflowKit/UI/Overlay.swift:975`) 。hit-testも最前面を優先する。
- native fullscreen (緑のbutton、mode 0) は管理外である ([READMEの「制約」](../README.md#制約))。

通常のtiling中も、focused windowには`Sources/OverflowKit/UI/ActiveBorder.swift`がactive gradientの枠を付ける (Hyprlandの`col.active_border`相当)。`DropIndicator`と同じ作りのclick-throughのpanel 1枚をwindowの実際のframeへ重ねる。幅は`border.size`そのまで、`0`なら無効である。frameはwindow serverへの単一windowのqueryで追跡する。daemonが書いたframeではなく実際のframeを見るので、AXの書き込みが遅れるbusyなappでも、windowと枠は離れない。frameが変わってから`changeHold` (0.5秒、`:26`) の間はdisplay linkのrateで追跡し、その後は低速のpollへ落ちる。overviewを開いている間、駐機corner (1ptのsliver) にいる間、管理外のwindowへfocusが移っている間は、枠を消す。inactive色の枠はreal windowには描かない。全windowの追跡はwindow数分のpanelとqueryが要るからである。overviewがactiveとinactiveの全体像を持つ。

角丸。macOSのwindowはapp自身が角を丸めている (標準のAppKit windowは約10pt。macOS 26はwindow styleごとに変わる) 。公開APIでは他のprocessのwindow shapeを読めない。macOS 26以降では、SkyLightのprivate symbol `SLSWindowIteratorGetCornerRadii` (`Sources/OverflowKit/Windows/AXKernel.swift:361`) でwindow serverから各windowの実際の半径を読む (`AXKernel.windowCornerRadius`、`:372`) 。これは`_AXUIElementGetWindow`と同じ規律のprivate APIである。解決順は、bundle identifierのoverride、owner名のoverride、serverの実測値、`[border] corner-radius` (既定10pt) である。serverが答えを持たない古いmacOSでは、既定値と`[border.corner-radius-overrides]` (`Sources/OverflowKit/Support/Config.swift:236`) に戻る。`mac-overflow-overview measure-corners` (`Sources/CLI/main.swift:70`) は、管理下の全windowを一度だけcaptureして、appごとの実際の半径を報告する (`Sources/OverflowKit/Engine/CornerRadiusMeasure.swift`) 。実行中だけScreen Recordingのindicatorが点く。ringの外側はその半径、内側は幅ぶん引いた半径である。overviewのpreviewの枠も同じく丸まる。

経緯。maximizeはHyprland 0.55.4の実装に合わせて導入した。active borderはその後に追加し、角丸のserver読み取りはmacOS 26対応で追加した。

## サイドパネル

通常画面の右端に、workspace切替の影響を受けないdock領域を置く。内容は複数のslot (`[panel.app.<name>]`、`Sources/OverflowKit/Support/Config.swift:265`) で、既定はkitty terminalの専用windowである。caps overlayとは独立して共存する。

- 開閉。画面右端の縦strip (`Sources/OverflowKit/UI/SidePanelButton.swift`) のclick、またはIPC `panel <toggle|on|off|next|prev>` で開閉する。stripはどの状態でも装飾を描かず、状態はdock windowの有無でわかる。WindowServerは完全に透明なpixelへclickを配らないので、hit zoneには視認できないfillを敷く。hit zoneの幅はinner-gapと外側のgapで、gapの中には何もtilingされない。pillの右端は画面の右端に一致する。
- slotの切替。strip上のscroll (下回しが次、上回しが前、wrap) とIPC `panel next`、`panel prev`で切替える。選択したslotのwindowだけがdockに表示され、他のdock済みのwindowは右下のcorner駐機に入る。切替はframeのswapだけで、予約幅は変わらないのでtilingは動かない。
- 予約幅。開いている間、primary monitorのtiling areaが「panel幅 + inner-gap」だけ狭まる (`Engine.panelReservedWidth(for:)`、`Sources/OverflowKit/Engine/EnginePanel.swift:18`) 。幅は`[panel] width-fraction` (既定0.25。0なら`[panel] width`の絶対値、既定420) から計算する (`Sources/OverflowKit/Support/Config.swift:249-250`) 。`[panel] width`は上限で、読み出しは`Engine.clampedPanelWidth` (`Sources/OverflowKit/Engine/EnginePanel.swift:456`) を通る。範囲は160pt以上、work areaの6割まで、上限4096ptである (`Sources/OverflowKit/Support/Config.swift:494-497`) 。2列の表示は列を維持したまま狭く追従する。
- 幅のdragと永続化。dockの境界は双方向のsplitterである。docked windowの左枠をdragすると`previewPanelUserResize` (`:505`) 、最右columnの右枠をdragすると`previewPanelBoundaryResize` (`:468`) が予約幅を変える。解放時にdockは右端へ再接着し、幅は`state.json`の`MonitorSnapshot.panelWidth`へdisplayごとに保存される。restoreが復元しなかったdisplayの幅は、`panelWidthsByDisplay` (`Sources/OverflowKit/Persistence/StatePersistence.swift:20`) からseedされる。位置のdragと高さの変更はrubber-bandで戻る (`snapPanelBackToDock`、`Sources/OverflowKit/Engine/EnginePanel.swift:541`) 。
- 最大化。表示中のslotのwindowは`fullscreen`でtiling area全体へ最大化できる (`togglePanelMaximize`、`:441`) 。最大化中はdockの予約が消え、外枠のdragで解除する。slotの切替、panelのclose、windowの破棄で最大化は自動で消える。
- workspace modelの外。panel windowはworkspace modelの外に置く。workspace切替、pan、overviewのdropは構造的にpanelへ触れない。閉じている間は、他の非active workspaceのwindowと同じ右下のcorner駐機に入る。開閉の状態はstate.jsonに持たない。daemonの再起動時は、採用したwindowのframeから復元する。駐機zoneにあれば閉、dockのframeにあれば開である。
- 採用。`[panel.app.<name>]`の各slotに一致するappの未所属のstandard windowを1件ずつdockする。背景での採用 (`canBackgroundAdoptPanel`、`:191`) はdockの内容だけを対象にする。駐機中、dockのframeに実在、`title-contains`のmarkerとの一致、panel自身のlaunch待ちのいずれかである。明示的な`panel on`は未所属のwindowを何でも採用できる (`canAdoptPanel`、`:154`) 。caps overlayがfloatingとして主張したwindowは、全採用経路から除外する。未所属のwindowがないときはappを起動して`launch-argument`で専用windowを作らせる。`title-contains`を持つslotは、titleにその文字列を含むwindowだけを採用する。workspaceのcolumnに所属済みのwindowは引き抜かない。
- 表示windowの死亡。表示中のslotのwindowが死んでもdockは閉じない。dockは予約を保持し、専用windowの再launchで内容を回復する (`schedulePanelRefill`、`:600`) 。ただし、dockに着いてから短時間しか生きなかったwindowのcloseが続くと、再launchをやめて閉じる (`panelCloseBudgetSpent`、`Engine.panelCloseSettle`と`Engine.panelCloseBudget`) 。30秒以上生きたwindowのclose、appのquit、updateによるrelaunch、`panel on`、slotの切替は、回数を初期化する (`resetPanelCloseBudget`) 。回数はmemoryの中だけにあって、daemonの再起動で消える。refill timerはarm時のdockのdisplayを記録し、発火時に解決し直す (`rearmPanelRefillWhileAway`、`:623`) 。dockのdisplayが別のdisplayへ移ったか消えた再構成だけがtimerを落とす。
- destroyの誤検出。observerのdestroy ladderと単一windowのqueryで「消えた」となっても、full window listで再検証する。idがまだ載っていればspuriousとしてrecordとslotを保つ (`Sources/OverflowKit/Windows/WindowObserver.swift:591`) 。それでも消えていれば`panelDestroyGrace` (0.25秒、`Sources/OverflowKit/Engine/EnginePanel.swift:724`) 後に再検証し、なお消えていればdockを解体する。Chromium系のappはAXの書き込みでAX treeを組み替えるので、destroy通知が飛ぶがwindowは生存している。初版はここでdockの解体と再dockを繰り返し、予約幅がflipして全windowのtilingが乱れた (2026-11の実測) 。
- focus。panelにfocusがある間の`focus`、`move`、`fullscreen`はno-opである。follow-mouseはpanelの上でfocusを変えない (`Engine.panelContains`、`Sources/OverflowKit/Engine/EngineFocus.swift:396`) 。panelをclickしてもfocusが奪われず、Option+Fがpanelに届く。
- pan。横panのglideもpanelを乱さない。stagingと退出のstripはmonitorの端 (完全に画面外) を使う (`Engine.panEdgeFrame`、`Sources/OverflowKit/Engine/EngineSlide.swift:42`) 。dockが開いている間、右側にaffinityを持つ入退出のcolumnはsweepせずにsnapする (`Engine.panSlidePlan`の`dockOnRight`、`:57`) 。macOSにはlayer-shellがなく、dock帯の横切りの裏側へ隠す手段がない。columnはdockの境界で出現し、消滅する。
- 既知の制限。`animation.duration-ms`が0のときに限り、workspace slide中にslide proxyの不透明なcoverが数十ms panelを覆う。複数monitorでは、panelはprimary monitorに固定する。

経緯。2026-08-28に、再起動時の開閉の復元をframeから判定する規則に変えた。2026-11-12に、表示windowの死亡でもdockを閉じない規則を足した。2026-11-16に既定のslotをVivaldiからkittyに変えた。2026-11-25にcloseの予算、refill timerのdisplayの解決、destroyの誤検出の対処を入れた。

## zen mode

作業対象を中央に置くlayout状態である。workspaceごとの`zen`フラグで、対象のwindowを中央揃えの領域 (work areaからouter gapを引いたもの。panelの予約なし。`Engine.zenArea(for:)`、`Sources/OverflowKit/Engine/EngineZen.swift:30`) の水平中央、幅`[zen] width-fraction` (既定0.6、`Sources/OverflowKit/Support/Config.swift:259`) 、全高にpinし (`zenTargetBox`、`:20`) 、他のwindowをcorner駐機へ退ける。壁紙、bar、kittyの色 (solid-black mode) には書き込まない。

- publication-onlyのoverride。`Engine.resolveTargetBoxes`のscreen boxの差し替えだけで、column modelは無傷である (maximizeと同じ仕組み) 。退出はflagを消してrelayoutするだけである。通常のpublicationが元のcolumn boxを再計算し、windowはcornerから元のslotへglideする。
- 入口はOption+ZとIPC `zen <toggle|on|off>`。`zen on`の対象はfocused window (tiled windowのみ) 。zen中のOption+Fはzen独自の最大化である。中央の対象がzen領域の全幅へ成長し (`WorkspaceState.zenMaximized`、`Sources/OverflowKit/Spaces/WorkspaceStore.swift:11`) 、もう一度で設定幅へ戻る。
- side panel。zenへの突入時に開いていれば一度閉じる。中央揃えはdockの予約を無視するので、対象のboxはdockの開閉で動かない。zen中に開いたdockは、z軸で上に重なる。`raisePanelAboveZen` (`Sources/OverflowKit/Engine/EngineZen.swift:34`) が、開いた直後と2秒周期のreconcileでpanelをraiseする。
- 選択の導線。overviewのhover zoneは全状態で画面の下中央である (`InputController.overviewZoneTransition`、`Sources/OverflowKit/UI/InputController.swift:142`。幅600pt) 。frontmostがDockの間はzoneは無反応である。overviewで選んだwindowは、browse元のworkspaceがzenの間、`swapZenTarget(startIfAbsent: true)` (`Sources/OverflowKit/Engine/EngineZen.swift:201`) に流れる。同じworkspaceならswapで、別のworkspaceなら選択先でzenを開始する。
- 外部の選択。focusの報告だけでは選択とみなさない。対象windowのclick、同じappのmenu、Dock、Mission Control、Cmd+Tabによる明示的な選択だけが、非activeのworkspaceへの切替と選択windowのfocusを引き起こす (`interpretExternalSelection`、`:81`) 。
- focus gate。follow-mouseは無効、方向focusは対象にlock、engineが発するfocusは対象へredirectする (maximizeと同じ3つのgate) 。対象のpageのrevealはskipする。active borderのringも対象には描かない (`ActiveBorder.shouldTrack`の`zenTarget`、`Sources/OverflowKit/UI/ActiveBorder.swift:74-89`) 。中央表示自身が視覚的なfocusだからである。
- panでの退出。zen中の最初のOption+wheelのpanはzenを切り、そのpublicationでlayoutを復元する。
- 永続化。`WorkspaceSnapshot.zen`としてstate.jsonに保存する。古いfileは`zen = nil`で移行する。

## caps overlay

Caps Lockでbrowserを画面の中央に呼び出し、他のwindowを退避させるoverlayである。pluginは`plugins/CapsOverlay/`で、設定は`[plugin.caps-overlay]`の`enabled`、`bundle-identifier` (既定はVivaldi) 、`launch-argument` (既定は`--new-window`) である (`plugins/CapsOverlay/CapsOverlaySettings.swift:11-17`) 。

- 専用window。caps lockは専用windowだけを所有する (`ownedWindowID`、`plugins/CapsOverlay/CapsOverlay.swift:17`) 。所有するwindowがなければ、既存のwindowは奪わず、`launch-argument`で専用windowを新規に開く。所有するwindowが閉じられたらhiddenに落ち着き、次のsummonが新しい専用windowを開く。通常のwindowはtileされ続ける。所有するidは`persistOwnership` (`:303`) でfileに保存し、起動時に`loadPersistedOwnership` (`:42`) が読む。
- toggle。表示は、appをunhideし、専用windowを中央揃えの領域全体 (zenのmaximizeと同じ定義) へ配置してactivateし、同じmonitorの全tile windowを下端へ沈める (`ActiveBorder.overlayRetreated`、`Sources/OverflowKit/UI/ActiveBorder.swift:83-93`) 。退避はpublication-onlyのoverrideで、sizeは完全に保存され、column modelは変わらない。非表示は、専用windowを右下のcorner駐機で隠す。app全体のhideは通常のwindowを道連れにし、minimizeはDockの表示とrestoreの競合の原因になるので採用しない。
- Caps Lockの消費。Caps Lockはcoreのkeyboard tap (`Sources/OverflowKit/UI/InputController.swift`) が消費する。pluginはkey code `kVK_CapsLock`のchordを登録する (`plugins/CapsOverlay/Plugin.swift:16`) 。修飾のlatchはHID層で確定するので、握り潰すだけでは以降のkeyDownにcapsのflagsが載る。tapはkeyを消費した直後にalpha-shiftを除いた補正のflagsChangedを再送し (`resendCapsCorrection`、`:425`) 、HIDのlatchをresetする (`resetCapsLockLatch`、`:456`) 。keyboardのLEDは点灯せず、大文字の入力も発生しない。`enabled = false`ならnativeのCaps Lockに戻る。
- 最前列。shownの間、同monitorのactive workspaceに退避のflagが立ち、全tile windowがそれぞれのxのまま下端へ沈む。退避中はfollow-mouse、方向focus、active borderのringも待機する。最初の手動panで退避は解除する (zenと同じ) 。zenの保持中はzenがscreenを所有するので、overlayはhiddenに落ちる。画面録画は使わない。初版のScreenCaptureKitのmirrorは、streamの再起動のlatencyで沈み込みが一瞬見え、録画のindicatorが消えないので撤回した。退避のpublishは、monitorのslide coverを先に着地させてから行う。overlay自身の中央のframeだけはcoverの下で書く。
- focus hold。summonの直後は、userがclickするまでsummonがkeyboard focusを所有し、follow-mouseは待機する。そうでなければsummonのliftとfollow-mouseがactivationのping-pongを起こし、pointerの下のwindowが前面に跳ね出る。clickでholdは解除する。
- tilingからの除外。overlayは専用windowを1つだけ管理し、そのwindowはworkspace modelの外に置く。summonのflight中 (launchからclaimまで) は、そのbundleの新規windowをtiling modelへ入れない。insertとextractの往復で全tileのlayoutがちらつくからである。app全体の管理は奪わない。他のwindowは通常どおりtileされ、side panelも自由にdockできる。
- commandは`caps-overlay:toggle`と`caps-overlay:status`。`[plugin.caps-overlay]`は`reload-config`で反映する。pluginをinstallしていなければ、Caps Lockは素のCaps Lockとして素通りし、`caps-overlay:toggle`は`disabled in config`を返す。

経緯。初版はScreenCaptureKitのmirrorで中央に映していたが、2026-11に退避方式へ変えた。2026-11の波でcoreからpluginへ移り、Caps Lockはchordとして登録されるようになった。

## plugin を unit にする

pluginは`plugins/<Name>/`の1つのdirectoryで、`Package.swift`が`plugins/`を走査してpluginごとに1つのtargetを作る。coreは`Sources/OverflowKit/<Unit>/`で、`tools/layout.py`が唯一のunitの規則を持つ。operatorのmodelはHyprlandと同じである。coreはuserが触らず、機能はpluginで足し、操作はconfigとIPCで行う。

- 境界は`Contract/`である。pluginが見る語彙 (`PluginContext`、`PluginHost`、`PluginChordSpec`、`Chord`、`BarItem`はPhase 5) は`Sources/OverflowKit/Contract/`に置き、`Engine`などcoreのunitのpublicな宣言はinternalにした。`tools/plugin-api.tsv` (513行) がpluginへの公開面を記録し、`tools/plugin-api.py --check`が突き合わせる。repoの2つのversionのこのfileのdiffが、pluginの作者にとっての移行costである。
- nix buildはpluginを`modules/api` (`OverflowKit`と`OverflowSelfTests`のmodule) だけに対してcompileする (`pkgs/mac-overflow-overview-build.nix`) 。kitのinternalな宣言はpluginから見えない。buildは4つのprobe (`Engine`、`DaemonMain`、`CapsOverlay`、`Send`) で境界を確かめる。probeは拒まれてはじめてbuildが通る。
- 外部pluginはderivationの引数で渡す。`pkgs/mac-overflow-overview.nix`は`plugins ? null` (unsetなら`plugins/`の全directoryをlinkする) 、`pluginSources ? { }` (module名をkeyにしたdirectoryまたはderivation。buildが`external/<Name>/`へcopyする) 、`extraFrameworks ? [ ]`、`settings ? null`を取る。評価の時点で、buildを始める前に、Swift identifierでない名前、`plugins`に無い名前、built-inとの重複、pathでもderivationでもない値を拒む。`tests/fixture-plugin/`が毎buildで外部pluginとしてcompileされる (`fixture:ping`) 。
- 合成根は`tools/plugin-list.py --emit-swift`が生成する`Sources/CLI/InstalledPlugins.swift`で、`--check`がcommitされたものと突き合わせる。`plugin-list.py`は`Feature`のconformance (U5以降は`OverflowPlugin`、Phase 5で`BarPlugin`を追加) を読み、どちらにも適合しない`Feature`を拒む。
- 設定はderivationの引数にもできる。`settings`を渡すと、入口はbuildの出力に`share/mac-overflow-overview/config.toml`と`--config <store path>`付きのwrapperを足す (`pkgs/mac-overflow-overview-config.nix`の`toConfigText`) 。設定を変えるとwrapperと`config.toml`だけがbuildし直り、Swiftのbuildは同じstore pathを再利用する。`pkgs/mac-overflow-overview-settings.nix`は`tools/nix-settings.py`が`Config.swift`のkey表とpluginのcursorの呼び出しから生成するmoduleで、未知のkeyと型違いは評価のerrorになる。`--check`が`checkPhase`で走る。描くのはoperatorが書いたkeyだけである。既定値はdaemonが持つ。

経緯。2026-11にU0からU11の11 unitで実施した。構造の分離 (U0からU3) 、外部plugin (U4) 、名前とcommand (U5) 、設定 (U6) 、keymap (U7) 、所有者 (U8、U9) 、nix (U10、U11) の順だった。

## plugin の名前と command と chord

- 公開名はmodule名から導くkebab-caseである (`tools/layout.py`の`plugin_name`。`CapsOverlay`は`caps-overlay`、`HTTPServer`は`httpserver`) 。
- commandは`<名>:<verb>`である。built-inは`caps-overlay:toggle`、`caps-overlay:status`、`wallpaper:toggle`、`wallpaper:on`、`wallpaper:off`。`PluginCommands.add(_:owner:)`は、coreの名前、接頭辞の無い名、動詞の無い名、他のpluginの接頭辞、大文字やunderscoreを含む動詞、重複を拒み、stderrにownerとusageと規則を1行で出す。`Ipc.coreCommandNames`がcoreの15のcommand名を持つ。
- chordは構築中に登録する。`PluginHost.add(chord:)` (`Sources/OverflowKit/Engine/PluginHost.swift:93`) は`Engine.PluginChords.add(_:owner:)` (`Sources/OverflowKit/Engine/PluginChords.swift:15`) へ流れ、既定のchordとの重複、英数key (`kVK_JIS_Eisu`) 、同じchordの2人目のownerを拒む。caps overlayはkey code 57 (Caps Lock) を登録する。
- daemonの順序は`Daemon/DaemonMain.swift`が持つ。commandの登録は構築の前 (`:98-101`) 、構築 (`:103-108`) 、`start` (`:164`) 、`prewarm` (`:202`) 、`stop`は逆順 (`:226`) 、dispatchはdaemonの持つinstanceに対して (`:266-270`) 。

経緯。U5 (2026-11) で`caps-overlay:toggle`の形になり、U7でchordの登録が構築中に変わった。それ以前は`PluginHost.add(command:)`がprotocolにあり、Caps Lockはcoreの特別扱いだった。

## 設定の寛容な読み込み

`Config.load(path:)` (`Sources/OverflowKit/Support/Config.swift:98`) は`ConfigLoad` (`Sources/OverflowKit/Support/SettingsDocument.swift:19`) を返し、throwするのはfileが読めないときだけである。

- 悪い行は1つの`ConfigIssue` (`:3`) になり、そのkeyだけが既定値へ戻り、残りは適用される。issueは行とsectionを持ち、`ConfigIssueReport` (`:53`) が`status`の`configIssues` (`count`と最初の20行) に整形する。1つのsectionだけが知っているkeyを別のsectionに書いたときは、hintを出す。
- `[plugin.<名>]`はそのpluginのcursorが読む。`ConfigLoad.settings(for:)` (`:86`) が`PluginSettings` (`Sources/OverflowKit/Support/PluginSettings.swift`) を返し、`bool` (`:27`) 、`string` (`:48`) 、`stringArray` (`:55`) で読む。読まなかったkeyは未読として報告され、plugin自身の`fail` (`:81`) もissueになる。誰も主張しないsectionは`unclaimedSections(plugins:)` (`:75`) が1回だけ報告する。built-inの`[tabs]`は、`tabs` pluginをinstallしていても、空なら主張されない。
- 旧`[panel]`のkeyは拒む。`wallpaper.solid-black-threshold`は`kitty.solid-black-threshold`に変わった。
- `--config PATH`はすべてのsubcommandの先頭でのみ読む (`Daemon/Invocation.swift`の`parse(_:defaultConfigPath:)`) 。`reload-config`は悪い行を含むfileも適用する。

経緯。U6 (2026-11) で`Config.load`がthrowする設計から`ConfigLoad`に変わり、U10とU11でnixの`settings`が評価の時点で検証されるようになった。

## keymap の表

- 既定のchordは`KeyBindings.default` (`Sources/OverflowKit/Engine/KeyBindings.swift:50`) の表で、67 chordである。keyの名前は`KeyNames`が`kVK_`の定数から作る (83名) 。旧`keyRequest`の連鎖と等しいことを、key code 0から127と16通りの修飾子で消す前に証明した。
- chordの型は`Contract/Chord.swift`の`ChordModifiers` (`:3`) と`Chord` (`:24`) である。修飾子はCommand、Option、Control、Shiftの4つで、`opt`がOptionの語、`fn`は修飾子ではない。
- `[binds]`の行は`KeyBindings.resolve` (`:151`) が解釈する。lookupは1つの規則で、userの`[binds]`、pluginのchord、既定の順に引き (`UI/KeyMap.swift`) 、`none`はlookupを終える。
- READMEの既定のbind表は`tools/readme-tables.py`が生成し、`--check`が突き合わせる。

経緯。U7 (2026-11) 。それまではkey codeごとの`keyRequest`の連鎖だった。

## floating window の所有と desktop image の sampling

- floating windowの主張は所有者ごとに記録する。`WindowCatalog`は`[WindowId: Set<String>]` (owner名) を持ち、`floatingWindowIDs`はそのunionである (setterはない) 。pluginは`PluginHostHandle` (`Engine/PluginHost.swift`) の`claimFloatingWindow` (`:121`) と`releaseFloatingWindow` (`:125`) で主張し、`isFloatingWindow` (`:129`) で読む。owner名はhandleの構築時に決まる。空のownerの主張はfalseを返し、stderrに1行出す。主張はpluginの`stop`と`start`を越えて生き、windowがmodelから出ても残る。本当の解放の経路は、windowのdestroyと、plugin自身のreleaseの2つである。`Engine`は`PluginHost`に適合しない。
- desktop imageはcoreがsamplingする。`DesktopImage` (`Sources/OverflowKit/Support/DesktopImage.swift`) が最初の画面の`desktopImageURL`とmtimeを読み、`shouldEmit` (`:26`) が変化を判定して`desktopImageChanged`を出す。pluginは`PluginHost.refreshDesktopImage()` (`Sources/OverflowKit/Engine/PluginHost.swift:149`) で再samplingを頼めるだけである。再samplingは`Engine.start`、`reload-config`、`Engine.sessionSpaceDidChange()`で行う。wakeのhandlerは存在しないので足していない。

経緯。U8とU9 (2026-11) 。それ以前はwallpaper pluginが壁紙の変化を自分で通知し、`Engine`が`PluginHost`に適合して主張を1つの集合で持っていた。

## overview描画とdrag配置予覧

描画の構成はHyprland pluginの`OverviewRenderer`に合わせる。overlayは通常配置のwindowを半透明のscrim越しに残さず、monitorごとのdesktop backgroundを不透明に描いた上へ、`OverviewModel.planContent` (`Sources/OverflowKit/Model/OverviewModel.swift:170`) と`mapContentBox` (`:313`) の同じgeometryでlive windowだけを縮小して描く。workspace cardの背景、外枠、番号は描かない。pluginとwindowのサイズが違って見えることがない。

dragの配置予覧は33b384aの`PlacementPreviewRenderer`に相当する。drag中のoverviewは、pointerの下の固定の矩形ではなく、dropで確定する結果をそのまま描く。

- 予覧はdropと同じ`Engine.planOverviewDrop` (`Sources/OverflowKit/Engine/EngineOverview.swift:104`) で組む。中身は`Model.planMove` (`Sources/OverflowKit/Model/Model.swift:465`) である。
- drag元のcardはdrag対象を除いた再flowの状態、drop先のcardはplanで挿入済みの状態で描く。挿入位置にはaccent色の予覧枠を重ねる。
- pointerがcardの外にあるときは、captureを0.7のalphaとactiveの枠で描く。
- floating windowのdragは、再flowのない落下跌のframeの予覧だけである。
- 通常画面のdragのlive previewは、対象のwindowをmodelから一時的にliftする。release時のworkspaceの解決は、現在のassignment (lift後はnil) に加えてdrag開始時のsnapshotへfallbackする。releaseは元のworkspaceへ即時に`planMove`してrelayoutする。
- captureはwindowごとのnative解像度で受け取り (`Sources/OverflowKit/Windows/Capture.swift`、`queueDepth = 1`は`:287`、`maximumStreamDimension`の4096は`:64`) 、sampleのcallbackで`.high`のfilterによりoverviewが実際に描くslotのサイズへ縮小してから保持する (`Sources/OverflowKit/UI/Overlay.swift:1163`) 。縮小先のcolorspaceはsourceのままである。windowのpixelと表示の間のresampleは、管理下の1回だけになる。

経緯。2026-08-28に、SCK自身の縮小からnative受信と高品質縮小へ変えた。旧実装は少数workspaceのoverviewで一様にぼやけたthumbnailになり、Retina解像度のsurfaceが6 windowでpeak 513MBに達した (実測) 。drag中のpreviewが2 tick目以降に初期slotへ凍結する欠陥は、declarative化で再発した後、drag開始時のworkspaceをcallerが渡す規則で直した。着地slotがpage外になるdropは`Engine.projectedDropViewport` (`Sources/OverflowKit/Engine/EngineGestures.swift:226`) で描く。

## overviewのcard列とworkspace生成

overviewのcard列は、実在するworkspaceだけを並べる。両端に空のworkspaceの「扉」のcardは置かない。stackの端でscrollは止まり、存在しないworkspaceはoverviewに現れない。

- scroll (wheel、2本指、上下) はcard間のviewのpanである。stepの間引きは`overviewScrollStepInterval` (0.18秒、`Sources/OverflowKit/UI/Overlay.swift:24`) である。移動先は中心のcardへのaccentのringで示す。
- 空のままのactive workspaceからscrollで抜けると切替になり、その着地のpruneがworkspaceを破棄する。空のworkspaceは、自分がいる間だけ実在する。windowを1つでも置けば定着する。
- workspaceの新規作成は通常画面の操作だけである。相対移動 (Option+左右矢印、Option+click) と数値指定 (`workspace N`、Command+数字) 。端の空のworkspaceにいる間、その方向へのnextとprevは新規作成せず何もしない。数値指定は明示的な作成なので常に有効である。
- cardの空き領域のclickは、そのworkspaceへ切替えて閉じる。どのcardでもない場所のclickは閉じるだけである。
- 通常画面のOption+wheelのpanの端は、実在するworkspaceだけを渡り、新規作成しない。

## windowの作成、破棄、dragの解釈

Hyprlandではcompositorが全geometryを持ち、appは自分のwindowを動かせない。macOSではappもwindowを動かす (出現のanimation、menuの操作) 。この節の規則はその競合を扱う。

- 破棄の確認はprobe-firstである。AXのdestroy通知は、window serverがwindowを落とすより早く届く。通知から累積の遅延で単一windowの生存probeを専用のqueueで回し (`Sources/OverflowKit/Windows/WindowObserver.swift`) 、通常は最初のprobeで確定する。最後まで生きていれば、destroyとrecreateのmorphとして通知を破棄する。確認後の除去は`WindowCatalog.forget` (`Sources/OverflowKit/Windows/WindowCatalog.swift:440`) の単一recordの削除である。
- 採用はcreated通知のelementを単一の分類器`WindowCatalog.classifyCreated` (`:482`) で分類する。標準のsubroleならAXの読み取りは2回 (roleとsubrole) で、frameとowner名は単一windowのwindow-serverのqueryから取る (`NewWindowDraft`、`:6`) 。titleだけは配置の書き込み後に遅延読み取りする。elementがまだ応答しないときは、同じelementをwarm-upのladderで再分類する。全採用経路 (created通知、launch後のsweep、reconcileでの単独採用) は同じengineの入口 (`Engine.adoptCreatedWindow`、`Sources/OverflowKit/Engine/EngineEvents.swift:214`) を通る。採用から0.6秒後に目標frameを再assertする (`:273`) 。
- 新規window自身はanimationに入れず、目標frameを即時にpublishする (`Engine.relayoutSnapSplit`、`Sources/OverflowKit/Engine/Engine.swift:649`) 。animationの設定時も、隣接windowのreflowだけが動く。userのdrop (drag、overview) は従来どおりslideする。
- 新規windowの移動は`DragGate.minimumAge` (0.65秒、`Sources/OverflowKit/Engine/Engine.swift:787-789`) の間はdragと解釈しない (`Sources/OverflowKit/Engine/EngineReconcile.swift:92`) 。menuのclickでwindowを開くと、buttonの押下中にappの出現animationがmoved通知を出す。押下中の移動をdragとみなすheuristicが、真新しいwindowをdragと誤認するからである。
- 挿入のreflowは、animation有効時は必ずanimateする。`animated: false`のAXへの書き込みは1枚ずつ数ms差で届き、隣接windowが段階的にsnapしてちらつく。`duration-ms = 0` (既定) では即時適用が設定の意向である。
- dropの解釈はbuttonのreleaseのpollで発火する。title barのdragの最後の移動通知はbuttonの押下中に届くので、release後の通知待ちではdropを取りこぼす。armedのwindowを40msでpollし、release時に`Model.planMove`で再挿入する。
- dragは同時に1つのwindowだけarmする (`WindowChangeInterpreter.mayArmDrag`、`Sources/OverflowKit/Engine/WindowChangeInterpreter.swift:91`) 。drag中の別のwindowの移動は、previewの隣接への書き込みのechoが遅れて抜けたものか、macOSのtab結合のwindowがleaderに追従するものである。追従する側はframe cacheの更新だけを行う。
- 枠のresizeの検出は通知の種別ではなく観測したsizeで分類する (`isResizeObservation`、`:105`) 。macOSはoriginが動くresize (左と上のedge、4つのcornerのうち3つ) では`AXMoved`を`AXResized`より先に届ける。sizeの変化が0.5px以上あればresizeである。armed dragの途中でresizeに再分類された場合は、drag開始時のsnapshotでliftを復元する。
- 枠のresizeの各辺は独立に自分の境界を動かす (`Engine.applyUserResize(id:live:)`、`Sources/OverflowKit/Engine/EngineGestures.swift:28`) 。水平辺はcolumnのsplitへ、垂直辺はrowのsplitへ反映する。動かせない辺はその軸だけskipする。resize中も隣接windowはreal timeで追従する (`resizePreview`、`Sources/OverflowKit/Engine/WindowChangeInterpreter.swift:389`) 。arm時にgesture開始前のworkspaceをsnapshotし、毎tickでoriginを復元してから現在の観測frameで境界のdeltaを再適用し、resize中のwindowを除く隣接windowだけを再配置する。releaseの解釈はoriginを復元してから最終frameを一度で解釈する。previewはmodelを汚さない。
- 外部の移動はapplierの書き込みcacheを失効させる。「前回と同一の目標なら書き込みをskipする」最適化が、userのdrag後の復帰を握り潰すことがある。retryのladderを使い切ったwindowも同じ失効の対象である。断念したstrikeがそのlaneの最新である場合に限る。retryは受理済みのsizeを再送しない。ladderのstrikeはsizeを書いてからpositionを書き、positionだけが拒否されると次のstrikeへ進む。sizeの受理は同じladderへ持ち越す。verify laneの`forceSize`はこのskipより優先する。
- 2秒周期のreconcileは、所有者のないtiledとfloatingのwindowを回収する (`healModel`、`Sources/OverflowKit/Engine/EnginePublication.swift:5`) 。`userFloating`と`writeFailureFloating`は管理対象で、意図的な除外とは区別する。非activeのworkspaceやpage外のwindowが画面へ逃げたら駐機へ戻す。workspaceの選択とfloatingの保存frameは保持する。
- workspace modelがruntime placementのownerである。tiledのlocationはcolumnsから、floatingのlocationは`workspace.floating`から導出する。独立した`assignments`表はもうない。floatingの除去も`Engine.removeWindow` (`Sources/OverflowKit/Engine/Engine.swift:684`) に集約する。
- 画面のlockとfast user switchingの間はAXが盲目になる。`SessionSight` (`Sources/OverflowKit/Spaces/SessionSight.swift:4`) がsessionの可否を握る。盲目中は、windowの消失をいくつpassが経ってもcloseとみなさない (`PresencePolicy.verdict`、`Sources/OverflowKit/Model/Presence.swift:14`) 。`healModel`はcatalogにないidをstripしない。AXの書き込みのtimeoutは書き込み失敗のdemotionに数えない (`Sources/OverflowKit/Engine/Engine.swift:300`) 。盲目中は`snapshotForPersistence` (`Sources/OverflowKit/Engine/EnginePersistence.swift:94`) の書き込みをskipする。
- 画面listの再構築 (`rebuildFromWindows`、`Sources/OverflowKit/Engine/EngineReconcile.swift:5`) では、空のlistは過渡状態とみなしてno-opにする。seed済みのprimaryはorphanのlistを継承し、生存するprimaryは自分のactiveの選択をsort後のindexへ再mapし、idの重複は未使用のidへ振り替える。衝突したworkspaceはcolumn、floatingのframe、focus、zenなどの状態ごと保持する。
- restoreは`Engine.restorePlan` (`Sources/OverflowKit/Engine/EnginePersistence.swift:270`) が決める。盲目中のrestoreはsnapshotをfilterなしでinstallし、recordの反映は`tilingModeRestores` (`Sources/OverflowKit/Engine/Engine.swift:248`) を通してreconcileの先頭に集約する。restoreに失敗したときも、盲目中は再構築をdeferする。

経緯。2026-08-21に、destroy確認の0.5秒の寛限期をprobe ladderへ変え (実測でcloseからreflowまで552msから27ms) 、created通知の分類を単一の分類器に集め (実測で配置遅延165から439msを15から30msへ) 、`DragGate`を足した。2026-08-28に、画面listの再構築と持続化の盲目中の扱いを直した。以前は、lidを閉めて開いた直後のlogin windowへの滞在だけでmodel全体が解体され、state.jsonが空のmodelで上書きされていた。2026-11-25に、書き込みcacheの失効の条件とsizeの再送の抑制を加えた。

## kittyのfocused-window書き込みの黙殺

症状。kittyのwindowが複数のworkspaceに分散しているとき、あるworkspaceでCmd+Wを押すと、表示中ではない別のworkspaceの駐機windowが閉じられる (2026-08-26) 。

機構 (2026-08-26の実測) 。daemonのfocusの書き込みは`kAXFocusedWindowAttribute`のsetだけであった。kitty (GLFW系) はこの書き込みをAX errorなしに黙殺する。workspace切替後もkittyのkey windowは切替前のwindowのままである。echoの通知も来ないので`FocusArbiter`の再assertも発火しない。Cmd+Wの`performClose:`はappのkey windowへ飛ぶので、表示外の駐機windowが閉じる。

修正。`AXKernel.focus(_:raise:)` (`Sources/OverflowKit/Windows/AXKernel.swift:464`) は、書き込みの前に`kAXRaiseAction`を1回だけ実行する。raiseの後では書き込みが効く (実測) 。raiseは`FocusArbiter.raiseEligible` (`Sources/OverflowKit/Engine/FocusArbiter.swift:126-129`) でactive workspaceのwindowだけに制限する。駐機windowをraiseすると、1pxのclampのsliverが可視のcolumnの上に出る。検証は、切替3巡と高速の連続切替8往復で、kittyのkey windowが常にそのworkspaceの可視windowと一致することで行った。

同じ調査で見つかった2件。

- 駐機zoneの判定が実frameを拒否していた。WindowServerの縦clampで、駐機windowの実際のframeのtopは`bottom - 28`に着地する。zoneの縦の許容を`Parker.parkZoneBottomTolerance` (30pt、`Sources/OverflowKit/Engine/Parker.swift:50`) へ拡大した。横のguard (2pt以下のpeek) は変えないので、通常の画面内のwindowは入らない。
- followなしの`move-node-to-workspace`の後、移動したwindowはfocusされたまま駐機する。kittyはkey windowを持ち続けるので、同じ症状が別の経路で起きる。移動の後に`Engine.focusWorkspaceAnchor` (`Sources/OverflowKit/Engine/EngineNavigation.swift:275`) で残った可視windowへfocusを返す。`--follow`は従来どおり切替して追従する。

## animation中のイベント経路のgate

macOSではapp側もwindowを動かすので、event経路の副作用が進行中のslideを壊す。`Engine.slideInFlight` (`Sources/OverflowKit/Engine/EngineSlide.swift:4`) が「AXのanimationの実行中、またはproxyのslideの実行中」を1つの真理として握り、次のgateがそれを見る。

- switch中のAXのfocus eventは、acknowledgeもrevealもしない。`Engine.acknowledgeFocusReport` (`Sources/OverflowKit/Engine/EngineFocus.swift:10`) は、settle passのfocused-pageの規則がslide完了後にacknowledgeとrevealするのを待つ。即時に`revealFocused` (`:511`) とrelayoutを走らせると、slideの途中でtargetへsnapされてwindowが瞬間移動する。`revealFocused`自身も、実行中のanimationがあるときは早期returnする。panのfocus handoffがappをactivateすると`focusedAppChanged`の通知からacknowledgeが走り、glideの実行中にrelayoutがentryを駐機cornerから組み直すからである。
- animated relayoutもpanと同じstagingで駐機との遷移を扱う。`Engine.panSlidePlan` (`Sources/OverflowKit/Engine/EngineSlide.swift:57`) が分類し、進入するwindowは自cornerのside edgeにstageしてから滑り込み、退場するwindowは反対側のstripへ滑ってsettleが駐機する。`record.frame`から直接補間すると、cornerとslotの間を斜めに動く。
- switch中の新規windowの採用はsettleまで保留する。挿入のreflowがslideの下に割り込まないようにするためである。
- 非animationのrelayoutは、実行中のanimationをsupersedeしてから適用する。tickerが古いfromとtoで補間frameを書き続け、即時適用と書き合うのを防ぐ。
- floating windowはworkspace切替で付け替えない。元のworkspaceのままで駐機して復帰する。保存したframeが失われ、switch-backで位置が復元されないためである。

経緯。2026-08-20にgateを導入した。2026-08-24に、`revealFocused`の早期returnとanimated relayoutのstagingを足した (「滑らかでない、下からスライドin」の実測原因) 。

## workspace切替の追従性と詰まり

切替は`WorkspaceSlideProxy` (`Sources/OverflowKit/Slide/WorkspaceSlideProxy.swift:3`) がsnapshotで全windowを一斉にglideさせる。2026-08-25に、lag、ちらつき、入力の詰まりを出していた次の点を修正した。見た目と操作は不変である。

- proxy panelを切替ごとに新規作らない。新規の全面積の`NSPanel`の最初のcompositeは、WindowServerのsurfaceのsetupでmainを80から160ms塞ぐ ([panelの再利用とprewarm](#panelの再利用とprewarm) と同じ原因) 。monitorごとにpanelを保持して再利用し、起動時と画面の接続時に不可視のprewarmを1回だけ行う。coverのpanelの層も使い回し、layerだけ差し替える。
- wallpaperのdecodeを切替のcritical pathから外す。`engine.wallpaperCache` (`Sources/OverflowKit/UI/Overlay.swift:497`) がURLとmtimeをkeyにしたcacheに載せ、decodeはcaptureのtask内で非同期に実行する。差し替えは次回の切替から反映する。
- windowのcaptureを並列化する。`WorkspaceSlide` (`Sources/OverflowKit/Slide/WorkspaceSlide.swift:115`) は`withThrowingTaskGroup`で一斉に取得する。直列にawaitすると、window数×数十msだけproxyの提示が遅れる。
- 連続したworkspace切替で入力を落とさない。proxyの実行中に`switchWorkspace`が来たら、`finishNow()` (`:248`) で即着地してから新しい切替を実行する。着地のsettleが空のworkspaceをpruneしてindexを詰めるので、切替先はindexではなくworkspaceのIDで再選択する。`pan`がproxyと競合した場合も同じ着地の規則である。
- proxyの実行中もeventのgateが効く。proxyはAXのanimatorを動かさないので、`animator.hasActiveAnimations`のgateをすり抜けて、reconcile、launchのprobe、dragの解釈、follow-mouse、dragのpreviewがcoverの下でreal windowを書き換えていた。`Engine.slideInFlight` (animatorまたはproxy) にgateを統一した。publicationのcompletion (`completeProxyWorkspaceSlide`、`Sources/OverflowKit/Engine/EnginePublication.swift:111`) は、AXのanimationの実行中はsettleを次のpublicationのcompletionへ譲る。
- active borderのringはproxy中は隠す。ringのpanelとcoverのpanelが同じlevelなので、proxy中にringだけがreal windowなしで滑走する四角が見えていた。

経緯。2026-08-25の修正。`--self-test`でmodel、engine、platformを検証し、rapid chordの実機の挙動は手動とruntime testで検証した。

開いているもの。`WorkspaceSlideProxy.slides` (`Sources/OverflowKit/Slide/WorkspaceSlideProxy.swift:6`) はmain threadで書き込まれ (`slide(on:)`、`prune`、`cancel`) 、`isActive(on:)` (`:18`) はAXのlaneのthreadから読む。6並走のself-testで、この読み書きの競合でcrashする (RB-19、`Sources/OverflowSelfTests/SelfTestLifecycle.swift:491`の`onWrite`経路) 。提案は、`slides`と`WorkspaceSlide.isActive`をmain専用にし、proxyがlockで守ったmirror (activeなmonitorの`Set`) を`animate`、`cancel`、`finishNow`、`prune`、完了で更新してpublishすることである。未修正。

## ワークスペース切替の変な拡大縮小と再レンダリング

症状 (2026-08-27) 。切替のたびにwindowが一瞬拡大または縮小して見え、coverが消えた瞬間に内容がジャンプする。CGWindowListの高頻度のsamplingで特定した。

- 駐機frameのsize源は、`Engine.lastAppliedFrame` (`Sources/OverflowKit/Engine/EngineSlide.swift:22`) すなわちengine自身の最終の書き込みである (`Sources/OverflowKit/Engine/Engine.swift:535`) 。catalog recordのframeは2秒周期のreconcileのscanでしか更新されず、AXObserverのmovedとresizedはframeを更新しない。record.frameをsize源にすると、古いサイズのまま駐機しているwindowの駐機targetがそのサイズで自己維持し、着地のたびにresizeが往復する。実測では、dock予約込みのslot 1737と駐機2544が毎回往復した。
- slide proxyのsnapshotのentryの`from`はwindowの現在のサイズ (`lastApplied`優先) でstageし、layerがtargetのサイズへ補間する。real windowがcoverの裏で行うのと同じresizeをslideも描く。snapshotを`resizeAspectFill`で中央クロップすると、約3分の1が切れた絵でslideし、coverが消えた瞬間に本物へジャンプする。

検証。`--self-test`にparkのサイズの回帰testがある (scanで古いrecordを撒いて、parkがengineの書き込みサイズを保つことを検査する) 。

## daemon再起動での状態維持 (state persistence)

rebuildのたびに、stableなbrokerはdaemonを新しいbuildへ切り替える。以前はこの再起動でmodelがすべて失われていた。AeroSpaceと同じく、daemonの状態の単一の真理はwindowではなく自分のmodelである。そのmodelを再起動を跨いで保存する。

- model全体を`state.json`へsnapshotする (`StatePersistence`、`Sources/OverflowKit/Persistence/StatePersistence.swift`) 。`Engine.snapshotForPersistence` (`Sources/OverflowKit/Engine/EnginePersistence.swift:94`) は、monitorごとのworkspaceの一覧 (ID、columnの構造、viewport、focused、page group) とfloating windowのdisposition (`naturallyFloating`、`userFloating`、`writeFailureFloating`) 、保存frame、最終適用frame、focusを書く。columnのmembershipはtiled placementそのもので、workspace内の`FloatingPlacement`がfloating placementそのものである。独立したassignmentの表は持たない。保存のタイミングはpublicationのsettle完了後と2秒周期のreconcileのたびである (atomicなtmpとrenameの書き込み) 。
- windowのkeyは`CGWindowID`である。WindowServerがwindowの生存期間中に一意に振るIDで、daemonの再起動を跨いで不変である。復元時に生きていないidは`liveFiltered` (`:255`) が列、所属、focusから掃き、採用のpassがdaemonの停止中に開いたwindowを通常どおり現workspaceへ採用する。
- generationの置換と恒久停止を分ける。更新時はlaunchd agentをbootoutする前に`prepare-restart`を送り (`Sources/OverflowKit/Daemon/DaemonMain.swift:249`) 、旧daemonとbrokerを正常終了させる。通常のSIGTERMとSIGHUPはstateの保存後に全windowを作業領域へ戻すので、serviceの無効化も安全に収束する。
- snapshotが何も一致しないときは、従来の画面からの再構築にfallbackする。crash直後や別のlogin sessionでは`CGWindowID`が変わるため、`rebuildFromWindows` (`Sources/OverflowKit/Engine/EngineReconcile.swift:5`) が駐機window込みのgridの復帰を兼ねる。
- 起動時のflockの取得は`SingleInstance` (`Sources/OverflowKit/Support/SingleInstance.swift`) がretryする。交代直後の新daemonが旧daemonのlockの解放を待つ。

## 外部ディスプレイへの配置

両方の画面が通常のdesktopを表示していれば、native SpaceのIDが異なっても、通常のdragとoverviewのdropで画面間を移動できる。floatingはfloatingのまま移動する。新規windowはappの旧windowの画面ではなく、pointerがある画面へ配置する。titleの取得やslideが遅れても選択した画面を保持する。

非表示のnative Space、切断中のcontext、画面情報が未確定の状態への転送はしない。backgroundのreconcileはpointerに追従せず、元の所有権を保つ。`SelfTestDisplayTransfer.swift`は双方向の配置と保護の条件をfixtureで検証する。実際のAXの移動とfocusの確認は別途必要で、画面の設定や解像度は自動では変えない。

外部ディスプレイの切断時、退場したcontextの空でないworkspaceは生存する画面へ接木され、そのまま使える (`Sources/OverflowKit/Engine/EngineDisplays.swift:24-34`、`graftedFrom`は`Sources/OverflowKit/Spaces/WorkspaceStore.swift:13`) 。key windowが退場側にあれば生存側は元のactive workspaceへ切り替わり、なければ接木は非activeとして駐機される。

## 列数 (Cmd+Option+2/3/4) のディスプレイ単位化

`columns`のchordはpointerがあるディスプレイだけに適用され、他方のlayoutを変えない。overrideは`Engine.visibleColumnsByDisplay` (`Sources/OverflowKit/Engine/Engine.swift:130`) で、keyは`DisplayIdentity` (`Sources/OverflowKit/Model/MonitorInfo.swift:7`) である。無設定ならconfigの既定値を使う。overrideはstate.jsonへ保存する (`Sources/OverflowKit/Persistence/StatePersistence.swift:19`) 。

経緯。2026-10-23に追加した。

## 表示までの遅延

overviewを開いてから内容が出揃うまでの遅延のうち、構成を変えずに削れる分を削った (2026-08-22) 。動作と見た目は不変である。

- desktop背景のdecodeをopenごとにやらない。`WallpaperCache` (`Sources/OverflowKit/Support/WallpaperCache.swift:27`) がURLとmtimeをkeyにしたcacheでdecodeの結果を共有し、open時にpanelを表示する前にprefetchする (`engine.wallpaperCache`、`Sources/OverflowKit/UI/Overlay.swift:497`) 。wallpaperの差し替えは次回のopenで反映する。
- captureの列挙とframeの変換は`userInitiated`優先度で行う。`SCShareableContent`の列挙は1本だけ走らせ、走査中に到着したrefreshの要求は1回の追いかけpassにまとめる。
- frameの到着を50ms tickまで待たない。SCStreamのsample callbackがframeを格納した時点で`noteCaptureFrame` (`Sources/OverflowKit/UI/Overlay.swift:443`) がmainへ再描画を促す。`needsDisplay`はAppKitがcoalesceする。
- durationが0ならtransitionは1frameも待たない。`animate(to:)`はduration 0のとき同期的にsettleする。`Animator`のduration 0の即時適用と同じ規律である。
- `open()`はpanelの組み立ての前にcaptureの列挙とstreamの起動をkickし、panelの組み立てとwallpaperのprefetchと並走させる。close中に`startCapture`が完了したraceで孤立したstreamがscreen recordingのindicatorを掲げ続ける問題は、start完了時にcaptureの所有を再検査して止めることで直した。
- macOS 26のtitle bar controlのmirrorはwindowとして採用しない。overviewのcaptureの開始時、AppKitは各windowの左上に66×20ptの`AXDialog`を作り、そのchildを`com.apple.appkit.xpc.ThemeWidgetControlViewService`へ差し替える。`AXMinimizeButton`と`AXZoomButton`を持つので、Terminal互換のheuristic (dialog subroleでもmain controlがあれば通常window) に誤って合致し、元のwindowを132×40pxへ縮小した四角がoverviewへ追加されていた。`WindowCatalog.isThemeWidgetControlMirror` (`Sources/OverflowKit/Windows/WindowCatalog.swift:540`) が作成時の66×20ptのsignature (±2pt) と、settle後のThemeWidget serviceのchildの両方を認識して`.unmanaged`にする。

## panelの再利用とprewarm

2026-08-24。openが体感で100msを超えて遅い問題を、traceの計測で分解した。XPCの列挙は25から30ms、panelの組み立ては8ms、drawは2から8msで、全部速い。列挙の結果をmainへ適用する`DispatchQueue.main.async`が、最初のdrawの後に80から160ms滞留していた。原因は、closeのたびにpanelを破棄し、openのたびに新規の`NSPanel`を作る構成である。全面積のbuffered panelを初めてcompositeさせるWindowServerのsurfaceのsetupが、最初のdrawの直後にmainを塞ぐ。

- panelをcloseで破棄しない。`finishTransition` (`Sources/OverflowKit/UI/Overlay.swift:353`) は`orderOut`だけを行い、panelとviewはdaemonの寿命まで保持する。次回のopenは`setFrame`の確認と`makeKey`だけを払う (実測で、列挙の適用は193msから27msへ) 。代償として、monitor 1枚あたり全面積のbacking (Retinaの1710×1110で約30MB) が常駐する。offscreenのpanelのbackingはWindowServerが圧迫時に回収でき、その場合の再検証は40ms程度で収まる。close時には`resetTransientState` (`:1035`) でdragの状態を消す。
- 起動時のprewarm。`prewarm()` (`:84`) は、daemonの開始0.1秒後にpanelをalpha 0と`ignoresMouseEvents`で1frameだけpresentしてからorderOutする。同じrunloop turnのorderFrontとorderOutではframeがpresentされず、setupの費用がuserの最初のopenに先送りされるため、`displayIfNeeded`と50msの待ちで確実にcompositeさせる。prewarmはwallpaperのdecode cacheのwarm-upも兼ねる。
- active workspace優先のstream開始。SCStreamの`startCapture`はScreenCaptureKitの内部で約18ms間隔に直列化され、window数が多いと最後のthumbnailが数百ms遅れる。`capture.startOrder` (`Sources/OverflowKit/Windows/Capture.swift:67`) に各monitorのactive workspaceのwindowの順を渡し、その順でstreamを作る。

結果 (4 windowの実測) 。panelは15から20msで可視になり、captureの列挙の適用は27ms (初回は59ms) 、最初のthumbnailは60から90ms、最後のthumbnailは120から155msである。panel (背景、枠、placeholder) は100msの予算内で出る。`startCapture`の直列化はOSの内部なので、それ以上は常時streamを保持する (privacy indicatorの常時点灯) しかなく、採用しない。

## main threadからのAX呼び出しの退避

frameの適用、未変化frameのIPCのskip、animation完了後のfullReconcileの廃止 (2秒のtimerへ分離) 、panの画面外windowのsnap、`SCShareableContent`列挙の差分gate、新規windowのtargeted走査に続いて、main threadからのAX呼び出しを退けた (2026-08-20から) 。

- AXObserverのappへの登録は成否を検査する。起動直後のappへの登録は`kAXErrorCannotComplete`で失敗し、登録済みの通知への重複のaddも同じ`-25209`を返す (実測) 。登録は両方のaddが成功したときだけpidをcommittedにする。`WindowObserver.rearmApp` (`Sources/OverflowKit/Windows/WindowObserver.swift:291`) はremoveからaddの順でre-addを初回登録として意味のある成否にする。失敗なら次の`observeKnownApps` (`Sources/OverflowKit/Engine/EngineReconcile.swift:406`) が再試行する。新規appの起動時は`launchProbeInterval` (20ms) × `launchProbeLimit` (38回) のtargeted probeをPIDごとに1件ずつ逐次に実行する (`Sources/OverflowKit/Support/InteractionLatencyPolicy.swift:24-25`) 。分類は通知経路と同じ`classifyCreated`を使い、採用も`adoptCreatedWindow`の同じ入口を通る (実測で、新規appの最初のwindowは1.5から2秒を150から200msへ) 。
- 2秒周期のreconcileのAX走査はmain threadで実行しない。読み取りのphase (`WindowCatalog.refreshAsync`、`Sources/OverflowKit/Windows/WindowCatalog.swift:128`) は専用のscan queueで実行し、適用のphaseだけをmainへ戻す。走査は同期IPCなので、busyなapp 1つで10から100msかかる。main上で実行すると、走査中に到着した入力がevent tapごと止まる。`Engine.shouldDeferReconcile` (`Sources/OverflowKit/Engine/Engine.swift:329`) は、panとworkspace切替から0.5秒以内、またはapplierに未書き込みのframeが残る間、適用を次のtickへ延期する。
- supersedeされたanimationは旧targetへsnapしない。新しいanimationが同じwindowを運ぶなら、現在のpositionから補間を続ける。animationは`Animator.Kind` (`Sources/OverflowKit/Engine/Animator.swift:68`: glideとworkspaceSlide) を持ち、異なるkindのsupersedeは旧animationをtargetへsnapしてから新axisだけを動かす (`finishForeignAnimations`、`:215`) 。同kindのsupersedeは補間中のframeからcarryする。
- commit完了のsettleは、新しいanimationの実行中なら延期する。最後のpublicationが必ずsettleする。
- focusの書き込みはmain threadから退避する。`FocusController.focusAsync` (`Sources/OverflowKit/Windows/AXKernel.swift:495`) は`activate`とAX focused windowの設定を対象appのper-PID AX laneへhopさせ、連続した要求はlatest-winsで1回にまとめる。相手appへの同期IPCはbusyなappだと数十msかかり、mainのrunloopを塞ぐと同じrunloopで動くCGEvent tapのcallbackが遅れ、tapがtimeoutで一時的に無効になる。intentの記録とmodelの更新はmainで同期に行う。
- 失敗した書き込みは二段のretryで追い込む。`interactionRetryDelay` (20ms) のinteraction laneの後、`recoveryRetryDelay` (100ms) のrecovery laneで再試行する (`InteractionLatencyPolicy.swift:19-22`) 。permanentな失敗 (demotionの対象) はbackoffのlaneまで尽きたときだけ報告する。一時的にbusyなappをfloatingへ降格させないためである。
- panのfocusの渡しは実際の変化のときだけ行う。`Engine.panFocusHandoffNeeded` (`Sources/OverflowKit/Engine/EngineFocus.swift:565`) がpure関数で判定する。scrollのburst中に、既にfocusされている同じwindowへ20msごとに`activate`と書き込みを再実行すると、対象appのmain threadが忙しくなり、frameの書き込みが約1秒遅れる。
- AX呼び出しには`axMessagingTimeoutSeconds` (20ms) とper-PID laneを設定する。`AXUIElementSetMessagingTimeout` (`Sources/OverflowKit/Windows/AXKernel.swift:208`) をdaemonが扱う全要素に適用する。既定の6秒のtimeoutとprocess全体の単一のserial queueでは、busyなapp 1つが他のappのframeまで止めていた。frameのpublicationは同一PID内の全positionとsizeのcallで`framePublicationBudgetSeconds` (25ms) を分配し、`axCallTimeoutFloorSeconds` (8ms) を下限にする (実測で、kittyの健全な書き込みは5から8msであった) 。
- 検証付きのpublication (2026-08-25) 。AXの書き込みの`success`は、appがframeを適用したことを保証しない。各PID laneは検証できる最終targetごとに、書き込みの`frameVerificationDelay` (50ms) 後にbatchedのWindowServer probe (1回の全window走査、約1ms、AX IPCなし) を走らせ、targetと実測が違えばengineへ報告する。engineは`frameVerificationRewrites` (2回) まで同じtargetを書き直し、それでも不一致ならappのframeを受容して同じtargetの書き込みをskipする (`FrameApplier.isConstrained`) 。駐機 (park) のtargetはWindowServerの設計でclampされるので検証対象外である。外部の移動は`externalReassertDelay` (150ms) のdebounceで1回だけtargetを再主張する (`Engine.reassertExternalDrift`、`Sources/OverflowKit/Engine/EngineEvents.swift:337`) 。
- AXObserverの通知の受信は専用のthreadで行う (`WindowObserver.axRunLoop`、`Sources/OverflowKit/Windows/WindowObserver.swift:121`) 。通知は分類の前に同期のAX IPC (要素のroleの読み取り) を要する。mainのrunloopで動くと、自daemonの書き込みが生成する通知のたびにmainがappへの往復で塞がる。専用のthreadで分類し、分類済みのeventだけをmainへdispatchする。echoの表 (`FrameApplier.pending`) はlockで守る。
- `focusedAppChanged`の読み取りはmainから退避する。自分のfocusの書き込みがappをactivateするたびに通知が来る。`AXFocusedWindow`の同期読み取りは対象appのAX laneへhopし (focusの書き込みと直列化され、書き込み後の状態が見える) 、結果だけをmainへ返す。
- 外部の移動の分類はwindow-serverの単一windowのboundsのquery (約1ms、AX IPCなし) で行う。destroyの再確認も中身が1msの生存probeなので、入力のburst中でも即時に処理する。
- state.jsonの書き込みはutilityのqueueへ移す。publicationごとの永続化がmain上のdisk I/Oになっていた。latest-winsで連続操作は1回の書き込みにまとまり、終了の経路 (handover、SIGTERM) は同期的に書いてpendingを清算する。

経緯。2026-08-20に3段に分けて実施した (observer登録、split-phase scan、focus書き込みの退避、通知受信の専用thread) 。2026-08-25に検証付きのpublicationを足した。実測値は当時のtraceによる。

## 100ms応答・単一publication契約

- 入力の受付から最終のtiling frameの観測までを100ms以下とする (`InteractionLatencyPolicy.endToEndSeconds`、`Sources/OverflowKit/Support/InteractionLatencyPolicy.swift:4`) 。animatedな切替は最初の補間frame (AX publicationと`schedulerSlackSeconds`の10ms) を予算内に着地させ、以降のdurationはglide (運動) として扱う。Hyprland pluginの`windowsMove`と`slidevert`の100ms (`speed = 1`) を上限とし、`maximumAnimationDurationMs`も100である (`:17`) 。`duration-ms = 0`が即時切替の既定である。
- panのpublicationは構成で分かれる。animatedな構成は`inputBatchInterval` (20ms、`:7`) のbatchごとにglideをretargetする。retargetはframeの書き込みを増やさない (tickerが書き込みを所有し、supersedeされたentryは補間中のframeから再anchorする) 。instantな構成 (既定) はburst単位で最大1回の書き込みのsweepを維持する (`panTrailingDelay`と`panProgressInterval`、`:13-16`) 。workspaceの端のcrossは切替と同じ縦slideである。
- 新規appのtargeted probeはPIDごとに1件ずつ逐次に実行し、起動後20ms間隔で38回走査する。read-onlyのscanはframeのlaneと分離し、warm-upの再probeの間隔も50ms以下にする。
- closeはWindowServerでの消滅を単一windowの生存probeで確定し、全appのAX走査をcritical pathに入れない。
- AXのmessaging timeoutは通常20msで、frameのpublicationは同一PID内の全callで25msを分配する (下限8ms) 。busyな1つのappが他のappを止めず、多数のwindowを持つappも最初のpublicationの予算を超えない。retryのtimer、回数、最新のtargetはPID laneが所有し、windowごとの期限を混ぜない。
- `FrameApplier`はwindowごとの最新のtargetへcoalesceし、supersede済みのframeと未変化のframeを書かない。pan時はslot間でsizeを保存してappの不要なcontentのredrawを起こさず、publicationのgenerationで古いsettleが新しいlayoutへ割り込むちらつきを防ぐ。書き込みは検証付きである。animatorのtickに全体のdrain gateは置かない。同一PIDの整列はlaneの直列性が保証し、遅いappは最新のframeへcoalesceしてeasing曲線の上で追いつく。全体のgateは、遅いapp 1つが全windowのglideを止めていた。
- workspace slide proxyのcaptureは`proxyCaptureDeadlineSeconds` (150ms、`:31`) のhard deadlineを持ち、超過時は即時の実publicationへfallbackする (`Sources/OverflowKit/Slide/WorkspaceSlide.swift:52-82`) 。実測1.4秒の切替を根絶した。

## メモリ内訳と壁紙decodeの統合

vmmapとheapで稼働中のdaemon (footprint約100MB、2026-08-28) を分解すると、増減できる大きな塊は2つあった。panelのbacking (IOSurface約59MB。overviewの全面panel、slide proxy、active borderの追従panel群) は、[panelの再利用とprewarm](#panelの再利用とprewarm)の既知の代償で、変更していない。もう1つの壁紙のdecode (約59MB) を修正した。slide proxyのprewarm cacheとoverviewのdesktop background cacheが、同じfileを別々にfull decodeして保持していた (両方warmだと約118MB) 。

`WallpaperCache` (`Sources/OverflowKit/Support/WallpaperCache.swift`) に統合した。両方の利用者はmonitorへのscale-to-fillしかしないので、decodeはmonitorの最長辺 (物理解像度) を上限とするImageIOのdownsample-at-decodeに変えた (壁紙pickerのthumbnailと同じ手法。full解像度のbitmapは割り当てない) 。keyはURLとmtimeのままである (壁紙の変更は次回の利用で反映する) 。boundはentryと共に保持し、拡大の要求時だけ再decodeする。slide proxyとoverviewは`engine.wallpaperCache`で共用し、decodeの失敗はnilごとcacheする (壊れたfileを毎drawで再読みしない) 。

効果 (2560×1664の1枚の実測環境) 。壁紙由来のimage memoryは最大約118MBから約17MB×1枚になった。検証は、`--self-test`のboundの計算、hitと再decodeの契約 (同じkeyはhit、縮小するboundはhit、拡大するboundとmtimeの変化は再decode) 、実decodeの上限である。

## 自動タイリングの信頼性 (実測で確認した修正込み)

構造面の規律である (Hyprland plugin 33b384a相当) 。個々の症状を直すのではなく、問題が起きにくい経路に載せる。

- すべての構造変更は純粋な計画関数を経由する。通常画面のdrag、overviewのdrop、新規windowの取り込みは、`Model.planMove` (`Sources/OverflowKit/Model/Model.swift:465`) と`planInsertion` (`:216`) がdropArea付きで新しいstateを作り、Engineはそれを採用するだけである。新規appの最初のwindowも`NSWorkspace`の起動watchがcreated通知で拾う。backgroundのreconcileは明示的な新規配置から分離され、取りこぼしたmemberだけを追加する。既存のcolumns、viewport、focusを再構築せず、後から動いたpointerへ配置しない。無効なdrop点ではplanがnilを返し、modelは変わらずrelayoutが旧slotへ戻す。
- 挿入の判定はX字の分割 (対角線のcompass) である。対象のpaneを2本の対角線で4つの三角形に分け、pointerがいる三角形の向きへ配置する。左右の三角形はcolumnの分割 (前後) 、上下の三角形は同じcolumn内のstack (上下) である。`min(left, right) <= min(top, bottom)`の境界線が対角線そのものである (i3やdwindle系のdropのcompassと同じ) 。判定点はmouseの座標である (`dropJudgingPoint`、`Sources/OverflowKit/Engine/WindowChangeInterpreter.swift:445`) 。pluginはwindowの中心で判定するが、macOSのtitle barのdragではpointerが常にwindowの中にあるので、手の位置が直感的である。workArea内のgapへのdropは最近接のpaneへsnapし、areaの外は無効である。
- relayoutはpublicationの前にmodelを自己治癒する。毎回`Model.reconcile` (`Sources/OverflowKit/Model/Model.swift:513`) で実windowの集合と突き合わせ、消えたidを落としてからpublishする。destroy通知の取りこぼしの被害が、2秒のtimer待ちではなく1 publicationに収束する。
- overviewのdropはplanを検証してから採用する。nilのplanは何も変えずdropを却下する。非activeのworkspaceのcardへのdropは、採用後に駐機し、宙に浮くwindowを残さない。
- pageの選択はHyprlandと同じ規則である。viewportは常に表示するcolumn数分のpageの境界に位置する (`Model.pageAtViewport`、`:859`) 。新規windowが新しいcolumnを作ったらそのpageへ移動する。focusの変更はfocus先のpageを選ぶ。windowを閉じてもviewportは保持する。pixel単位のrevealは、columnの端を半分切り出してclampのpeekを見せるので使わない。
- stableなbrokerがprofile上のdaemonを起動する。broker appの署名はdaemonのbuildから分離してあり、更新時の`prepare-restart`で旧daemonとbrokerを正常終了する。launchdが新しいgenerationのbrokerを起動し、profileのsymlinkから新しいbuildをspawnするので、processの探索や独自のrestart pollingは不要である。

経緯。2026-08-21に新規appの起動watchを足した。33b384aは挿入判定を「縦横比でflipする」理由でpane幅25%のside zoneと中央のstackingに変えたが、2026-08-22にX字方式へ戻した (pluginと同時。parityの維持) 。

## 入力の経路

入力はdaemon自身の単一のCGEvent tapが所有する (`Sources/OverflowKit/UI/InputController.swift`) 。

- mouseのchord (横pan、workspaceのclick移動) 。`InputController`が直接処理する。修飾keyはOptionを使う (keyboardのSuperがCommandに対応するのとは別枠) 。Option+wheelは20msのwindowでstep数を累積して`Engine.pan`を呼ぶ。step数は完全に保存され、layoutの計算とpublicationは1回ずつである。Option+clickはworkspaceの前後、Shift付きならwindowの移動とfollowである。修飾keyの判定はexact matchingで、Option単独 (clickはShiftを許容) 以外 (Commandとの併用を含む) は素通りする。
- follow-mouse (Hyprlandの`follow_mouse`相当) 。tapは`mouseMoved`も監視し、pointerの下の可視windowへAXでfocusする (drag中、overviewを開いている間、animation中は無効。空欄なら現状を維持) 。pointerの下に管理外のsurface (右clickのmenu、launcherのpanel、Dockなど) がある場合はfocusを奪わない (`Engine.followMouseBlocked`、`Sources/OverflowKit/Engine/EngineFocus.swift:411`) 。menuやlauncherのpanelはkey focusを失うと閉じるからである。判定はfocusが実際に変わる直前だけに行う。panの直後もpointerの下のwindowへfocusを渡す (`panFocusHandoffNeeded`、`:565`) 。
- activationのecho。daemon自身のfocusの書き込みがappをactivateすると、まず旧key windowのfocus eventが届く。これを外部のfocusとして扱うと、旧windowのrevealでviewportが旧pageへ戻る。`FocusArbiter` (`Sources/OverflowKit/Engine/FocusArbiter.swift`) がintentを記録し、echoは時間窓ではなく構造的に識別する。intentの存続中 (`intentWindow`は3秒、`:4`) の「同じappの別window」の報告はechoとして無視する。対象idの報告でsettleし、本物のmouse-downや他appへの切替では即座にintentを解除する。echoは「appが旧key windowを復元した」証拠でもあるので、intentのfocusの書き込みを上限2回まで再実行して収束させる (revealとrelayoutは伴わない) 。`.focused` event、`adoptFrontmostFocus` (`Sources/OverflowKit/Engine/EngineReconcile.swift:143`) 、`focusedAppChanged`の3経路すべてにこのguardを適用する。intentのsettle後も、観測だけでは非表示のwindowへworkspaceやpageを移さない。対象windowのclickか、認識できるnativeのpickerの一度だけの選択の許可が必要で、hoverやlaunchが古い許可を失効させる。
- keyのchord。同じevent tapがexactな修飾のchordを判定し、IPCと共通のcommandのdispatcherを直接呼ぶ。chord表のlookupは1つの規則で、userの`[binds]`、pluginのchord、既定の順に引く (`UI/KeyMap.swift`) 。既定の表は`KeyBindings.default` (`Sources/OverflowKit/Engine/KeyBindings.swift:50`) で、`[binds]`の行は`KeyBindings.resolve` (`:151`) が解釈する。pluginは構築中に`add(chord:)` (`Sources/OverflowKit/Contract/Plugin.swift:82`) で登録する。修飾子は4つ (Command、Option、Control、Shift) のmaskとの完全一致で、FnとCaps Lockの状態は無視する。Caps Lock (key code 57) は`.flagsChanged`で同じlookupを通り、pluginのchordがあればそのrequestを発火してeventを握り潰し、なければ素通りする (`capsLockDecision`、`Sources/OverflowKit/UI/InputController.swift:107`) 。
- Optionのdouble tapとtriple tapの起動先は`[input]`の`option-double-tap-bundle-identifier`、`option-double-tap-argument`、`option-triple-tap-bundle-identifier`、`option-triple-tap-argument`で宣言し (`Sources/OverflowKit/Support/Config.swift:245-248`) 、bundle identifierをLaunch Servicesで解決する。
- 英数の長押しのhome rowのchord (Q、W、E、Rはwindowの移動、A、Fは横pan、S、Dはworkspaceの前後) も同じtapが処理する。英数はmodifier bitを持たないplain key (`kVK_JIS_Eisu`) なので、tapがkeyDownとkeyUpでholdの状態を追跡する。英数のkeyDown自体はtapが握り潰すので、長押し中 (`eisuTapWindow`の0.3秒超、`Sources/OverflowKit/UI/InputController.swift:55`、またはchord keyの押下) はIMEの英字入力への切替が発生しない。速いtap (0.3秒以内、chord未使用) のときだけtag付きの合成eventを再送して (`eisuResendTag`、`:54`) 従来どおり英字入力へ切替する。chord表以外のkeyと修飾keyとの併用は素通りし、autorepeatのkeyDownごとに発火するので、押しっぱなしで連続操作できる。event tapの生成に失敗した場合は全global chordが無効になり、stderrへ権限の案内を出す。
- wheelは配送された1 eventを1 stepとして間引かない (Hyprlandの`scroll_event_delay = 0`相当) 。横方向の入力はwheelのaxis2 (2本指の水平swipe、Shift+scroll) からも受け付け、axis1と同じ符号の規約でpanへ変換する。workspaceの端から隣へ継続する場合だけ100msのdebounceを適用する。

経緯。2026-11に、chord表をdataにした (`KeyBindings`、`KeyMap`、`[binds]`) 。それまでは`keyRequest`の連鎖がkey codeごとに判定していた。Caps Lockはcoreの特別扱いからpluginのchordに変わった。

## グローバルコマンドのポインタールーティング

workspace切替 (Option+左右矢印、英数のSとD) とpan (Option+wheel、英数のAとF) は、pointerがあるディスプレイを操作の対象に解決する (`Engine.inputMonitorID()`、`Sources/OverflowKit/Engine/EngineFocus.swift:242`) 。follow-mouseはpointerが空のdesktopや管理外のsurfaceを通過する間は前回のfocusを保持するので、focus基準では外部monitorへの操作が内蔵画面へ飛んでいた。

方向focus、`move`、`move-node-to-workspace`、maximizeも、commandの解釈の前にfocusをpointerの画面のworkspaceのanchorへengineの中で再同期する (`alignInputFocusToPointer`、`:173`。AXへの書き込みなし) 。`close`だけは例外で、破壊的な操作なので実際のkey window (focus) に対して動く。`SelfTestDisplayRouting.swift`がfixtureで検証する。

## Status barの設計

same binaryの`mac-overflow-overview bar` processがstatus barを描く
(daemonと別processなのでcrash影響がlayoutと分離する)。

- **表示**: 背景無色透明の各display上端strip (旧barの
  `color=0x40000000` tintは撤去済み)。高さは
  実測のnative menu bar (WindowServer layer 24 = 57pt) に一致させ、隙間を出さない。
  native menu barを持たないdisplay (BetterDisplayの仮想screen等) は
  `visibleFrame` の上端insetが0のままbarだけ被さるため、
  `MonitorInfo.barTopReservation` がwork area上端に不足分を予約する
  (24ptのscaled menu barなら33pt。insetがbar高以上なら予約なし)。
  中央clusterはclock — 書式
  `%Y/%m/%d %H:%M:%S` で全display中央、秒粒度で毎秒再描画。clickすると
  カレンダーpopup (月送り‹ › / 「今日」 / 日曜始まりグリッド・本日丸付き) を
  toggle — hoverでは開かない。menu bar帯のpointer eventはsystemに握られる
  ため、押下位置・押下状態のpoll (`NSEvent.mouseLocation` +
  `pressedMouseButtons`、権限不要、20Hz) で押下開始を検知する。popupは
  popup外をclickするまで開いたまま (outside click dismiss)。
  card列 (Pi/Codexの稼働状況、`AgentMonitor.swift`) は**session単位** — piはlive pidごと、
  codexはfresh rolloutごとに1枚ずつ、各cardが自身のWORKING/IDLEと識別label
  (session cwdのbasename) を持つ (kind集約の "0/2" 表示は廃止)。
  メニュー項目が描かれない中央予約帯 (notch画面はnotch左端、それ以外は中央clock slot) の
  手前に右揃えで置く — macOS 26はApple menu・app menusが左端に常に描かれ、
  level 24のbar内容はその下になるため、左端に置くとcardの左上の角がApple menuに隠れる実測。
  右cluster (disk/deepseek/battery/volume) とworkspace番号表示 (旧左cluster) は
  撤去済み — daemonへのstatus poll・workspace click切替導線も同時に廃止し、
  bar processはdaemon非依存。window levelはmainMenu (24) — macOS 26では
  _HIHideMenuBar=1でもmenu barが描画されるため、backstop (-20) では隠れる
  実測に基づく (statusBar+1=26はmenu bar帯の操作を奪うため却下、23は
  systemに押し下げられるため却下)。menu類 (popUpMenu=101) よりは下。
- **click**: clock → カレンダーpopup (2列: 左 = calendar、右 = DNS切り替え
  card列)。DNS cardは`networksetup -setdnsservers`でCloudflare/Google/DHCPを
  切り替え (set後にgetで読み戻した実際の状態を表示)、card右端の実測latencyは
  popupを開くたびに`dig`で測定 (min of 2、cache付き — 詳細は`BarDns.swift`)。
- **data源**: clock = 秒境界timer (%Y/%m/%d %H:%M:%S) /
  agent monitor = lifecycle報告とsession file検出の多層構成でcardはsession単位 (`AgentMonitor.swift`)。
  1. lifecycle報告 (権威): `~/.pi/agent/extensions/`へ置くpi拡張
     (`agent-integrations/pi-agent-state.ts`) がlifecycle eventごとに
     `~/.local/state/mac-overflow-overview/agents/<pid>.json`へworking/idleとcwdを報告。
     LLM応答待ちとユーザー入力待ちを区別できるのはagent自身だけ (両方とも
     sleepするためpsのCPU/stateでは不可能) ので、報告がある間はそれだけを信じる。
     pi card = live pidごとに1枚。
  2. session file末尾検出 (fallback): 拡張install前に起動したpi (reportのないpid) は
     libprocでcwdを取りそのcwdの最新session fileの末尾から判定。turn開始eventを
     外部hookに露出しないcodex (`notify`は`agent-turn-complete`のみ) はfresh rollout
     ごとに1枚、末尾エントリから判定 (livenessを付けられないためworking表示は
     mtime鮮度3分、card存続は同10分で抑える)。
  起動プロセス発見・recordの生存確認・crash残留record掃除は常に`ps -axo
  pid=,command=`の15s周期走査 / DNS状態 = `networksetup -getdnsservers` (popupを開くたびに読み取り)
- **remote agent session (常時ssh stream)**: `[bar] remote-agent-hosts`
  (config.toml、`services.mac-bar.remoteAgentHosts`が生成) に列挙したSSH先でも
  同じ拡張 (`homeConfigurations.remote`が配置 — piは`~/.pi/agent/extensions/`を
  自動読込するためdevShell由来のpiでも有効) がrecordを書く。barはhostごとに
  常時ssh接続を張り、remote側の1s変化検出loop (liveness判定はremote側の
  `kill -0`、globは使わない) が`---`終端frameでstreamするrecordを着信即座に
  card反映する (~1s。localの15s scanと同等)。接続断はexponential backoffで
  再接続、最終frameは90s保持して点滅防止。
- 出力一致契約 (書式・glyph codepoint・色alpha) はself-test
  (`SelfTestBar.swift`) が値そのままで固定する。

## 壁紙picker

画面の左端に、壁紙のthumbnailの一覧を表示するpickerを置く。pickerは`plugins/Wallpaper/`のpluginである (`WallpaperPanel.swift`、`WallpaperSettings.swift`) 。side panelのdockとは逆に、tiling areaの予約を取らない。開いている間だけtilingの上に浮くtransientなoverlayで、選択、outside click、toggleで閉じる。

- 一覧は`[plugin.wallpaper] directory` (`plugins/Wallpaper/WallpaperSettings.swift:7`) の画像のfileを拡張子でfilterして名前順に並べる。file名を`00-`、`01-`のようにzero padすれば、その並びが表示順になる。
- thumbnailはImageIO (`CGImageSourceCreateThumbnailAtIndex`、`Sources/OverflowKit/Support/WallpaperCache.swift:68`) で縮小してdecodeし、backgroundのqueueで順次差し込む (URLとmtimeのcache付き) 。decode前は薄いplaceholderのcardである。
- clickで全desktopへ適用する。AppleScript (`tell application "System Events"`) を`/usr/bin/osascript`で実行し (`plugins/Wallpaper/WallpaperPanel.swift:204`、`:322`) 、成功したらpickerを閉じる。初回だけAutomation (System Events) のpermissionのpromptが出る。拒否されたらdaemon.logに記録され、pickerは開いたままになる。適用の後、coreの`DesktopImage` (`Sources/OverflowKit/Support/DesktopImage.swift`) が`desktopImageURL`とmtimeの変化を検出して`desktopImageChanged`を通知する (`shouldEmit`、`:26`) 。overviewの背景cacheはURLとmtimeがkeyなので、次回のopenで新しい壁紙を拾う。
- 現在の壁紙は`NSWorkspace.desktopImageURL`とsymlinkの解決で突き合わせ、active gradientの枠 (overviewのfocused windowと同じring) で強調する。
- 開閉は、画面左端のtoggle strip (右端のside panelのstripと同じ透明なstrip) 、IPC `wallpaper:toggle`、`wallpaper:on`、`wallpaper:off`。開閉の状態は持たず、daemonの起動時は常に閉じている。
- 高さは内容に合わせて縮み、溢れたらscrollする。幅は固定である (`WallpaperPanelController.panelWidth`、`plugins/Wallpaper/WallpaperPanel.swift:16`) 。directoryに画像が0件なら、「壁紙がありません」の1行分の高さで開く。

経緯。2026-11にcoreからpluginへ移り、`[wallpaper]`のkeyは`[plugin.wallpaper]`になった。壁紙の変更の検出は、pickerが直接通知する形から、coreの`DesktopImage`が通知する形になった。

## solid-black mode

壁紙が真っ黒の単色のときだけ、このrepositoryが持つ半透明のsurfaceを「透ける表示」から「完全な黒」へ切り替える。それ以外の壁紙では何も変わらない。kittyの色は`plugins/KittyTint/`のpluginが持ち、barのfillと判定はcoreの`Sources/OverflowKit/Support/WallpaperTint.swift`が持つ。

- 判定は内容に基づく (`WallpaperTint.isSolidBlack`、`Sources/OverflowKit/Support/WallpaperTint.swift:8`) 。壁紙fileを24px以下のthumbnailに縮小してdecodeし、全pixelがほぼ不透明で、全channelが`[kitty] solid-black-threshold` (既定8) 以下のときだけ真っ黒と判定する。読めないfileは「真っ黒ではない」扱いである。
- bar。fillを無色透明から完全不透明の黒へ変える (`BarStyle.backgroundAlpha(solidBlackWallpaper:)`、`Sources/OverflowKit/Model/BarStyle.swift:10`) 。文字色はそのままである。
- kitty。全remote control socketへ`kitty @ --to unix:… set-colors --all --configured`を放送する (`Sources/OverflowKit/Support/WallpaperTint.swift:61`) 。対象はruntimeで色を変えられるsurfaceのうちdotfilesが値を持つkey (`background`、`active_tab_background`、`inactive_tab_background`) を`[kitty] solid-background` (`#000000`) へ、`active_tab_foreground`を`[kitty] solid-foreground`へ (`Sources/OverflowKit/Support/Config.swift:63`、`:253`) 。戻るときは同じkey setをdotfilesのkitty.confから導出した値 (`[kitty] normal-background`など、`:254`) でpushし直す (明示的な`--configured`での復元) 。`set-colors --reset`は使わない。既存のwindowは戻るが、新規のwindowが読むconfiguredの色は戻らないからである (kitty 0.48.2で実証) 。`background_opacity`は触らない。真っ黒の壁紙の上では`0.7 × #000000 = #000000`なので、ctrl+kとctrl+jの動的なopacity操作はそのまま生きる。
- macOSのtitlebarはruntimeでは変えられない (`set-colors`は`macos_titlebar_color`を受け取るが適用しない) 。kitty.confへ`macos_titlebar_color background`を追記して背景色に追従させる。起動時のoptionなので、導入時に一度kittyの再起動が要る。
- watchの分担。coreの`DesktopImage`が最初の画面の`desktopImageURL`とmtimeをsampleし、変化を`desktopImageChanged`として出す (`Sources/OverflowKit/Support/DesktopImage.swift`) 。barのfillはbar processが切り替える。kittyへのpushは`Engine.start`、`reload-config`、`Engine.sessionSpaceDidChange()`のタイミングでやり直す (`PluginHost.refreshDesktopImage()`) 。両方のpushは冪等である (同じ色のset-colorsは無変化) 。
- 既知の限界。DockやSpotlightから直接起動したkittyや、壁紙の素早い切替中に前のmodeの色で生まれたwindowは一瞬ずれる。barは`reassertIntervalTicks` (30、`Sources/OverflowKit/Support/WallpaperTint.swift:86`) ごとに現在のmodeの色を再assertするので自動で収束する。`[kitty] command` (`Sources/OverflowKit/Support/Config.swift:251`) を空にすると、kitty側だけ無効にできる。

経緯。2026-11に、`[wallpaper] solid-black-threshold`は`[kitty] solid-black-threshold`になり、壁紙の検出はcoreの`DesktopImage`に一本化された。

## self-test の隔離

self-testのengineはsessionを観測しない。`SelfTest.isolatedEngine` (`Sources/OverflowSelfTests/SelfTestDisplayIsolation.swift`) は、window listをfixtureで`readPointerLocation = { nil }`、`engine.desktopImage.read`をnilを返すclosureに差し替える。実pointerを読むengineは、`pan`のsettleがfocusをpointerの下のwindowへ渡すため、操作中のsessionに依存して落ちる (RB-16、2026-11) 。空間通知の仮説は退けた (20msごとに15の名前を投稿しても失敗は0) 。pointerが必要な検査は自分でpointerを注入する。

fixtureはengineにsnapshotを渡し、liveの参照を渡さない。`SelfTestFaultsCatalog.swift`の`FixtureWorld`は状態を`NSLock`の後ろの`FixtureState`に持ち、scanは1つのcopyを読む (`fixtureScansReadASnapshot`) 。stdlibの特殊化されていない`Set`と`Dictionary`のin-placeのmutationは、mutation中にtag付きのwordをpropertyへ置く。同期しないreaderがCocoaの経路を取ると`objc_msgSend`がfaultする (SIGSEGV、SIGABRT) 。lockを外した版は20回中20回crashし、lockの後は72回で0回だった (RB-18、2026-11) 。

`tools/selftest-stability.py`は`crashed`を出す。crashは`check failed`の行を残さないので、それ以前は見えなかった。

開いているものが2つある。RB-19は`WorkspaceSlideProxy.isActive(on:)`のproductionのraceである ([workspace切替の追従性と詰まり](#workspace切替の追従性と詰まり)) 。RB-17は`SelfTestPanel.swift:671`の2.5秒のbudgetで、高負荷のとき1回落ちた。原因は未特定である。

## `OverflowKit`の`-enable-testing`のcost

`--self-test`と`--bench`は`Sources/OverflowSelfTests/` (`OverflowSelfTests`) に入る。`-enable-testing`のcostを`--bench`のmedian (5回) で比べた (2026-11-26) 。Xcode 27.2のbuildでは、flagなしの単一moduleに対してflagありは0.97から1.02倍、3 moduleに分けた場合は0.97から1.03倍だった。nix (swift 5.10.1) のbuildでは、分ける前に対して0.92から1.00倍だった。いずれもrun間の揺らぎの中にある。

## 回帰testの内容

- `SelfTestLifecycle.swift` (74検査) は、実際のengineの入口を通る回帰testを持つ。native Spaceの往復と画面間のfocusのflip、切替前のpublicationとpanとfocusの要求の無効化、不可視のwindowの誤ったretagと誤った採用の防止、駐機と複数画面の所属、新規、floating、panel、遅延採用のSpaceのgate、caps overlayにfocusがある間のsnapshotの整合、画面の切断時のworkspace IDの衝突による状態の消失を検証する。
- `SelfTestSpaceRouting.swift` (44検査) は、focusのflipの後のdisplay localの往復と他のdisplayの編集とfocusの維持、queueに入ったAXと遅延したresultの取消、遅いtitleのgate、拒否されたfocusの原子性、panelのdestinationの認可、dragとresizeのoriginの取消、他のdisplayのgestureの維持、同じSpaceへ戻っても失効するgeneration、hibernate中に所属が変わったwindowのdisplay localのpruneを検証する。fakeのAX elementと一時state pathを使い、daemonを起動しない。
- `SelfTestDisplayIsolation.swift` (56検査) と`SelfTestSpaceTopology.swift` (25検査) は、別のdisplayのpan、animation、focusを保つ切替、構造変更の前のmoveの認可、移転後の旧final snapとtargetの消去の防止、snapshotのdecodeと確認、unknownからの回復、共有するSpace、UUIDの再構成を検証する。保存のownerはdisplayのUUID、native SpaceのID、WindowServerのlifetimeで照合する。schema v10 (`StatePersistence.currentVersion`、`Sources/OverflowKit/Persistence/StatePersistence.swift:4`) は休眠したcontextと元の画面座標も保存する。v9以前からのmigrationでは、存在しなかったcontextや座標やownerを捏造しない。`status.monitors[]`の`nativeSpace`と`publicationSuspended`で、可視のcontextの認可の状態を確認できる。複数の実画面とAXのclampと駐機の露出の受入は別途必要で、これらのfixtureは代替にならない。
- `SelfTestRestart.swift` (80検査) は、Cmd+Qの後の自動focusによるworkspaceとpageの移動の防止、画面の切断とmirroring相当の縮退と再接続、切断中の再起動、休眠したnative Spaceの復元、起動直後のAXと画面情報の待機、WindowServerの列挙の失敗を検証する。daemonの停止中に切断されたdisplayのうち、生存する画面へ移動したwindowは接木し、駐機中や別のcontextにあるwindowは元の所属を保つ。

経緯。これらのsuiteは2026-11の堅牢化の波で追加された。

## runtime-place-latency.shの計測

`tests/runtime-place-latency.sh`は、専用の一時workspaceとtestが所有するkittyのwindowだけをfixtureにして、CGWindowListのboundsのpollingで、open、column数の変更、方向move、pan、burstとsupersede、workspaceのmoveとfollow、closeの各publicationを測る。既存のuserのwindowは動かさない。

- triggerのprocessの起動から最終frameまでのend-to-endの遅延が予算内 (`TILING_MS`、既定100ms) であることを検証する。実行中のdaemonのstore pathが選択したCLIのbuildと一致することを先に検証する。比較はpathだけで、同じpathの古いdaemonは通る。
- fixtureのwindowだけを監視する。120Hzの1 display interval以上滞留した最終以外のframeを中間frameの露出として失敗とし、change eventの個数は使わない。
- 新規windowの採用はpointerのmonitorに従うので、runはpointerを計測対象のmonitorのworkAreaの中央へ動かし、終了時に元へ戻す。複数monitorを接続しているときは`--monitor DISPLAY_ID`で対象を選ぶ。`workspace`と`columns`はすべて`--monitor`付きで送る。fixtureのworkspaceはそのmonitorの最大workspace ID + 1で、column数はそのmonitorの`visibleColumns`を読む。
- 各計測の後に`status`の`delivery`をpollし、`settling == false`、`outstanding`が空、`gaveUp`が空になるまで最大3秒待つ。fixtureのwindowが`unplaced`に現れた計測と、`gaveUp`にfixtureのidが現れた計測は失敗にする。`delivery`のkeyが欠けたstatusは、そのschema以前のdaemonとしてその場で失敗させる。
- 1回のrunは1 monitorを測り、最終行にmonitor idを出す。kittyとkitten (remote control) が必要である。
