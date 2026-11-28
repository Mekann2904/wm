# mac-overflow-overview の設計

この文書は`mac-overflow-overview`の設計を説明する。現在のcodeがどう動いているか、その理由、そして触るときの注意を置く。引くための事実 (command、設定key、既定のbind) は[README](../README.md)にある。`path:line`は`pkgs/mac-overflow-overview/`からの相対pathである。

## 概要

`mac-overflow-overview`はmacOSのwindow managerである。Hyprlandのoverflow-columns pluginと同じlayout model (横に並ぶcolumn、画面外へ駐機するworkspace、pan) を、Accessibility API (AX) と画面外への駐機で実現する。SIPは無効化しない。compositorは持てないので、他のappのwindowをAXで動かし、自分のpanelで見た目を補う。

daemonがmodel (monitor、workspace、windowの所属) を1つ持ち、それが唯一の真理である。windowの実際の位置はdaemonの書き込みとappの自己主張の競合なので、書き込みの後に検証し、reconcileでmodelへ戻す。機能のうちcore (windowの配置) でないものはpluginとして`plugins/`に置き、nix buildが選ぶ。

## 主要な概念

- **`WindowId`**。`CGWindowID`である。WindowServerがwindowの生存期間中に一意に振る。daemonの再起動を跨いで不変なので、state.jsonのkeyでもある。
- **`WindowRecord`と`WindowCatalog`** (`Sources/OverflowKit/Windows/WindowCatalog.swift:51`) 。window serverから見たwindowの台帳。既知のframe、採用の分類、scanのgenerationを持つ。floatingの主張は`[WindowId: Set<String>]`でownerごとに記録し、`floatingWindowIDs`はそのunionである。
- **`Box`** (`Sources/OverflowKit/Model/Geometry.swift`) 。整数のscreen座標の矩形。layoutの計算は`Double`で、書き込みの直前に丸める。
- **`WorkspaceState`** (`Sources/OverflowKit/Model/Model.swift:86`) と**`LayoutPolicy`** (`:53`) 。1つのworkspaceのcolumn構造、viewport、focused、floating、maximized、zenと、表示するcolumn数などのpolicy。layoutの純粋計算はすべて`Model.swift`の静的関数 (`planMove`、`planInsertion`、`reconcile`、`pageAtViewport`) である。
- **`WorkspaceStore`** (`Sources/OverflowKit/Spaces/WorkspaceStore.swift:22`) 。monitorごとのworkspaceの一覧と、activeの選択。monitor×workspaceがmembershipのcanonicalな単位である。
- **`MonitorInfo`と`DisplayIdentity`** (`Sources/OverflowKit/Model/MonitorInfo.swift:7`) 。`NSScreen`から読んだmonitorのid、UUID、workArea。`DisplayIdentity`は保存のkeyで、UUIDが無いdisplayではruntime idから作る。
- **publicationとgeneration** (`Sources/OverflowKit/Engine/LayoutPublication.swift`) 。1回のlayout変更から、frameの書き込み、検証、settleまでを1つのpublicationとして数える。`LayoutGenerationSequence` (`:17`) がmonitorごとのgenerationを発行し、`LayoutPublicationCoordinator` (`:29`) が完了を`commit`、`fallback`、`ignore`に判定する (`:45-54`) 。
- **`Animator`と`FrameApplier`** (`Sources/OverflowKit/Engine/Animator.swift:50`、`Sources/OverflowKit/Engine/FrameApplier.swift:5`) 。`Animator`は補間のtickを持ち、`Kind` (glide、workspaceSlide) ごとに排他する。`FrameApplier`はwindowごとの最新targetへcoalesceし、per-PIDのAX laneで書き込み、検証する。
- **AX lane** (`Sources/OverflowKit/Windows/AXKernel.swift`) 。pidごとの直列queue。同じappへのAX呼び出しはここで直列化され、他のappとは並列に進む。呼び出しには`AXUIElementSetMessagingTimeout` (`:208`) の20msが掛かる。
- **slide proxy** (`Sources/OverflowKit/Slide/WorkspaceSlideProxy.swift:3`) 。workspace切替の見た目を、real windowを動かす前にsnapshotのpanelで滑らせる。captureには150msのhard deadlineがあり、超過すれば即時の実publicationへ落ちる。
- **sessionの盲目** (`Sources/OverflowKit/Spaces/SessionSight.swift:4`) 。画面のlockとfast user switchingの間、AXはwindowを見えなくする。`SessionSight.blind`の間は、消失をcloseとみなさず、modelを壊さず、state.jsonを書かない。
- **plugin** (`Sources/OverflowKit/Contract/Plugin.swift`) 。`OverflowPlugin`は`init(context:)`、`start`、`stop`、`prewarm`、`reload(context:)`を持つ。`PluginContext`は`host` (`PluginHostHandle`、`Sources/OverflowKit/Engine/PluginHost.swift`) と`settings` (`PluginSettings`、`Sources/OverflowKit/Support/PluginSettings.swift`) を渡す。`host`はchordの登録、floatingの主張、`refreshDesktopImage()`を提供する。`settings`は`[plugin.<名>]`のcursorで、未読のkeyを報告する。
- **`ConfigLoad`** (`Sources/OverflowKit/Support/SettingsDocument.swift:19`) 。`Config.load(path:)` (`Sources/OverflowKit/Support/Config.swift:98`) の結果。config、issueの一覧、sectionごとの行を持つ。throwするのはfileが読めないときだけである。
- **chordと`KeyMap`** (`Sources/OverflowKit/Contract/Chord.swift`、`Sources/OverflowKit/UI/KeyMap.swift`) 。chordはkeyと4つの修飾子 (Command、Option、Control、Shift) の組。lookupはuserの`[binds]`、pluginのchord、`KeyBindings.default` (`Sources/OverflowKit/Engine/KeyBindings.swift:50`) の順に1つの規則で引く。

## 動き

### 起動

`Sources/CLI/main.swift`が`InstalledPlugins.plugins` (`Sources/CLI/InstalledPlugins.swift`、`tools/plugin-list.py --emit-swift`の生成物) を`App.runDaemon`に渡す (`:36`) 。`Daemon/Invocation.swift`は`--config PATH`を先頭でのみ読む。

daemon (`Sources/OverflowKit/Daemon/DaemonMain.swift`) は、`Config.load`を読み、pluginの`static var commands`を構築の前に登録し (`:98-101`) 、pluginを`PluginContext`で構築する (`:103-108`) 。`Engine.start` (`Sources/OverflowKit/Engine/Engine.swift:338`) がreconcileのtimer (2秒、`:355`) を立て、pluginの`start` (`Daemon/DaemonMain.swift:164`) と`prewarm` (`:202`) を呼ぶ。終了は逆順で、`prepare-restart` (`:249`) がstateの保存とwindowの復帰を先にさせる。

barは別processである (`App.runBar`、`Sources/CLI/main.swift:41`) 。panel、clock、calendar popup、tintを持ち、pluginは今は構築しない (Phase 5で`BarPlugin`が加わる) 。

### 入力からframeまで

```mermaid
sequenceDiagram
    participant Tap as InputController (CGEvent tap)
    participant Engine
    participant Model
    participant Anim as Animator
    participant Appl as FrameApplier
    participant Lane as AX lane (per PID)
    participant App
    Tap->>Engine: chord / Option+wheel / Option+click
    Engine->>Model: planMove / planInsertion / pan
    Model-->>Engine: 新しい WorkspaceState
    Engine->>Engine: resolveTargetBoxes (publication の target)
    Engine->>Anim: animate (generation を持たせる)
    Anim->>Appl: 補間 frame
    Appl->>Lane: position / size
    Lane->>App: AXUIElementSetAttributeValue
    Appl->>Appl: 50ms 後に WindowServer probe
    Appl-->>Engine: 着地 / 不一致 (isConstrained)
    Engine->>Engine: settle (park, relayout, raise)
```

- 入力はdaemon自身の単一のCGEvent tapが所有する (`Sources/OverflowKit/UI/InputController.swift`) 。mouseのchordの修飾子はOptionである。keyのchordは`KeyMap`で解決し、IPCと同じdispatcherへ流れる。英数keyの長押しはhome rowのchordで、速いtapのときだけ合成eventを再送してIMEの切替を保つ。
- 構造の変更はすべて`Model`の純粋関数が新しいstateを作り、`Engine`はそれを採用する。`Engine.resolveTargetBoxes` (`Sources/OverflowKit/Engine/Engine.swift:497`) が各windowのscreen上のtargetを出す。このとき、maximize、zen、caps overlayの退避、駐機はboxの差し替えとして上書きする。column modelは無傷である。
- frameは`Engine.alignBoxPreservingSize` (`:483`) で位置とsizeを別々に丸める。端を独立に丸めると、panのたびにwindowが1px resizeされ、terminalが再描画する。
- 書き込みは`FrameApplier`がwindowごとの最新targetへcoalesceする。未変化のframeとsupersede済みのframeは書かない。書き込みの`success`はappがframeを適用したことを保証しないので、50ms後にWindowServerをprobeし、不一致なら2回まで書き直し、それでも違えばappのframeを受容する (`FrameApplier.isConstrained`) 。
- publicationの完了は`Animator`のanimationの完了で、`LayoutPublicationCoordinator.complete`が`commit` (そのtargetでsettle) 、`fallback` (全体をsettle) 、`ignore` (何もしない) を返す。supersedeされた古いpublicationの完了が、進行中のslideへ割り込まない。
- 予算は`InteractionLatencyPolicy` (`Sources/OverflowKit/Support/InteractionLatencyPolicy.swift`) が持つ。入力から最初の補間frameまで100ms (`endToEndSeconds`) 、animationの最長も100ms、AX呼び出しのtimeoutは20msで同一PID内のpublicationでは25msを分配する (下限8ms) 。`duration-ms = 0`が既定で、そのときは即時に適用する。

### windowの作成と破棄

```mermaid
flowchart LR
    A[AXObserver created] --> B[classifyCreated]
    L[launch watch / reconcile] --> B
    B -->|標準 window| C[adoptCreatedWindow]
    B -->|未応答| W[warm-up ladder] --> B
    C --> D[relayoutSnapSplit<br/>新規 window は即時]
    D --> E[0.6秒後に再 assert]
    X[AXObserver destroyed] --> P[生存 probe ladder]
    P -->|消えた| F[catalog.forget と reflow]
    P -->|生きている| G[morph として破棄]
```

- 採用の経路は3つある。created通知、app起動時のtargeted probe、reconcileでの単独採用。どれも`WindowCatalog.classifyCreated` (`Sources/OverflowKit/Windows/WindowCatalog.swift:482`) で分類し、`Engine.adoptCreatedWindow` (`Sources/OverflowKit/Engine/EngineEvents.swift:214`) から入る。標準のsubroleならAXの読み取りは2回で、frameとowner名はwindow serverのqueryから取る (`NewWindowDraft`、`:6`) 。
- 新規window自身はanimationに入れず、目標frameを即時にpublishする (`Engine.relayoutSnapSplit`、`Sources/OverflowKit/Engine/Engine.swift:649`) 。隣接windowのreflowだけが動く。0.6秒後にもう一度targetを書く (`EngineEvents.swift:273`) 。appの出現animationが自分のframeを上書きするのに勝つためである。
- 破棄はprobe-firstである。AXのdestroy通知はwindow serverがwindowを落とすより早く届く。単一windowの生存probeを専用のqueueで回し、最後まで生きていればdestroyとrecreateのmorphとして通知を破棄する。確認後は`WindowCatalog.forget` (`:440`) で1件だけ消す。Chromium系のappはAXの書き込みでAX treeを組み替えるので、destroy通知が飛んでもwindowは生きている。dockのwindowはfull window listで再検証する。
- 新規windowの移動は`DragGate.minimumAge` (0.65秒、`Sources/OverflowKit/Engine/Engine.swift:787-789`) の間はdragと解釈しない。枠のresizeは通知の種別ではなく観測したsizeで分類する (`WindowChangeInterpreter.isResizeObservation`、`Sources/OverflowKit/Engine/WindowChangeInterpreter.swift:105`) 。dragは同時に1つのwindowだけarmする (`mayArmDrag`、`:91`) 。

### workspace切替とpan

- 切替は`WorkspaceSlideProxy`がsnapshot panelで見た目を先に動かし、real windowのpublicationはcoverの下で進む。proxyの実行中に次の切替が来たら`finishNow()` (`Sources/OverflowKit/Slide/WorkspaceSlide.swift:248`) で即着地してから実行する。`Engine.slideInFlight` (`Sources/OverflowKit/Engine/EngineSlide.swift:4`) はAXのanimationとproxyを1つの真理にまとめ、reconcile、launchのprobe、dragの解釈、follow-mouseのgateがすべてこれを見る。
- 空のworkspaceは、自分がいる間だけ実在する。切替の着地でpruneし、次の切替先はindexではなくworkspace IDで選ぶ。
- panは`Engine.pan(monitorID:direction:steps:)` (`Sources/OverflowKit/Engine/EngineNavigation.swift:312`) が1回のmutationとして適用する。横panのglideは`Engine.panSlidePlan` (`Sources/OverflowKit/Engine/EngineSlide.swift:57`) が、進入するcolumnをside edgeの1ptのstripにstageしてから滑らせ、退場するcolumnは反対側のstripまで滑らせる。publication完了のsettleがcorner駐機のframeを書く。workspaceの端は切替と同じ縦slideである。
- 駐機は`Parker.parkedFrame` (`Sources/OverflowKit/Engine/Parker.swift:5`) が出す。WindowServerは完全に画面外のwindowに40×28ptの可視のsliverを強制するので、bottomのcornerと1ptだけ交差させる。cornerは`ParkCorner` (`Sources/OverflowKit/Contract/Parking.swift`) が選ぶ。駐機zoneの縦の許容は`parkZoneBottomTolerance` (30pt、`:50`) である。
- focusの意図は`FocusArbiter` (`Sources/OverflowKit/Engine/FocusArbiter.swift`) が持つ。daemonのfocusの書き込みがappをactivateすると、まず旧key windowのfocus eventが届く (echo) 。intentの存続中 (`intentWindow`の3秒、`:4`) の「同じappの別window」の報告はechoとして無視し、intentの書き込みを上限2回まで再実行する。`AXRaise`はactive workspaceのwindowだけに許す (`raiseEligible`、`:126-129`) 。kittyは`kAXFocusedWindowAttribute`への書き込みをerrorなしに黙殺するので、`AXKernel.focus(_:raise:)` (`Sources/OverflowKit/Windows/AXKernel.swift:464`) は書き込みの前に1回だけraiseする。

### overview

- 開閉は`Engine.setOverview(open:monitorID:)` (`Sources/OverflowKit/Engine/EngineOverview.swift:248`) である。cardの列は実在するworkspaceだけを描く (`overviewWorkspaces`、`:53`。`OverviewModel.planContent`、`Sources/OverflowKit/Model/OverviewModel.swift:170`) 。空のworkspaceはcardにならない。
- captureはnativeの解像度で受け取り、縮小は自分で`.high`で行う (`Sources/OverflowKit/Windows/Capture.swift:64`、`:67`) 。ScreenCaptureKitに縮小を頼むと、hintを無視して中間の解像度でdecodeする。captureの開始順はactive workspaceのwindowからである。
- dragの配置予覧は`planOverviewDrop` (`:104`) がmodelの純粋計算で出し、dropは`overviewDrop` (`:136`) が1回のmutationとして適用する。dropの判定点は、pointerがcardの外にあればcardの中心、中にあればpointer位置である (`EngineGestures.dropJudgingPoint`、`Sources/OverflowKit/Engine/EngineGestures.swift:159`) 。keyboardの選択は`commitOverviewSelection` (`:224`) がfocusとtilingareaのpanをそろえる。
- panelはcloseでも破棄しない。`OverviewCoordinator.prewarm()` (`Sources/OverflowKit/UI/Overlay.swift:84`) が起動時に各monitorのpanelを不可視で1回openし、初回の表示のcostを起動時に払う。
- side panelのdock windowはworkspace modelの外にある。`EnginePanel.panelReservedWidth` (`Sources/OverflowKit/Engine/EnginePanel.swift:18`) がmonitorの`[panel] width-fraction`と`width`からreservedを計算し、`tilingArea` (`Sources/OverflowKit/Engine/Engine.swift:410`) が引く。採用はtype一致、標準subrole、 他のmonitorのworkspaceに所属しない、`floatingWindowIDs`に無い、の条件である。

### reconcile

2秒ごとに (`Sources/OverflowKit/Engine/Engine.swift:355`) 走る。読み取りのphase (`WindowCatalog.refreshAsync`、`Sources/OverflowKit/Windows/WindowCatalog.swift:128`) はscan queueで、適用のphaseだけがmainに戻る。`Engine.shouldDeferReconcile` (`:329`) は、入力の直後と未書き込みのframeが残る間は適用を次のtickへ延ばす。

- `healModel` (`Sources/OverflowKit/Engine/EnginePublication.swift:5`) は、所有者のないtiledとfloatingのwindowを回収し、非activeのworkspaceやpage外のwindowが画面へ逃げたら駐機へ戻す。workspaceの選択とfloatingの保存frameは保持する。
- `observeKnownApps` (`Sources/OverflowKit/Engine/EngineReconcile.swift:406`) はAXObserverの登録を検査する。登録は両方のaddが成功したときだけcommittedで、`rearmApp` (`Sources/OverflowKit/Windows/WindowObserver.swift:291`) はremoveからaddの順で初回登録として意味のある成否にする。
- `adoptFrontmostFocus` (`:143`) は、明示的な選択だけを外部のfocusとして採用する。focusの報告だけでは選択とみなさない。

### 画面とsessionの変化

- 画面listの再構築 (`rebuildFromWindows`、`Sources/OverflowKit/Engine/EngineReconcile.swift:5`) で、空のlistは過渡状態として無視する。退場したcontextの空でないworkspaceは生存する画面へ接木する (`Sources/OverflowKit/Engine/EngineDisplays.swift:24-34`、`graftedFrom`) 。
- 盲目中は、windowの消失をいくつpassが経てもcloseとみなさない (`PresencePolicy.verdict`、`Sources/OverflowKit/Model/Presence.swift:14`) 。`healModel`はcatalogにないidをstripしない。`snapshotForPersistence` (`Sources/OverflowKit/Engine/EnginePersistence.swift:94`) は書き込みをskipする。restoreは`Engine.restorePlan` (`:270`) が決め、盲目中はsnapshotをfilterなしでinstallする。
- 持続化はmodel全体をstate.jsonへ書く (`StatePersistence`、`Sources/OverflowKit/Persistence/StatePersistence.swift`) 。schemaは`currentVersion` (10、`:4`) で、旧形式は`StatePersistenceMigration`が現在の`Snapshot`へdecodeする。

### plugin の一生

- 構築はdaemonだけが行う。commandは構築の前に登録し、chordは構築中に`host.add(chord:)` (`Sources/OverflowKit/Engine/PluginHost.swift:93`) で登録する。`Engine.PluginChords.add(_:owner:)` (`Sources/OverflowKit/Engine/PluginChords.swift:15`) は、既定のchordとの重複、英数key、同じchordの2人目のownerを拒む。
- 設定は`PluginSettings`のcursorで読む。悪い行は1つの`ConfigIssue`になり、そのkeyだけが既定値へ戻る。読まなかったkeyは未読として報告され、誰も主張しないsectionは`ConfigLoad.unclaimedSections(plugins:)` (`Sources/OverflowKit/Support/SettingsDocument.swift:75`) が1回だけ報告する。`reload-config`は`reload(context:)`で新しいcursorを渡す。
- floating windowの主張は`PluginHostHandle`の`claimFloatingWindow` (`Sources/OverflowKit/Engine/PluginHost.swift:121`) と`releaseFloatingWindow` (`:125`) で行う。owner名はhandleの構築時に決まる。主張はpluginの`stop`と`start`を越えて生きる。caps overlayが主張したwindowは、side panelの採用から除外される。
- desktop imageはcoreの`DesktopImage` (`Sources/OverflowKit/Support/DesktopImage.swift`) がsamplingし、`desktopImageChanged`を出す。pluginは`refreshDesktopImage()` (`:149`) で再samplingを頼める。

### nix build から binary まで

`pkgs/mac-overflow-overview.nix`が入口で、`pkgs/mac-overflow-overview-build.nix`がSwiftのderivationである。

- `src`はfilesetで、`Sources`、`plugins`、`tools`、`tests`、`Assets`、`README.md`、`Package.swift`、`embed-svg.py`だけをstoreへcopyする。buildは評価の時点のworking treeをcopyするので、nix buildはcleanなtreeで回す。
- 外部pluginは`pluginSources.<Name>`で渡し、buildが`external/<Name>/`へcopyする。pluginは`modules/api` (`OverflowKit`と`OverflowSelfTests`) だけに対してcompileされ、1本のbinaryにlinkする。`OverflowKit`は`-enable-testing`でcompileし、pluginはflagなしである。kitのinternalな宣言はpluginから見えない。
- `checkPhase`は`--self-test`、toolの`--self-test`と`--check` (`plugin-list.py`、`plugin-api.py`、`layer-gate.py`、`readme-tables.py`、`apple-api.py`、`nix-settings.py`) 、api-probe (coreのinternalをpluginから觸く4つのprobeが拒まれること) 、`tests/fixture-plugin`のcompileを走らせる。
- `settings`を渡すと、入口はbuildの出力に`share/mac-overflow-overview/config.toml`と`--config`付きのwrapperを足す (`pkgs/mac-overflow-overview-config.nix`) 。`settings`は生成されたschema (`pkgs/mac-overflow-overview-settings.nix`、`tools/nix-settings.py`が`Config.swift`のkey表から作る) に対して評価され、未知のkeyと型違いは評価のerrorになる。Swiftのbuildは再利用される。

## どこにあるか

layerの順序は`tools/layer-gate.py`の`LAYERS` (`:55`) が唯一の定義で、下のunitは上のunitをimportできない。

- `Model/`。`Box`、`WorkspaceState`、`LayoutPolicy`、`OverviewModel`、`Presence`、`MonitorInfo`、`BarStyle`。純粋計算。
- `Support/`。`Config`、`SettingsDocument`、`PluginSettings`、`InteractionLatencyPolicy`、`DesktopImage`、`WallpaperCache`、`WallpaperTint`、`Ipc`、`SingleInstance`。
- `Spaces/`。`WorkspaceStore`、`SpaceSight`、`SessionSight`。
- `Windows/`。`WindowCatalog`、`WindowObserver`、`WindowChangeInterpreter`、`AXKernel`、`Capture`。
- `Persistence/`。`StatePersistence`とmigration。
- `Slide/`。`WorkspaceSlideProxy`と`WorkspaceSlide`。
- `Contract/`。pluginとbarに見せる語彙。`Plugin`、`Chord`、`Parking`。
- `Bar/`。bar process。panel、clock、calendar popup、tint。Phase 5でagent monitor、DNS、controller modeがpluginへ移る。
- `Engine/`。`Engine`とその分割 (`EngineFocus`、`EngineNavigation`、`EnginePanel`、`EngineZen`、`EngineMaximize`、`EnginePublication`、`EngineReconcile`、`EnginePersistence`、`EngineEvents`、`EngineSlide`、`EngineGestures`、`EngineDisplays`) 、`Animator`、`FrameApplier`、`LayoutPublication`、`Parker`、`FocusArbiter`、`PluginHost`、`PluginChords`、`KeyBindings`。
- `UI/`。`InputController`、`KeyMap`、`Overlay` (overview) 、`ActiveBorder`、`SidePanelButton`。
- `Daemon/`。`DaemonMain`、`App`、`Invocation`。
- `Sources/OverflowSelfTests/`。`--self-test`のsuite。
- `plugins/<Name>/`。`CapsOverlay`、`KittyTint`、`Wallpaper`。各pluginは`Plugin.swift`の`Feature`、設定、self-testを持つ。
- `Sources/CLI/`。`main.swift` (合成根) と`InstalledPlugins.swift` (生成物) 。
- `tools/`。gateと生成器。`layout.py`、`layer-gate.py`、`plugin-list.py`、`plugin-api.py`、`readme-tables.py`、`config-usage.py`、`nix-settings.py`、`apple-api.py`、`comment-gate.py`、`selftest-stability.py`、`mutation-score.py`、`xref.py`。

## 注意点

- `AXRaise`を同じappの複数windowへ無条件に実行すると、model上のfocused IDが変わらなくてもWindowServerのkey windowが瞬時に切り替わり、入力途中のkey eventが別のwindowへ送られる。raiseは`FocusArbiter.raiseEligible`を通す。
- Caps Lockはpluginのchordである。coreのtap (`Sources/OverflowKit/UI/InputController.swift:107`、`:425`、`:456`) がkeyを消費した後にalpha-shiftを除いた補正のflagsChangedを再送し、HIDのlatchをresetする。握り潰すだけだと以降のkeyDownにcapsのflagsが載る。
- `FrameApplier.pending` (echoの表) はobserverのthreadから読まれるのでlockで守る。self-testのfixtureもengineにsnapshotを渡す (`FixtureWorld`、`Sources/OverflowSelfTests/SelfTestFaultsCatalog.swift`) 。stdlibの特殊化されていない`Set`と`Dictionary`のmutation中の読み取りはcrashする。
- self-testのengineはsessionを観測しない。`SelfTest.isolatedEngine` (`Sources/OverflowSelfTests/SelfTestDisplayIsolation.swift`) はpointerとdesktop imageをnilで注入する。実pointerを読むengineは、`pan`のsettleがfocusをpointerの下のwindowへ渡すので、操作中のsessionに依存して落ちる。
- SCStreamの`startCapture`はScreenCaptureKitの内部で約18ms間隔に直列化される。window数が多いと最後のthumbnailが遅れるので、`capture.startOrder` (`Sources/OverflowKit/Windows/Capture.swift:67`) でactive workspaceのwindowから始める。
- macOS 26はcaptureの開始時に各windowの左上へ66×20ptの`AXDialog` (title bar controlのmirror) を作る。`WindowCatalog.isThemeWidgetControlMirror` (`:540`) が`.unmanaged`にする。これを怠るとoverviewに小さな四角が増える。
- 駐機windowの実際のframeのtopは`bottom - 28`に着地する (WindowServerの縦clamp) 。駐機zoneの判定は`Parker.parkZoneBottomTolerance` (30pt) を使う。
- `catalog.records`のframeは2秒周期のscanでしか更新されない。駐機のsize源は`Engine.lastAppliedFrame` (`Sources/OverflowKit/Engine/EngineSlide.swift:22`) である。
- `comment-gate.py`はderivationの中では走れない (nixpkgsのswiftにSwiftParserが無い) 。push 前のlocalのgateである。
- `tools/xref.py`は`--skip Sources/OverflowSelfTests`無しではSourceKitが落ちる。
- 開いているもの。RB-19は`WorkspaceSlideProxy.slides` (`Sources/OverflowKit/Slide/WorkspaceSlideProxy.swift:6`) がmainで書き込まれ、`isActive(on:)` (`:18`) がAX laneのthreadから読むraceである。6並走のself-testでcrashする (`Sources/OverflowSelfTests/SelfTestLifecycle.swift:491`) 。RB-17は`SelfTestPanel.swift:671`の2.5秒のbudgetで、高負荷のとき1回落ちた。原因は未特定である。
