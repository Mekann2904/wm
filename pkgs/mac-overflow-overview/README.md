# mac-overflow-overview

macOS版overflow-columns daemon。Hyprlandのoverflow-columns pluginと同じレイアウトモデルを、
AX API + 画面外駐機による仮想workspace (SIP無効化なし) で実装する。

- 複数ディスプレイ設計（fixture検証済み、実機受入とsafe parkingは未完了）

## 構成

`Sources/OverflowKit/`は機能ごとのfolderに分かれる (`Engine/`、`Model/`、`Windows/`、`Spaces/`、`UI/`、`Bar/`、`Slide/`、`Persistence/`、`Support/`、`Daemon/`、`Contract/`)。self-testは`Sources/OverflowSelfTests/`、CLIは`Sources/CLI/`に置く。pluginは`plugins/`の下のfolder (`CapsOverlay/`、`KittyTint/`、`Wallpaper/`) に分かれ、nixの`plugins`引数がbuild時に選ぶ (repositoryの外のpluginはnix buildが`external/<Name>/`へcopyする。以下の表はこのrepositoryのfileだけを挙げる)。以下の表のpathは`<unit名>/<unit内の相対path>`である。

<!-- sources-counts -->
| ディレクトリ | 層 | ファイル数 |
|---|---|---|
| `Model/` | 1 | 8 |
| `Support/` | 2 | 13 |
| `Bar/` | 3 | 6 |
| `Spaces/` | 3 | 7 |
| `Persistence/` | 4 | 2 |
| `Slide/` | 4 | 2 |
| `Windows/` | 4 | 4 |
| `Contract/` | 5 | 4 |
| `Engine/` | 6 | 38 |
| `UI/` | 7 | 5 |
| `Daemon/` | 8 | 4 |
| `OverflowSelfTests/` | 8 | 50 |
| `CapsOverlay/` | 9 | 5 |
| `KittyTint/` | 9 | 1 |
| `Wallpaper/` | 9 | 4 |
| `CLI/` | 10 | 2 |
| `tests/` | - | 1 |
<!-- /sources-counts -->

moduleはcoreの`OverflowKit`と`OverflowSelfTests`、およびpluginごとの1つ。`Package.swift`は`plugins/`を走査してpluginのtargetを作る。`OverflowKit`は`Sources/OverflowKit/`、`OverflowSelfTests`は`Sources/OverflowSelfTests/`で`@testable import OverflowKit`により内部に触れる。`CLI/`はexecutableで両方と選択されたpluginに依存する。nix buildは選択されたplugin (`plugins/`のものと、`pluginSources`から`external/<Name>/`へcopyしたもの) だけを`swiftc`でcompileして1本のbinaryにlinkする。`@testable`のために`OverflowKit`は`-enable-testing`でcompileする (`Package.swift`の`unsafeFlags`)。pluginはflagなしで、nix buildでは`modules/api` (`OverflowKit`と`OverflowSelfTests`のmodule) だけに対してcompileするので、kitのinternalな宣言はpluginから見えない。

| ファイル | 役割 |
|---|---|
| `Model/Geometry.swift` | `Point`/`Box`基本型とcanonical述語 (`overlaps`/`clamped(into:)`/`visibleWithinWidth`/`insetBy`) |
| `Model/Model.swift` | C++ `Model` の正確なSwift移植。column構造、挿入規則、geometry、viewport |
| `Model/Audit.swift` | 不変条件の語彙 (`Invariant`/`AuditFinding`/`WorkspaceAddress`)、policy-freeな`layoutShape`と`groupRangeFits`、`WorkspaceState.audit` |
| `Model/OverviewModel.swift` | C++ `OverviewModel` の移植。workspace cardと遷移の幾何 |
| `Model/Bezier.swift` | hyprutils `CBezierCurve` の移植。`default`制御点 (0.0,0.75),(0.15,1.0) |
| `Model/BarStyle.swift` | status barの高さ・透過率・padding・フォント (`NSFont`)・文字色 (`NSColor`) の定数と関数 |
| `Model/MonitorInfo.swift` | monitorのid (`MonitorId`)・UUID・workArea/frame (`Box`)・backingScaleと、`NSScreen`からの一覧 (`MonitorInfo.all()`)、displayの同一性 |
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
| `UI/Overlay.swift` | monitorごとのNSPanel overview、選択・drag・keyboard・drag配置予覧 (card列は実在workspaceのみ)、Hyprlandと同じwindow枠 (active gradient/inactive、スケール追従)。panelはclose後も破棄せず再利用し、起動時に不可視prewarm — 新規panelのfirst compositeはmainを80-160ms塞ぐため (2026-08-24の節参照) |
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
| `CapsOverlay/CapsOverlay.swift` | caps overlay: Caps Lock toggle、中央配置、tile退避、workspace model外管理。`LayoutExtension`と`InputExtension`を単一所有し、engineの操作は`PluginHost`越しにだけ呼ぶ |
| `CapsOverlay/CapsOverlayRules.swift` | caps overlayのpure規則: capture要否、zen所有、key window選択のladder |
| `CapsOverlay/CapsOverlaySettings.swift` | caps overlay pluginの設定: `enabled`、`bundle-identifier`、`launch-argument`を`PluginSettings` cursorから読む (`CapsOverlaySettings`)。空のbundle identifierはdefaultに戻してissueを記録する |
| `Engine/EngineZen.swift` | zen mode: `Workspace.zen`フラグで対象windowを中央揃え領域 (panel予約なし) 中央·所定幅 (default 0.6) にpinし、他windowをcorner駐機に退けるpublication-only override。focus gate・pan退出・overview選択commitのzen swap・dockのz軸raise |
| `Engine/UIOutlets.swift` | EngineがUIに求める操作のprotocol (`OverviewPresenting`/`ActiveBorderPresenting`)。実装は`UI/`が持ち、EngineはUIの型名を書かない |
| `Contract/Plugin.swift` | pluginのprotocol (`OverflowPlugin`/`PluginCommandSpec`/`PluginContext`/`PluginEvents`/`PluginHost`)。pluginから見える語彙で、public surfaceは`tools/plugin-api.tsv`に記録される |
| `Contract/Extension.swift` | 単一所有のextension点 (`LayoutExtension`/`InputExtension`) |
| `Contract/Parking.swift` | 駐機corner (`ParkCorner`) と、他ディスプレイのはみ出し帯と交差しない側の自動選択 |
| `Contract/Chord.swift` | chord (`Chord`: 修飾子集合とkey code) と`ChordModifiers` (`command`、`alternate`、`control`、`shift`。event flagsからの変換はこの4つのmaskだけを取る)。`PluginChordSpec`はpluginが登録するchord (key code、修飾子、request、`isEnabled`) |
| `Engine/PluginHost.swift` | `PluginHostHandle` (pluginごとに1つ。`PluginHost`の操作を`Engine`へ転送し、floating windowの主張と解放だけはそのpluginの名前で出す) と`Engine`側の実装。pluginのengine操作はここを通る。commandの登録は`PluginCommands` (`<plugin>:<verb>`の規則と同じ名前の再登録を拒む)、chordの登録は`PluginChords`で、`serving(_:_:)`で囲んだpluginの構築の間だけそのpluginのものになる |
| `Engine/PluginChords.swift` | pluginのchord registry (`PluginChords`)。既定のchordと、先に登録したpluginのあるchordは拒む (stderrに1行、ownerとcommandを並べる)。lookupは登録したchordと修飾子の完全一致で、`isEnabled`がfalseのchordは何も返さない |
| `Engine/KeyBindings.swift` | keymapのdata: key名 (`KeyNames`)、既定のchord表 (`KeyBindings.default`)、chord textのparseと表示、`[binds]`の解決 (`resolve`: userのtableと、落とした行のissue) |
| `Engine/EngineReconcile.swift` | 2秒reconcile・盲目guard・採用・drift-heal・画面再構築 |
| `Engine/EngineRecovery.swift` | 所有者のないtiled/floating recordの回収と、非active workspaceの駐機逸脱修復。既存layout・選択・所有者は保持 |
| `Spaces/SessionSight.swift` | session可用性の真理 (`CGSSessionScreenIsLocked` / `kCGSSessionOnConsoleKey`): 画面ロック・FUS中はAX盲目と断定し、model破壊 (除去・heal・書込失敗demotion) を禁止 |
| `Spaces/SpaceSight.swift` | native Space認識: `CGSGetActiveSpace` (dlsym解離・SIP無効化不要) によるactive Space読み取りと`SpaceTracker` (`activeSpaceDidChangeNotification`監視)。window所属はdaemon所有の刻印 (採用時にactive Space idをrecordへ付け、AX書込では所属不変)。`CGSCopySpacesForWindows`はmacOS 26で所属を返さない実測のため不使用。unknown membershipはforeignではない (単一context fallback) |
| `Engine/EngineOverview.swift` | overview橋渡し (drop plan共有)・status JSON |
| `Engine/EnginePanel.swift` | サイドパネルdock: 採用・開閉・予約 (`tilingArea`から幅を差引き)・rubber-band snap-back・workspace slide cover領域 (`slideCoverRegion` — slide proxyがdockを覆わない) |
| `UI/SidePanelButton.swift` | 画面端常駐のtoggle strip (borderless panel、clickで開閉)。右端=side panel dock、左端=壁紙picker |
| `UI/InputController.swift` | event tapの入力: Caps Lockの消費と補正再送 (`IOHIDSetModifierLockState`)、英数長押しのhome-row chord、gesture/click、wheelのworkspace移動。key chordは`KeyMap`に聞く |
| `UI/KeyMap.swift` | key chordのlookup。userの`[binds]`、pluginのchord、既定の順で1回で引く (`KeyMap`) |
| `Support/WallpaperCache.swift` | desktop pictureの共用decode cache (slide proxyのcoverとoverview背景で同一fileを1枚だけ保持)。URL+mtime+単調boundキー、decodeはモニタ物理解像度上限のImageIO downsample (2026-08-28の節) |
| `Wallpaper/WallpaperPanel.swift` | 左端の壁紙picker: daemon所有のoverlay NSPanel。`[plugin.wallpaper] directory`の画像list (thumbnailはImageIOでbackground decode)、clickで全desktopへ適用 (System Events経由のosascript)、現在の壁紙はactive gradient枠で強調、outside click・選択で閉じる |
| `Wallpaper/WallpaperSettings.swift` | wallpaper pluginの設定: `directory`を`PluginSettings` cursorから読む。絶対pathでも`~` pathでもなければpluginのdefault (無効) に戻してissueを記録 |
| `Engine/EnginePlacement.swift` | tiled/floating遷移・新規window挿入 (`insertWindow`/`applyInsertion`、pointer計画の共有入口) |
| `Engine/EngineWindowTransfer.swift` / `Engine/EngineCreatedPlacement.swift` | 可視画面間の明示的な配置、ポインター画面への新規配置、title/slide待機中のdisplay選択保持。背景admissionとは分離 |
| `Engine/FocusArbiter.swift` | engine発focusのintent管理・activation echo guard・ bounded再assert |
| `Engine/WindowChangeInterpreter.swift` | 外部move/resize分類 (drag/resize解釈)・`DeferredBatch` (入力バースト中の一括遅延) |
| `Support/Ipc.swift` | unix domain socket JSON lines (server + client) |
| `Support/SingleInstance.swift` | `primary.lock`のflockで単一instanceを保証し、保持者の実行fileを照合する |
| `Support/KittySockets.swift` | `/tmp`の`mykitty-*` socketを更新時刻の新しい順に返す (BarとUIの両方から使う) |
| `Support/Trace.swift` | trace seam: `trace.enabled`と環境変数で有効化、8MB×3世代の回転、latencyのms整形 |
| `Support/Observers.swift` | pluginが購読するeventの型 (`Observers`/`ObserversOf<Value>`)。`add`はpublic、`send`はinternalで、main threadだけで使う |
| `Support/DesktopImage.swift` | desktop imageの唯一の所有者。最初のscreenのdesktop image URLと更新日刻をsamplingし (`read`は差し替え可能)、`shouldEmit`の純粋な規則で変わったときだけ`changed`を発火する |
| `Support/WallpaperTint.swift` | solid-black mode: 壁紙を≤24px thumbnailで全pixel判定し真っ黒のときだけbar fillを完全不透明黒に、kitty全socketへ`set-colors --all --configured`でruntime-colorable全key (background・tab bar) を黒へpush (戻しは`--reset`、titlebarはkitty.conf側の`macos_titlebar_color background`追記で追従)。bar=常時watch (clock tick)、daemon=picker適用・新規kitty起動eventで再assert。zen modeとは直交 — 壁紙·色には書き込まない |
| `Bar/BarFormat.swift` | status barのPURE層: 書式・bar geometry・カレンダー/notch推定。glyph/codepoint含めhelperとの一致契約はSelfTestが固定 |
| `Bar/StatusBar.swift` | status bar (`bar`): 画面ごとのtop strip NSPanel、中央clock・agent monitor card描画、clickでカレンダー+DNS popup、popup内からcontrollerのcursor/game passthrough modeを明示切替、flock単一instance。内蔵パネル稼働中は内蔵のみ表示 (外部専用構成は全画面) |
| `Bar/ControllerModeClient.swift` | status bar popupからcontroller companionへmode状態照会・切替を行うlocal socket client |
| `Bar/AgentMonitor.swift` | bar用のローカルcoding agent monitor (lifecycle報告優先 + session file末尾検出fallback。cardはkindではなくsession単位) |
| `Bar/BarDns.swift` | カレンダーpopup右列のDNS切り替え (networksetup get/set + dig実測latency、pure層はself-test固定) |
| `Bar/EmbeddedBarAssets.swift` | `Assets/*.svg`を`embed-svg.py`でbase64化したicon定数 (nix buildのbuildPhaseが生成) |
| `CLI/main.swift` | `--config PATH`を先頭で受け取ってから`--self-test` / `daemon` / `bar` / CLIへ振る。SIGTERM復帰、flock単一instance。`Invocation`はinternalなので`@testable import OverflowKit`で触れる |
| `CLI/InstalledPlugins.swift` | `tools/plugin-list.py --emit-swift`が生成する合成根。buildが選んだpluginの公開名と型、pluginのself-test suiteを持つ |
| `Daemon/DaemonMain.swift` / `Daemon/Bench.swift` | `daemon` コマンドの合成根 (`DaemonMain` と `NSApplicationDelegate`) と開発用の `Bench` |
| `Daemon/App.swift` | CLIが呼ぶ入口 (`App.runDaemon`/`App.runBar`/`App.runBench`)。`DaemonMain`・`BarMain`・`Bench`はinternalで、`App`を名指せるのはCLIだけ |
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
| `OverflowSelfTests/SelfTestPanel.swift` / `OverflowSelfTests/SelfTestMaximize.swift` / `OverflowSelfTests/SelfTestZen.swift` / `OverflowSelfTests/SelfTestNativeFullscreen.swift` / `OverflowSelfTests/SelfTestBar.swift` / `OverflowSelfTests/SelfTestTint.swift` | panel dock、maximize/zen/native fullscreen、status bar、solid-black tint |
| `OverflowSelfTests/SelfTestCapsLock.swift` / `OverflowSelfTests/SelfTestOverlaySeam.swift` | Caps Lock chordの有無による消費判定と補正flag、layout/input extension越しのengine gate (overlay frame・newcomer・retreat・zen・release)、claimの単一所有、`parkFrame(windowSize:)`が同じ寸法のrecordと同じframeを返すこと |
| `OverflowSelfTests/SelfTestDesktopImage.swift` | desktop imageの所有者のgate (`shouldEmit`の初回・同値・更新日刻・URL・nil、`refresh`がsampleを保持する、observerが受け取るURL、pluginのeventが`DesktopImage.changed`と同じもの、`reload-config`と`refreshDesktopImage()`とSpace切替が再samplingする) |
| `OverflowSelfTests/SelfTestPluginCommands.swift` | pluginのcommand名前空間の規則 (`<plugin>:<verb>`、core名・他pluginのprefix・空や大文字のverbの拒否、同じ名前の再登録の拒否) と`Ipc.coreCommandNames`の両方向の固定 |
| `OverflowSelfTests/SelfTestKeyBindings.swift` | keymapのdata: 既定のchord表が67行のfixture (`DefaultChordFixture`。READMEの既定の表はここから照合する) と等しいこと、key名、chord text、`[binds]`の行の保持と解決 (quoted/bare、`none`、installしていないcommand、二重登録)、`KeyMap`のlookup順 |
| `OverflowSelfTests/SelfTestPluginChords.swift` | pluginのchord registry (登録・owner・disabled・修飾子の完全一致・既定のchordと重複の拒否とその行) と、`Engine.serving`の間だけ`add(chord:)`が受かること |
| `OverflowSelfTests/SelfTestFloatingClaims.swift` | floating windowの主張のgate: 2人のownerが1つのwindowを主張して両方が記録されること、片方の解放でもう片方が残ること、最後のownerの解放、主張していないownerの解放が何も変えないこと、`releaseOwnedWindow`で全ownerの主張が落ちること、ownerなしの主張の拒否とその1行、同じengineへの2つのhandleが各自の名前で主張し自分の名前でだけ解放すること、主張がhandleより長生きすること、scanと採用がunionを読むこと |
| `OverflowSelfTests/SelfTestConfigIssues.swift` / `OverflowSelfTests/SelfTestSettings.swift` | 寛容なparseのgate (悪い値・範囲・captureのcross pair・未知keyのhint・parseできない行・誤った名前のsection・legacy `[panel]` key・claimされないsection・fixture config) と`PluginSettings` cursor (fallback・malformed value・未読key・`fail`)、statusの`configIssues` |
| `OverflowSelfTests/SelfTestConfigRender.swift` | nixの`settings`からrenderした設定文 (`tools/config-render-check.py`が書くliteral) を`Config.parse`で読むgate (root key、section、dotted section、`panel.app.<n>`の並びとkey、plugin sectionのbooleanとquoted string、小数、list、`[binds]`の2つのchord、issueなし) と、`--config PATH`のparseのgate (先頭で読む、default path、`PATH`なしの拒否、先頭以外は通常の引数) |
| `OverflowSelfTests/SelfTestContract.swift` | `@testable`なしで`import OverflowKit`するself-test file。pluginと同じ視野で`Ipc.Request`のpublic initを確認する |
| `OverflowSelfTests/SelfTestPersistence.swift` / `OverflowSelfTests/SelfTestWallpaperCache.swift` | state.jsonのflushと版移行、共用wallpaper cache (bound計算・hit/再decode契約・実decode上限) |
| `OverflowSelfTests/SelfTestSuite.swift` | pluginのself-test suiteの型 (`SelfTestSuite`/`PluginSelfTests`)。`SelfTest.run(pluginSuites:)`はcoreのsuiteの後にpluginのsuiteを走らせる |
| `CapsOverlay/Plugin.swift` / `KittyTint/Plugin.swift` / `Wallpaper/Plugin.swift` | pluginの入口。`CapsOverlay`は`CapsOverlayController`を所有し、layout/input extensionを1回だけclaimし、Caps Lock (key code 57) のchordを登録して`caps-overlay:toggle`と`caps-overlay:status`を宣言する。`Wallpaper`は壁紙picker (`WallpaperPanelController`) と左端stripを所有し、`wallpaper:toggle`、`wallpaper:on`、`wallpaper:off`を宣言する。`PluginKittyTint`は購読だけで`start()`は空 |
| `CapsOverlay/SelfTestCapsOverlay.swift` / `Wallpaper/SelfTestWallpaperPanel.swift` | pluginのself-test (caps overlayのpure規則、claimの単一所有、設定をcursorから読む規則、壁紙pickerのframe・listing・scroll・hit test・apply script)。自由関数を`Feature.selfTests`に並べ、`InstalledPlugins`経由で走る |
| `tests/RuntimeLatencyMonitor.swift` | CGWindowList frame cluster計測。Nix checkでpure cluster self-testを実行 |

## Apple の API との対応

Appleがwindow managerのために用意した定数の一つ一つに、WMの受け持ちを対応させる。
`tools/apple-api.py --update`がSDKのheader (Accessibilityの通知・action・属性・role・subrole、
`NSWorkspace`・`NSApplication`・`NSScreen`の通知) から定数を`tools/apple-api-sdk.tsv`に写す。
`tools/apple-api-dispositions.tsv`が各定数に`handled` (製品fileが使う)、`covered` (同じ状態を
別の定数で受ける)、`excluded` (規則と理由) のどれかを1つ与える。SDKが宣言しないのにsystemが
出す名前と、SDKにないsubroleの文字列は`tools/apple-api-undeclared.tsv`に置く。
一対一の表は[docs/apple-api.md](docs/apple-api.md)で、`--write-doc`が次のblockと表を書き直す。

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

一対一の表は [docs/apple-api.md](docs/apple-api.md)。`python3 tools/apple-api.py --check` が突き合わせる。
<!-- /apple-api -->

## plugin

pluginはdirectory 1つと、それが作るSwift module 1つ (directory名がmodule名)。置き場所は2つで、形も規則も同じ。このrepositoryのpluginは`plugins/<Name>/`に置く (`Package.swift`が`plugins/`を走査してSwiftPMのtargetを作る)。repositoryの外で書かれたpluginは、nix buildが`pluginSources.<Name>`のsourceをbuild treeの`external/<Name>/`へcopyする。`external/`はこのrepositoryには存在せず (`.gitignore`が無視する)、SwiftPMも`README.md`の構成の表も見ない。どちらのpluginもdaemonと同じbinaryにlinkされ、`OverflowKit`には入らない。`bar`は`Sources/OverflowKit/Bar/`のcoreで、pluginではない (別processの`bar`コマンド)。

入口は`Plugin.swift`の`public final class Feature: OverflowPlugin` 1つだけ (`tools/plugin-list.py`がそう要求する)。状態は`Feature`が所有し、engineの操作は`PluginContext.host` (`PluginHost`) 越しにだけ呼ぶ。daemonがpluginごとに1つのhandleを作り、`init(context:)`にも`reload(context:)`にも同じものを渡す。最小のfileは次の1つで、`tests/fixture-plugin/`にself-test付きの例がある。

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

### nixからbuildする

pluginのfileは自分のrepositoryに置き、そのdirectoryを属性名込みで渡す。このrepositoryのtracked fileは1つも変えない。

```nix
moo = pkgs.callPackage ./pkgs/mac-overflow-overview.nix {
  pluginSources.Tabs = ./wm-plugins/Tabs;
  extraFrameworks = [ "CoreImage" ];
};
```

- `pluginSources.<Name>`はpluginのSwift fileを置いたdirectory (または`$out`がそれであるderivation)。名前は属性名で、store pathの末尾ではない。Swiftのidentifier (`[A-Za-z_][A-Za-z0-9_]*`) でなければならず、coreのunit名 (`Model`、`Engine`など)、予約名 (`OverflowKit`、`OverflowSelfTests`、`mac-overflow-overview`)、このrepositoryの`plugins/`にあるdirectory名 (`CapsOverlay`、`KittyTint`、`Wallpaper`) は使えない。
- `plugins`をunsetにすると、`plugins/`の全directory (sort順) に`pluginSources`の全属性名 (sort順) を足したものをlinkする。`plugins = [ "CapsOverlay" "Tabs" ]`はその並びの選択で、このとき`pluginSources`の名前はすべてlistに入っていなくてはならない。`plugins = []`はcoreだけでbuildできる。
- `extraFrameworks`の各名前はpluginのcompile行とlink行に`-framework <name>`として乗る。`extraSwiftFlags`のような他のescape hatchはない (flagは`-I`を足して境界を動かせるから)。

nixは評価の時点で、buildを始める前に次を拒む。

```text
pluginSources name '9Tabs' is not a Swift identifier
pluginSources names Tabs, which is not in plugins
plugin CapsOverlay exists as both a built-in and an external source
pluginSources.Tabs is neither a path nor a derivation
```

build treeでは`tools/plugin-list.py --check`が選択の各名前を`plugins/<Name>`と`external/<Name>`の2つのrootで解決し、見つかったどちらにも同じ規則を課す。pluginを外すとmoduleごとlinkされないので、そのcommandはusageにもdaemonのdispatchにも現れない。

### 拒まれるもの

compilerが拒むもの。plugin moduleは`modules/api` (`OverflowKit`と`OverflowSelfTests`) だけに対してcompileされ、別のpluginのmoduleは`modules/plugins/`に置かれる。だから`Engine`をはじめkitのinternalな宣言は`import OverflowKit`の後にも存在せず (`cannot find type 'Engine' in scope`)、pluginが別のpluginをimportすることもできない (`no such module 'CapsOverlay'`)。`checkPhase`はこの2つと、`tests/fixture-plugin/`を`modules/api`だけに対してcompileすることを毎回確かめる。

textでしか閉じられないものを`tools/plugin-list.py --check`が両方のrootの全Swift fileに課す。

- `Plugin.swift`に`public final class Feature: OverflowPlugin`は1つだけ
- `@testable`も`@_spi`も書かない (`OverflowKit`は`OverflowSelfTests`のために`-enable-testing`でcompileされるので、`@testable import OverflowKit`はinternalをすべて晒す)
- `audience`が`cli`の宣言 (`App`とそのmember) を書かない。CLIのentry pointで、compilerはpluginからこれを見せてしまう

pluginから見えるのは`tools/plugin-api.tsv`の`audience`が`plugin`の行だけ。この表は`OverflowKit`と`OverflowSelfTests`のpublicな宣言とpublicな型のmemberを1行ずつ並べたもの (`tools/plugin-api.py --write`) で、このrepositoryの2つのversion間でdiffすればそれがpluginへの移行costである。

### daemonが呼ぶ順

- `init(context:)` — `DaemonDelegate.init`で生成する。`context`は`config`、`events`、`host`を持つ。pluginはここでchordを登録する
- `start()` — `applicationDidFinishLaunching`でlist順に1回ずつ
- `prewarm()` — 起動0.1秒後
- `stop()` — `stopServices`でlistの逆順
- `reload(context:)` — `reload-config`のたび

購読できるeventは`PluginEvents`の3つだけ (`panelChanged: Observers`、`freshKittyLaunch: Observers`、`desktopImageChanged: ObserversOf<URL>`)。`add`はpublic、`send`はinternalなのでpluginはeventを発火できない (nix buildがprobeで確かめる)。desktop imageの所有者はcoreの`DesktopImage`で、最初のscreenの`NSWorkspace.shared.desktopImageURL(for:)`とfileの更新日刻を`Engine.start`、`reload-config`、Space切替のたびにsamplingし、URLがnilでなく、初回かURLか更新日刻が変わったときだけ`desktopImageChanged`を発火する。timerはない。pluginは`host.refreshDesktopImage()`で再samplingを頼めるだけ (`Wallpaper`がosascriptの成功後に呼ぶ)。pickerの外で変わった壁紙も気づく。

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

extension点 (`LayoutExtension`/`InputExtension`) は単一所有。`context.host.claim(layoutExtension:)`と`claim(inputExtension:)`が`Bool`を返し、2人目は拒否されてstderrにclaimantの型名が出る。`CapsOverlay`は`CapsOverlayController`で両方を1回だけclaimする。

floating windowはownerごとの主張である。`context.host.claimFloatingWindow(_:)`がそのpluginの名前でwindowをfloatingとして主張し、`releaseFloatingWindow(_:)`が自分の主張を外し、`isFloatingWindow(_:)`が全ownerのunionを答える。主張は`Bool`を返し、別のownerが既にfloatingとしたwindowも主張できて両方が残る。`CapsOverlay`は`init`で自分の他の主張を外してからpersisted windowを、掴んだときはそのwindowを自分の名前で主張し、持ち替えるときと手放すときに前のwindowを外す。主張はpluginの`stop()`では外れず`start()`の後も残るので (overlay windowはpluginの再起動を越えてfloatingのまま)、外れるのはpluginが`releaseFloatingWindow(_:)`で自分の主張を外すときか、`releaseOwnedWindow(_:)`でそのwindowの全ownerの主張が落ちるときだけである。ownerなしの主張 (handleを経由するpluginからは出ない) だけがfalseを返してstderrに1行を出す。

### self-test

self-testはpluginのdirectoryに置く自由関数 (`func name(_ test: inout SelfTest)`) で、`extension Feature: PluginSelfTests`の`static let selfTests: [SelfTestSuite]`に並べる。`--self-test`はcoreのsuiteの後にこれらを走らせる (`SelfTest.run(pluginSuites:)`)。pluginのdirectory内で`extension SelfTest`を書くと、そのblockは`OverflowSelfTests`に帰属し、pluginの型を使った時点で`OverflowSelfTests uses <Name>`としてlayer gateが落とす。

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

### このrepositoryにpluginを足す順

1. `plugins/<Name>/`を作り、`Plugin.swift`に`Feature`を書く
2. `swift package purge-cache`を実行する (SwiftPMはmanifestのdirectory走査をcacheする。nix buildは毎回評価するので不要)
3. `python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift`で合成根を再生成してcommitする (選択なしなので`plugins/`の全directoryが乗る)
4. `python3 tools/layer-gate.py` (`Plugins` rank。pluginは他のpluginを使ってはならない) と`python3 tools/plugin-list.py --check`
5. `plugins = []`と`plugins = [ "<Name>" ]`の両方でもbuildする

## コマンド

```text
mac-overflow-overview daemon
mac-overflow-overview bar
mac-overflow-overview status
mac-overflow-overview focus <left|right|up|down|window-id>
mac-overflow-overview workspace <next|prev|N>
mac-overflow-overview move <left|right|up|down>
mac-overflow-overview move-node-to-workspace <N|next|prev> [--follow]
mac-overflow-overview pan <+N|-N>
mac-overflow-overview columns <2|3|4|next|prev>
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

socket: `~/Library/Application Support/mac-overflow-overview/ipc.sock`
状態: `~/Library/Application Support/mac-overflow-overview/state.json` (daemonが自動保存・復元)
ログ: `~/Library/Application Support/mac-overflow-overview/daemon.log` (stderr redirect、4MB cap)
　　`~/Library/Application Support/mac-overflow-overview/trace.log` (`trace.enabled` marker fileで有効化、AX書込latency計測)
　　traceは`trace.log`→`trace.log.1`→`trace.log.2`の3世代を回転する (1世代8MB+最大1行、合計24MB上限)。
　　capに達すると最も古い世代を捨てて書き続け、停止しない。再起動時は現在の`trace.log`のサイズから
　　数え直し、満杯なら最初のtrace行で回転する。
設定: `--config PATH`のfile。nix buildに`settings`を渡すとwrapperがstoreの`config.toml`を指し (下の「nixの`settings`引数」)、渡さないbinaryは`~/.config/mac-overflow-overview/config.toml`を読む (開発用)。
`animation.duration-ms = 0` (default) でAeroSpaceと同じ完全な即時切替になる。

### nixの`settings`引数

設定はderivationの引数である。`pkgs/mac-overflow-overview.nix`が入口で、`plugins`、`pluginSources`、`extraFrameworks`の横に`settings ? null`を取る。Swiftのbuildは`pkgs/mac-overflow-overview-build.nix`にあり、入口はそれを`callPackage`で呼ぶ。`settings`が`null`なら、そのbuildの出力がそのまま返る。`settings`を渡すと、返る出力はbuildの`bin/`以外の各top-level entryへのlink、`bin/` (binary以外の各fileへのlinkと`bin/mac-overflow-overview`。buildのbinaryを`--config <そのfileのstore path>`付きでexecする`makeWrapper`のwrapper)、`share/mac-overflow-overview/config.toml` (`pkgs/mac-overflow-overview-config.nix`の`toConfigText`が`settings`を生成されたschema `pkgs/mac-overflow-overview-settings.nix`に対して評価してから書く) である。設定を変えるとそのwrapperと`config.toml`だけがbuildし直り、Swiftのbuildは同じstore pathを再利用する。

```nix
moo = pkgs.callPackage ./pkgs/mac-overflow-overview.nix {
  pluginSources.Tabs = ./wm-plugins/Tabs;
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

`settings`は次の3つの部分からなる。他のtop-levelの属性は評価の時点に`The option `<name>' does not exist`として落ちる。

- `core` — このrepositoryのkey。sectionは`core.<section>.<key>`で、root sectionのkeyは`core`の直下に置く (`core.visible-columns`)。dotを含むsectionは引用符で書く (`core."border.corner-radius-overrides".<name>`)。`[panel.app.<n>]`は`core.panel.apps`で、属性集合のlistを並び順に`[panel.app.1]`、`[panel.app.2]`へ書き、そのkeyをsectionの下に置く。
- `binds` — chord textからcommand textへの属性集合。`[binds]`へ`"chord" = "command"`の行として書く。
- `plugin` — plugin名から、そのpluginのkeyの属性集合。`[plugin.<name>]`へ書く。このrepositoryのpluginのkeyはschemaが検証する。それ以外の名前 (repositoryの外のplugin) のsectionは属性集合であればそのままrenderし、そのpluginをinstallしていなければdaemonが起動時に`section [plugin.<name>] belongs to no installed plugin`として報じる。

値は`Config.parse`が受理する形で書く。booleanは`true`/`false`、整数と小数はnixが出力する文字列 (このnixでは小数は小数点以下6桁)、文字列とpathは`"`で囲んで`\`と`"`をescape、listはquoted stringの並び (`["a", "b"]`)。TOMLのbare keyに書けないkey名とchord (`cmd+shift+h`、`com.apple.Safari`) は引用符で囲む。sectionとkeyはnixが属性を列挙する順に書かれ、rendererはsortしない (root sectionが先、次に`core`、`binds`、`plugin`の順)。`panel.apps`の要素だけはlistの並び順のまま。

`toConfigText`は`settings`をrenderの前に、生成されたmodule `pkgs/mac-overflow-overview-settings.nix`に対して評価する。moduleは`tools/nix-settings.py --write`が`Config.swift`のキー表と`plugins/`の`PluginSettings` accessor呼び出しから作る。読み方は上の設定キーの表と同じ (`tools/config-usage.py`) なので、keyごとに1つのoptionが立ち、その型とdefaultが乗る。`core`はsubmoduleで、root sectionのkeyとsectionがそのままoption、`layout`、`kitty`、`panel`のようなsectionはそれぞれsubmodule、`core.panel.apps`は`[panel.app.<n>]`のkeyを持つsubmoduleのlist、`border.corner-radius-overrides`のような任意のkeyを取るsectionは`attrsOf`である。`binds`は`attrsOf str`。`plugin`はsubmoduleで、このrepositoryのplugin名 (`caps-overlay`、`kitty-tint`、`wallpaper`。`tools/layout.py`がmodule名から導く) はそのpluginのkeyのsubmodule、設定を読まないpluginは空のsubmodule、それ以外の名前は`attrsOf anything`である。型はキー表のparse関数から決まる。整数keyは`types.ints.<範囲>`、小数keyは`types.number` (整数も受理する。`Config.doubleValue`が`6`を読むから)、文字列keyは`str`またはpath、文字列のlistは`listOf str`。範囲は`validate`の`atLeast`、`inside`、`!(a...b).contains`の3つの形から読み、読めたものだけが型に乗る (`visible-columns`は`ints.between 2 4`、`kitty.solid-black-threshold`は`ints.between 0 255`、`panel.width`は`numbers.between 160 4096`、`layout.inner-gap`は`numbers.nonnegative`)。各optionはdefaultを持ち、`(import ./pkgs/mac-overflow-overview-settings.nix { inherit lib; }).config`が全部のdefaultを返す。`toConfigText`は評価で得た`config`ではなく`settings`をrenderするので、fileにはoperatorが書いたkeyだけが乗り、残りはdaemonのdefaultのままである。評価は書かれた全optionの値をforceするので、buildの前に落ちる。未知のkey (`core.visible-column = 3`) は`The option `core.visible-column' does not exist`、型の違う値 (`core.visible-columns = "x"`) は`A definition for option `core.visible-columns' is not of type `integer between 2 and 4 (both inclusive)'`、範囲外の値も同じ形で、いずれもkeyのpath付きである。`core.layout = 3`のようなsectionへの誤った値も`A definition for option `core.layout' is not of type `submodule'`として落ちる。renderer自身の検証はその後の番兵で、`attrsOf anything`に任された外部のpluginのsectionの値の形だけを担う (`settings.plugin.tabs is an integer; the settings of a plugin are an attribute set of keys`)。

wrapperは`--config`を毎回のcommand lineの先頭に置く。`daemon`と`bar`は渡されたpathを読み (`reload-config`も同じpathを読み直す)、`--self-test`とone-shot command (`status`など) は受け取って無視する。変更した設定は次のdaemonの起動から効く。動き続けるdaemonは起動した時のstore generationのpathを読み続けるので、切り替えは再起動である。`~/.config/mac-overflow-overview/config.toml`は開発用と、`--config`なしで手でbinaryを動かすときだけのpathである。

`python3 tools/config-render-check.py`は`tests/nix-config-fixture.nix`の`settings`を`nix-instantiate --eval --strict --json`でrenderし、`SelfTestConfigRender.swift`のliteral (self-testが`Config.parse`で読み、値を1つずつ確かめる) と突き合わせる。違えばdiffを出してexit 1、`--write`がliteralを書き直す。その後でfixtureの`refused` (未知のkey 1つと型の違う値 1つ) をそれぞれ評価し、2つともkeyのpathを含む評価errorで落ちたときだけexit 0になる。これがschemaの証明である。derivationの中に`nix-instantiate`はないので、これはlocal gateであり`checkPhase`には入らない。

### 設定キー

キーと、そのキーが書くフィールドを製品コードのどのファイルが読むか。`*`はsection全体を受理するentry、`(なし)`は代入先のfieldを持たないentry。`plugin.<name>`の行はそのpluginが`PluginSettings` cursorで読むkeyで、fieldはplugin内の設定型のproperty。読むファイル名は`python3 tools/readme-tables.py --list KEY --config DIR`で出る。

sectionは、root (最初のheaderの前) と、coreの`[layout]` `[animation]` `[overview]` `[capture]` `[input]` `[border]` `[border.corner-radius-overrides]` `[panel]` `[panel.app.<name>]` `[kitty]` `[zen]` `[bar]`、それに`[binds]`とpluginの`[plugin.<name>]`。

parseは寛容である。悪い行 (parseできない行、coreのsectionの未知のkey、型に合わない値、誤った名前のsection、範囲外の値) はそのkeyだけをdefaultに戻し、`line N, [section]: ...`のissueを1つ出し、残りは適用される。他のsectionにだけ知られたkeyは`the key belongs to [kitty]`と案内する。daemonは起動時と`reload-config`時に各issueを一度だけstderr (`daemon.log`) とtraceに書き、`status`の`configIssues`に載せる。

`[plugin.<name>]`はcoreはstoreするだけで判定しない。読むのはそのpluginだけで、型が合わない値とplugin独自の規則に反する値はそのkeyだけがpluginのdefaultに戻り、pluginが一度も読まないkeyは`key `x` was not read`として同じく`configIssues`に載る。`[plugin.caps-overlay]`の`enabled`、`bundle-identifier`、`launch-argument`を読むのは`CapsOverlaySettings`である。

`[binds]`は`chord = command`の行を並べる。chordは`cmd`、`ctrl`、`opt`、`shift`を`+`で
つないでから1つのkey名へ (修飾子なしでもよい。key名は上の既定の表の下に挙げる)。
commandはcoreのcommand名かinstall済みpluginの`<plugin>:<verb>`とその引数で、値は
quotedでもbareでもよい。`none`はそのchordの割り当てを消す。`[binds]`がなければ既定が
すべて残る。lookupはuserのbinding、pluginのchord、既定の順で、userが`none`を書いた
chordは何も起こらない。parseできないchord、installしていないcommand、同じchordの
2行目 (後の行が勝つ) は`line N, [binds]: ...`のissueになる。前の2つはその行が捨てられ、
そのchordには既定が適用される。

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
| `bar.remote-agent-hosts` | `bar.remoteAgentHosts` | 1 |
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
| `input.option-double-tap-argument` | `input.optionDoubleTap.argument` | 1 |
| `input.option-double-tap-bundle-identifier` | `input.optionDoubleTap.bundleIdentifier` | 1 |
| `input.option-triple-tap-argument` | `input.optionTripleTap.argument` | 1 |
| `input.option-triple-tap-bundle-identifier` | `input.optionTripleTap.bundleIdentifier` | 1 |
| `kitty.command` | `kitty.command` | 1 |
| `kitty.normal-active-tab-background` | `kitty.normalActiveTabBackground` | 1 |
| `kitty.normal-active-tab-foreground` | `kitty.normalActiveTabForeground` | 1 |
| `kitty.normal-background` | `kitty.normalBackground` | 2 |
| `kitty.normal-inactive-tab-background` | `kitty.normalInactiveTabBackground` | 1 |
| `kitty.solid-background` | `kitty.solidBackground` | 1 |
| `kitty.solid-black-threshold` | `kitty.solidBlackThreshold` | 1 |
| `kitty.solid-foreground` | `kitty.solidForeground` | 1 |
| `layout.inner-gap` | `innerGap` | 7 |
| `layout.outer-gap` | `outerGap` | 7 |
| `overview.maximum-scale` | `overviewMaximumScale` | 2 |
| `panel.width` | `panel.width` | 2 |
| `panel.width-fraction` | `panel.widthFraction` | 1 |
| `plugin.caps-overlay.bundle-identifier` | `CapsOverlaySettings.bundleIdentifier` | 1 |
| `plugin.caps-overlay.enabled` | `CapsOverlaySettings.enabled` | 1 |
| `plugin.caps-overlay.launch-argument` | `CapsOverlaySettings.launchArgument` | 1 |
| `plugin.wallpaper.directory` | `WallpaperSettings.directory` | 1 |
| `zen.width-fraction` | `zen.widthFraction` | 1 |
| `visible-columns` | `visibleColumns` | 2 |
<!-- /config-keys -->

`status`は`delivery` sectionを持ち、frame書込みの結果をengineが既に保持するstateから導出して返す (新しいwriterやcounterは持たない)。

| field | 内容 |
|---|---|
| `settling` | animation、workspace slide proxy、またはpanのpublication待ち (pan.pending) が残っている間true |
| `outstanding` | 書込みを終えていないwindowの配列。要素は`id`、`owner`、`stage` (`write`は未送信、`verify`はprobe待ち) |
| `unplaced` | engineがtargetに置けていないwindowの配列。要素は`id`、`owner`、`reason` (`app-frame`はappが自frameを維持し`requested`と`shown`付き、`write-failure`は連続失敗でtilingから降格) |
| `gaveUp` | engineがtarget書込みのretryを諦めたwindow idの配列 (昇順)。含まれるidはそのcommandのframeが着地していない |

コマンドの後に`status`をpollし、`delivery.settling == false`かつ`delivery.outstanding == []`かつ`delivery.gaveUp == []`になった時点で、そのコマンドが要求したframeは画面に着地したと判定する。`gaveUp`が空でない場合、そのidのwindowには着地しておらず、pollを続けても変わらない。`delivery.unplaced`はその時点でengineが置いていないwindowを示す。pollにはdeadlineを置く。retryとprobeの定数から導いた3秒を使う。

`status`は直近のconfig読込み (起動時と`reload-config`) のissueを`configIssues`として持つ。`count`がissueの総数、`lines`が最初の20行で、各lineは`line N, [section]: message`の形 (file順)。

## Status bar (`bar`コマンド)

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
  pid=,command=`の2s周期走査 / DNS状態 = `networksetup -getdnsservers`
- **remote agent session (常時ssh stream)**: `[bar] remote-agent-hosts`
  (config.toml、`services.mac-bar.remoteAgentHosts`が生成) に列挙したSSH先でも
  同じ拡張 (`homeConfigurations.remote`が配置 — piは`~/.pi/agent/extensions/`を
  自動読込するためdevShell由来のpiでも有効) がrecordを書く。barはhostごとに
  常時ssh接続を張り、remote側の1s変化検出loop (liveness判定はremote側の
  `kill -0`、globは使わない) が`---`終端frameでstreamするrecordを着信即座に
  card反映する (~1s — localの2s scanと同等)。接続断はexponential backoffで
  再接続、最終frameは90s保持して点滅防止。
  (popupを開くたびに読み取り)。
- 出力一致契約 (書式・glyph codepoint・色alpha) はself-test
  (`SelfTestBar.swift`) が値そのままで固定する。

## Hyprlandと同一の入力

HyprlandのSuperをmacOSのCommandへ写し、
plugin操作のchordを同一にする。OptionはHyprlandのAltに対応する。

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

key chordの既定はdataである。`Sources/OverflowKit/Engine/KeyBindings.swift`の`KeyBindings.default`が
1行に1つのchordを持つ。次の表はそこから生成する (`python3 tools/readme-tables.py --write`。
`--check`が表を`KeyBindings.default`と、self-testがそのtableと等しいと確かめた67行のfixtureと照合する)。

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

入力はdaemon自身の単一CGEvent tapが所有する:

- **マウス chord (横pan・workspace click移動)** — `Sources/OverflowKit/UI/InputController.swift`が
  直接処理する。macOSの方針で修飾keyはOptionを使う
  (keyboardのSuper=Command対応とは別枠。旧AeroSpace設定もAlt+wheelだった)。
  Option+wheelは20ms windowでstep数を累積してengine.panを直接呼ぶ (step数は完全保存、
  1回のlayout計算・1回のpublication)。Option+clickはworkspace前後、Shiftつきなら
  window移動+follow。修飾key判定はexact matchingで、Option単独 (clickはShift許容) 以外
  (Command併用を含む) は素通りする。あわせてHyprland `follow_mouse`相当の
  focus-follows-mouseを実装する: tapは`mouseMoved`も監視し、pointer直下の可視windowへ
  AX focusする (drag中・overview開中・animation中は無効、空欄なら現状維持)。
  pointer直下に管理外のsurface (右click menu・launcherのpanel・Dockなど)
  がある場合はfocusを奪わない (`Engine.followMouseBlocked`: CGWindowListの前面→背面
  順で最初にpointerを含むsurfaceが対象window自身か判定。menuやlauncher panelは
  key focusを失うと閉じるため、下のwindowへactivateすると即座にdisappearする。
  判定はfocusが実際に変わる直前のみ行う — 移動eventごとではなくwindow境界の
  crossing時のみ — なのでCGWindowList往復は常時コストにならない)。
  pan直後も同様にpointer直下のwindowへfocusを渡す — 旧実装はfocusが旧pageに残り、
  次のrelayoutでviewportが旧pageへ引き戻されていた (「元の場所に戻る」問題)。
  さらにdaemon自身のfocusがappをactivateすると、まず旧key windowのfocus eventが
  届く (activation echo)。これを外部focusとして扱うと旧windowのrevealでviewportが
  旧pageへ戻る (実測: pan→page B→1.1秒後にpage Aへsnap-back)。engine内のfocusは
  `focusWindowAsEngine`でintentを記録し、echoは時間窓ではなく構造的に識別する:
  intent存続中の「同一appの別window」の報告はechoとして無視する (実測ではkittyが
  activation中に複数の旧key windowを順に報告するため、単一の旧key windowとの一致だけでは
  抜けられる)。対象idの報告でsettle、本物のmouse-downや他appへの
  切替では即座にintentを解除し、ユーザー操作を優先する。echoは同時に「appが旧key windowを復元した
  (focus書き込みが取り落とされた)」証拠でもあるため、無視だけでなくintentのfocus書き込みを
  上限2回まで再実行して収束させる (reveal/relayoutは伴わない)。取り落としに備えた3秒の
  deadlineで必ず解除される。`.focused` event・`adoptFrontmostFocus` (2秒reconcile)・
  `focusedAppChanged`の3経路すべてにこのguardを適用する。
  さらに、intentのsettle後も**観測だけでは非表示windowへworkspace/pageを移さない**。
  対象windowのclickや認識できるnative pickerの一回限りの選択許可が必要で、hoverやlaunchが
  古い許可を失効させる。非同期focus照会も入力generationを検証する。
  event tap生成に失敗した場合は全global chordが無効になり、stderrへ権限案内を出す。
- **key chord** — 同じevent tapがexact modifier chordを判定し、IPCと共通のcommand
  dispatcherを直接呼ぶ。Option double/triple-tapの起動先はconfig TOMLで
  宣言し、bundle identifierをLaunch Servicesで解決する。英数長押しのhome-row chord
  (Q/W/E/R=window移動 左上下右、A/F=横pan 左右、S/D=workspace前後 上下) も同じtapが処理する —
  英数はmodifier bitを持たないplain key (kVK_JIS_Eisu) なので、tapがkeyDown/keyUpで
  hold stateを追跡する。英数keyDown自体はtapが握り潰すため、長押し中 (0.3秒超、または
  chord key押下) はIMEの英字入力切替が発生しない。素早いタップ (0.3秒以内・chord未使用) の
  ときだけtag付き合成eventを再送して従来どおり英字入力へ切替する。
  chord表以外のkey・修飾key併用は素通りし、autorepeatのkeyDownごとに発火するため
  押しっぱなしで連続操作できる。chord表のlookupは1つの規則で、userの`[binds]`、
  pluginのchord、既定の順に引く (`UI/KeyMap.swift`)。修飾子は4つ (Command、Option、
  Control、Shift) のmaskとの完全一致で、FnとCaps Lock状態は無視する。Caps Lock
  (key code 57) は`.flagsChanged`で同じlookupを通り、pluginのchordがあればその
  requestを発火してeventを握り潰し、なければ素通りする。

wheelは配送された1 eventを1 column stepとして間引かない (`scroll_event_delay = 0`相当)。
横方向の入力はwheelのaxis2 (2本指の水平swipe、Shift+scroll)からも受け付け、axis1と同じ
符号規約でpanへ変換する。workspace端から隣へ継続する場合だけpluginと同じ100ms
debounceを適用する。

## 有効化

stable Accessibility broker appとlaunchd agentを登録して有効化する。brokerは更新されるdaemonを
symlink先から子processとして一度だけ起動し、restart policyはlaunchdが所有する。再起動
(generation置換) では`prepare-restart`を先に送り、恒久停止のSIGTERMは駐機windowを復帰させる。
AeroSpaceとは同時稼働できない。

権限は手動付与する。初回の`overview on`/`overview toggle`はScreen Recordingの
公開API promptを要求し、拒否中は空のoverviewを開かず明示的なIPC errorを返す。
overviewを閉じている間はSCStreamを一切保持しない。開いている間だけ画面外駐機windowも
含むlive streamを開始し、閉じた瞬間に停止・破棄するため、通常作業中にmacOSの
Screen Recording privacy indicatorを残さない。overview表示中のindicatorはmacOSが
所有するprivacy境界であり、公開APIから抑止できない。

1. System Settings > Privacy & Security > Accessibilityで、
   登録した`mac-overflow-overview-host.app`へ許可する
2. 初回overviewで要求されるScreen Recordingを許可する
3. 初回の壁紙適用で要求されるAutomation (System Events) を許可する (壁紙picker。
   拒否中は適用がdaemon.logに記録されるだけで、他機能には影響しない)
4. `mac-overflow-overview status`で`accessibilityTrusted`と
   `screenCaptureAuthorized`が`true`になることを確認する

broker appのbundle identifierと署名はdaemon derivationから分離されているため、通常の
Nix rebuildでAccessibility許可を付け直す必要はない。TCCはNixで安全に宣言できない
macOS user stateなので、この初回許可だけは手動境界とする。未許可時のbrokerは一度だけ
promptしてstatus 77で終了し、独自pollingを行わない。再試行とthrottlingはlaunchdが所有する。

macOSのWindowServerはwindowを完全に画面外へ移動しようとすると大きな可視sliver
(実測: 左右40px、下28px)を強制する。AeroSpaceと同じく、完全な画面外座標ではなく
bottom cornerと意図的に1ptだけ交差する座標を使い、次の3段で対処する:

1. off-viewport columnと駐機windowはAeroSpaceの`hideInCorner`と同じ座標へ置く。
   左下=`(left-width+1, bottom-1)`、右下=`(right-1, bottom-1)`とし、1×1ptだけ
   screenと交差させる。完全に外へ押し出して40×28pt clampを誘発してはならない。
   横panはHyprlandの`windowsMove`と同じ横glideでanimationする
   (`Engine.panSlidePlan`): 進入columnは進行方向のside edgeに1ptだけ交差する
   positionへstageしてから横に滑り込み (この1px stripが「画面外から入ってくる
   column」のcompositor相当)、退場columnは反対side edgeの1px stripまで滑り、
   publication完了のsettleがcorner駐機frameを書く。corner→stripもstrip→cornerも
   両端1pt sliver間の移動のため視認できない。cornerを直接endpointにすると下角から
   斜めに出入りするためこの2段構成とする。workspace端のcrossはworkspace切替と同じ
   縦slide (`workspacesIn/Out` 相当) でpublishする。3列/2列表示などでfocused tiled windowが新page外へ出た場合は、corner-hidden windowを
   macOS key windowのまま残さず、新pageのanchorへAX focusを移す。両pageに残るwindowの
   focusは維持する
2. viewportはcolumn幅の倍数へsnap(盲目化復帰のreconstructはclamp座標から
   40pxずれたviewportを出すため。ずれると左端に隙間ができ前columnの覗きが出る)
3. focused windowは必ずreveal — macOSは新規windowを最前面に置き、AXに下げるAPIは
   ない。revealはpublication時の`selectFocusedPage`に一元化し、`.focused` eventの
   acknowledgeでは即時revealしない (echo抜けでviewportが引き戻されるため)。focus追従
   +2秒reconcileでのfrontmost healにより、最前面windowは常に画面内

`AXRaise`は使用しない。同一appの複数windowへ連続実行すると、model上のfocused IDが
変わらなくてもWindowServer内部でkey windowが瞬間的に切り替わり、入力途中のkey eventが
別windowへ送られる。AeroSpace式corner hidingで40×28pt sliverを回避したため、旧raise
passと2秒周期のz-order自己修復は不要になった。

現役workspaceが空のときだけ隅角が露出する。`AXMinimized`による完全隠蔽は
往復250〜275msのanimationが付き100ms切替を損なうため不採用(実測)。

perf実装: frame適用はmain直接(async hop廃止)、未変化frameのIPC skip、
animation完了後のfullReconcile廃止(2s timerへ分離)、panの画面外window snap、
SCShareableContent列挙の差分gate、新規windowのtargeted走査。
さらに (2026-08-20、Hyprland版との解離修正):

- **AXObserverのapp登録は成否を検査し、失敗・未配達は再登録する**: 旧実装は
  `AXObserverAddNotification`の戻り値を無視してpidをregistered扱いにしていた。
  起動直後のappへの登録は`kAXErrorCannotComplete`で失敗することがあり、また**既に登録済みの
  通知への重複addも同じ`-25209`を返す** (実測)。旧の`rearmApp`は無条件に登録済み扱いを外して
  re-addしていたため、生きている登録への重複addが永遠に失敗し2秒ごとのretry stormを起こした
  (実測: 同一traceに131回連続失敗、一方で元の登録は正常に配送し続けていた)。登録は両addの
  成功時だけpidをcommittedにし、`rearmApp`はremove→addの順でre-addを「初回登録」として
  意味のある成否にする。失敗なら次の`observeKnownApps` (2秒reconcileごと) が再試行する。新規app起動時は
  20ms間隔・最大38回のtargeted probeを**PIDごとに1件ずつ逐次実行**し、対象appの
  window列挙はread-only scan queue、observer rearmは4回だけに分離する。旧方式の
  15 timer fan-outと毎回のremove→addがframe queueを埋めることはない。分類は通知経路と
  同じ`classifyCreated`を使い、未登録期間に作られたwindowを採用する。probeの採用も
  `windowCreated`→`adoptCreatedWindow`の
  同一入口で行うため、通知経路と保証が一致する (実測: 新規app初回window 1.5〜2秒→
  150〜200ms、実行中appの新規windowは通知経路で15〜30ms)
- **2秒reconcileのAX走査はmain threadで実行しない (split-phase scan)**: 全app走査の
  読み取りphase (`catalog.refreshAsync`) は専用のscan queueで実行し、適用phaseだけを
  mainへ戻す。走査は同期IPCでbusyなapp 1つで10〜100msかかるため、main上では
  走査中に到着した入力がevent tapごと止まった (tick開始時の延期guardでは防げない)。
  animation中・入力バースト中は適用phaseも次tickへ延期する (display linkのframe落ち・
  周期stutter防止)
- **supersedeされたanimationは旧targetへsnapしない (carried window)**: 新animationが
  同じwindowを運ぶ場合、現positionから補間を続ける。旧targetへ一気にjumpしてから
  戻る動きが連続scrollのちらつきの主因
- **横glideと縦workspace slideは同時に再生しない (kind排他)**: animationに
  `Animator.Kind` (glide / workspaceSlide) を持たせ、異なるkindのsupersedeは
  旧animationをtargetへsnapしてから新axisだけを動かす。pan中のworkspace切替
  (端のcrossを含む) やslide中のpanが両axisを同時補間してwindowが斜めに動くのを
  防ぐ。同kindのsupersedeは従来どおり補間中frameからcarryする (連続scrollの
  滑らかさは維持)。engine側は`from` frame (lastApplied) を計算する前に
  `finishForeignAnimations`で先行snapする — 計算後だと他axisの補間中frameから
  再anchorして結局斜めになる
- **commit完了のsettleは新しいanimation実行中なら延期する**: publication間の競合で
  進行中slideの下に最終frame書込み・駐機・raiseが割り込むのを防ぐ
  (最後のpublicationが必ずsettleする)

さらに高速wheel入力の応答性 (2026-08-20、第2弾。「速くスクロールすると反映が遅れる・
画面が一瞬固まる・入力を拾わなくなる」の修正):

- **focus書き込みはmain threadから退避する** (`FocusController.focusAsync`):
  `activate` + AX focused-window設定は相手appへの同期IPCで、busyなappだと数十ms
  (kittyはactivation echoが~1.5秒後に来る程度に遅い)。これがpanのたびにmain
  runloopを塞ぎ、同じrunloopで動くCGEvent tapのcallbackを遅延させていた —
  wheel eventが滞り、tapはtimeoutで一時無効化され「入力を受け付けなくなる」。
  書き込みを対象appのper-PID AX laneへhopさせ、連続要求は
  latest-winsで1回に統合する。intent記録やmodel更新は従来どおりmain上で同期
- **drainの失敗書き込みは二段リトライで追い込む (遅延ジャンプ修正)**: 忙しいapp
  (高速scrollの描画中) はAX書き込みを一時拒否する。旧実装は0.1秒×3回で
  **ターゲットを放棄**し、窓は中間位置に放置された — 入力停止後のreconcile
  drift-heal (~1秒後) がようやく正しい位置へ動かす「途中で止まって、1秒後に
  ジャンプ」の原因。失敗した書き込みは20msのinteraction lane後も100msの
  recovery laneで再試行し、appが落ち着いた瞬間に最終frameを書く。
  permanent失敗 (demotion対象) はbackoff laneまで尽きた時だけ報告する —
  一時的に忙しいappをfloating降格させない
- **panのfocus渡しは「実際の変化」のときだけ行う**: `pan()`のpointer直下window判定が
  focused checkをバイパスしており、scroll burst中は**既にfocusされている同じwindowへ
  20msごと (最大50回/秒) の `activate` + AX focused-window書き込み**を再実行してい
  た。ターゲットappのmain threadがactivation/キーウィンドウ処理の洪水で忙しくなり、
  frame書き込みの処理が~1秒遅れる — 「途中で止まって、1秒後に移動する」の主因
  (`Engine.panFocusHandoffNeeded` がpure関数で判定)
- **AX呼び出しに20ms messaging timeoutとper-PID laneを設定**:
  `AXUIElementSetMessagingTimeout`をdaemonが扱う全要素に適用する。defaultの6秒timeoutと
  process全体の単一serial queueでは、忙しいapp 1つが他appのframeまで止めていた。
  現在は同一app内だけを直列化し、異なるappのpublicationは並列に進む。busy appは20msで
  failしてretry laneへ移るため、他appの100ms budgetを消費しない。per-call共有には
  8msの下限 (`axCallTimeoutFloorSeconds`) を設ける — 実測でkittyの健全な書き込みは
  5〜8msであり、25ms÷6窓≈4msのtimeoutはfalse busy判定で+20ms retryを発注し、
  「レイアウト確定のもたつき」の正体だった
- **Verified publication (着地検証付き出版)** (2026-08-25): AX書き込みの`success`は
  appがframeを適用したことを保証しない (最小sizeクランプ、自己復元)。各PID laneは
  検証可能な最終targetごとに書き込み後50msでbatched WindowServer probe (1回の
  全窓走査、~1ms、AX IPCなし) を走らせ、target≠実測ならengineへ報告する。engineは
  2回まで同一targetを書き直し、それでも不一致なら**appのframeを受容**して同一targetの
  書き込みをskipする (`FrameApplier.isConstrained`)。以前は唯一の検証が2秒reconcileで、
  ドロップ後〜0.8秒の未着地や、システム設定窓の196回連続drift heal (2秒毎の永久
  ジャンプ) が起きていた。駐機 (park) targetはWindowServerの設計上クランプされるため
  検証対象外。外部移動 (ボタン解放・非drag) は150ms debounceで1回だけtargetを再主張
  (`Engine.reassertExternalDrift`) し、以降は同一の受容ラダーが終結させる
- **reconcileは入力直後と書き込み滞留中は延期する**: 2秒reconcileの全app AX走査
  (`catalog.refreshAsync`) は同期IPCで、即時切替 (duration 0) 構成では
  animation延期guardが一度も発火しない。読み取りphaseはscan queue上で実行して
  mainを止めないが、適用後のrelayout等は入力中に実行すると固まりとして視認する。
  pan/workspace切替から0.5秒以内、またはapplierに未書き込みframeが残る間は次tickへ
  延期する (純粋関数 `Engine.shouldDeferReconcile` が判定、適用phase再チェック)

さらに高頻度操作 (毎秒複数回) の固まり (2026-08-20、第3弾。残っていた同期AX IPCを
main threadから全排除):

- **AXObserverの通知記信を専用threadへ移す** (`WindowObserver.axRunLoop`): 通知は
  runloop source経由で届き、分類前に同期AX IPCが必要 (要素のrole読み取り)。これが
  main runloopで動いていたため、自daemonの書き込みが生成する通知のたびにmainが
  appへの往復で塞がっていた (1操作ごとに複数通知)。専用threadで分類し、分類済み
  eventだけをmainへdispatchする。engine状態は引き続きmain confined。echo表
  (`FrameApplier.pending`) はobserver threadからの参照が生じたためlock保護
- **focusedAppChangedの読み取りはmainから退避**: 自分のfocus書き込みがappを
  activateするたびにfocusedAppChanged通知が来て、旧実装は通知ごとに
  `AXFocusedWindow`の同期読み取りをmainで実行していた — 実質「1操作 = main上の
  app往復1回以上」が固まりの主因。読み取りは対象appのAX laneへhop (focus書き込みと直列化
  され、書き込み後の状態が見える)、結果だけmainへ
- **外部移動の分類はwindow-server queryで行い、destroy確認は延期しない**: 移動分類は
  window-serverの単一window bounds query (~1ms、AX IPCなし) でframeを更新する
  (旧実装はAXへの同期往復2回で、忙しいappだと最大0.5秒main runloop＝event tapを止めた)。
  destroy再確認も中身が1msの生存probeになったため入力バースト中でも即時に処理する
  (旧実装は全window走査をmainで伴うため0.5〜1.5秒延期していたが、scroll直後のwindow
  closeのreflowが予算超過する残骸だった)
- **state.jsonの書き込みをutility queueへ**: publicationごとの永続化がmain上の
  ディスクI/Oになっていた。latest-wins統合で連続操作は1回の書き込みに潰れ、
  終了経路 (handover・SIGTERM) は同期的に書いてpendingを清算 (古いsnapshotが
  新しい後に書かれることを構造的に防ぐ)

## 適用frameの整列とpanの一致 (2026-08-20、同日修正)

Hyprland pluginは`Model::alignBoxToPixels`(左右端の独立丸め)で全boxを丸める。
macOS版は丸め方自体を「位置とsizeの独立丸め」(`Engine.alignBoxPreservingSize`)
に変えた。端を独立に丸めるとgapありの等分幅 (497.5pxなど) がslot依存の整数幅
(slot 0で498、slot 1で497) になり、panのたびにwindowが1px resizeされてterminalが
全コンテンツを再描画する — 横scroll中のちらつきの実測原因 (1710px画面で853/852反転)。
sizeを丸めればwindow frameはslotによらず一定で、moveだけのpanでは再描画が走らない。
右端columnは最大(column数-1)pxだけworkAreaを超える。panのpage選択はpluginと同じ
`pageAtViewport` anchor snapに加え、pageが選べない稀な場合 (手動split profileで
交差column数が表示数を下回る) は最初に交差するcolumnへflushさせて左端がcolumn途中で
切れないようにする。batch (`pan ±N`) は離散N回と同じmodel計算を1 publicationで適用する。

## animation中のイベント経路のgate (2026-08-20)

macOSはapp側もwindowを動かすため、event経路の副作用が進行中のslideを壊す:

- **switch中のAX focus eventはacknowledgeもrevealもしない**: 従来は即時
  `revealFocused` → `relayout(animated:true)` が走り、workspace slideが途中で
  targetへsnapされてwindowが瞬間移動していた (「戻ったときに位置関係が復元され
  ない」の主因)。settle passのfocused-page規則がslide完了後にacknowledge・revealする。
  `revealFocused`自体も実行中animationで早期returnする (2026-08-24追加):
  panのfocus handoffがappをactivateすると`focusedAppChanged`通知→`acknowledgeFocusReport(reveal:true)`
  が走り、glide実行中のrelayoutがentryをrecord.frame (駐機corner) から組み直して
  いた — 進入windowが下cornerから斜めにslide-in、glide全体がrestartしてちらつく
  (「滑らかでない・下からスライドin」の実測原因)。
- **animated relayoutもpanと同じstagingで駐機遷移を扱う** (2026-08-24追加):
  `relayout(animated:true)`は`Engine.panSlidePlan`で分類し、進入windowは自cornerの
  side edgeにstageしてから滑り込み、退場windowは反対側stripへ滑ってsettleが駐機する。
  従来の`from = record.frame`直接補間はfocus reveal等でcorner↔slot間を斜めに
  動かした
- **switch中の新規window採用はsettleまで保留する**: 挿入reflowがslideの下に割り込む
- **非animationのrelayoutは実行中animationをsupersedeさせてから適用する**:
  tickerが古いfrom/toで補間frameを書き続け、即時適用と書き合うのを防ぐ
- **floating windowはworkspace切替で付け替えない**: 従来はoutgoing workspaceの
  floatingを新しいworkspaceへ移していて、保存frameが失われswitch-backで位置が
  復元されなかった (設計違反だった)。元workspaceのままで駐機・復帰する

## layout publication (描画管理)

Hyprland plugin 33b384a の`LayoutPublicationCoordinator`を移植した規律
(Hyprland版のcompositor transaction経路はmacOSにAX一括適用APIがないため非移植。
generation規律のみを持ち込む):

- animated relayout/workspace切替/panは、開始時に`LayoutGenerationSequence`から
generationを受け取り、`Animator`のanimationに携帯させる
- animationの完了 (自然完了=committed、supersede/即時snap=cancelled) は
`LayoutPublicationCoordinator.complete`で判定する:
  - **commit**: そのpublicationのtargetsが適用状態 → settle pass (park + relayout + raise)
  - **fallback**: 最新のpublicationが中断された (reload-config等の即時snap) → 全体settle
  - **ignore**: supersede済みの旧publication完了 → 何もしない
- 従来はsupersedeされたanimationの完了も無条件にpark + relayoutAll + raisePassを
実行し、連続操作中に進行中のslideに対して目標frame書込み・駐機・z-order操作が
割り込むglitchがあった。ignore gateで解消される
- duration-0設定でもpublicationは必ず一度だけcompleteする (Animatorが即時committed
完了をscheduleする)。beginしたgenerationは必ずcompleteと1:1になることが規約

## overview描画とdrag配置予覧

描画構成もHyprland pluginの`OverviewRenderer`に合わせる。overlayは通常配置windowを
半透明scrim越しに残さず、monitorごとのdesktop backgroundを不透明に描いた上へ、
`OverviewModel.planContent`/`mapContentBox`の同一geometryでlive windowだけを縮小描画する。
macOS版独自のworkspace card背景・外枠・番号は描かない。これにより通常配置の巨大なwindowが
previewの外側へ透けることも、card装飾でpluginとwindowサイズが違って見えることもない。

### overviewのcard列とworkspace生成

overviewのcard列は実在するworkspaceだけを並べる — 両端に「空workspaceの扉」cardは
offerしない。stackの端でscrollは止まり、存在しないworkspaceがoverviewに現れることはない。

- **scroll (wheel/2本指、上下)** はcard間の純粋なview pan (plugin `scrollAt` parity)。
- **空のままのactive workspaceからscrollで抜ける** と切替となり、その着地pruneがworkspaceを
  破棄する (「空workspaceは自分がいる間だけ実在する」Hyprlandの体感の継続)。
  windowを1つでも置けば定着する。
- **workspaceの新規作成は通常画面の操作のまま**: 相対移動 (Option+左右矢印・Option+click、
  Hyprland `r+1`/`r-1`相当) と数値指定 (`workspace N`、Command+数字) のみ。端の空workspaceに
  いる間、その方向へのnext/prevは新規作成せず何もしない (番号が際限なく増えない規則。数値指定は
  明示的な作成なので常に有効)。
- window同士の間などcardの空き領域のclickは「そのworkspaceへ切替て閉じる」。
  どのcardでもない場所のclickは従来どおり閉じるだけ。
- scrollのstep間引きはpluginのoverview scroll debounce (200ms) と同じ発想で180ms。
  移動先表示は中心cardへのaccent ring (open/close transitionも中心card基準)。

通常画面のOption+wheel pan端 (plugin `crossWorkspace`) は従来どおり実在workspaceのみを
渡り、新規作成しない — pluginのoverviewもworkspaceを作成しないため、新規作成が通常画面の
操作だけになった点もplugin parityである。

### ウィンドウの余白と枠 (Hyprland gaps/border parity)

- **余白**: Hyprlandは`Space::recheckWorkArea`で`general:gaps_out`分だけtiling work
  areaを内側へ縮め、pluginのalgorithm全体 (geometry・viewport clamp・page可視判定)
  がその縮めたboxに対して動く。同じ規則を`Engine.tilingArea(for:)`で移植する:
  `[layout] inner-gap` (= `gaps_in`、window間) と`[layout] outer-gap`
  (= `gaps_out`、work area縁) で、実際のwindow配置もoverview cardも同一のgeometryに
  なる (overviewにはgapがスケールされて現れる)。`layoutGeometry`のboxはpluginの
  `geometryFor(state, Box{0,0,w,h})`と同じcontent-relative座標に揃え、screen座標への
  変換 (frame書込み・drop indicator・再構築) だけがtiling area原点を加算する。
  corner駐機 (Parker) とdrag判定は従来どおり生のwork areaを使う。
- **枠**: macOSは他processのwindowの内容をcompositeできないが、枠はringであって
  内容ではない — 座標はdaemonが把握している。overviewでは各previewにpluginと同じ
  位置に描く。`[border]` (`size`/`active-color`/`active-color-secondary`/`active-angle`/
  `inactive-color`/`corner-radius`/`glow-color`/`glow-radius`) はHyprlandの
  `border_size`/`col.active_border`/`col.inactive_border`に対応する (default: 3px — Hyprlandの
  2pxより1px太い。他appのwindow上に重ねるringはcompositor内の同幅borderより細く
  見えるため。active 45°の`#7aa2f7`→`#bb9af7` gradient、inactive `#292e42`)。
  `glow-color`/`glow-radius`はJankyBordersの`glow(0x…)` color
  style相当の追加 (Hyprlandにはない): focused windowの実ringまわりに
  blur `glow-radius` (default 10pt) のhaloを溢わせる。空文字 (default) で無効。
  overview previewは常にflatのまま。overviewではfocused windowだけがactive gradient、他はinactive色、
  選択枠はpluginの`renderSelection`と同じactive色・`max(2, round(size*scale))`幅で

### maximize (Hyprland `fullscreen` mode 1 parity)

`fullscreen`コマンド (Option+F / `mac-overflow-overview fullscreen [toggle|on|off]`) は
Hyprlandの`hl.dsp.window.fullscreen({ mode = 1 })` (maximize) を再現する。
Hyprlandではmaximizeはcompositor coreの担当でpluginはlayoutを提供するだけのため、
macOS版ではengineがcore相当も持つ (`EngineMaximize.swift`)。挙動はHyprland 0.55.4
実装に合わせる:

- **frame**: 最大化windowのscreen boxは常にtiling area (core `CAlgorithm::recalculate`
  の`FSMODE_MAXIMIZED`分岐が`Space::workArea()`へpinし続けるのと同じbox)。
  `resolveTargetBoxes`がそのwindowのboxだけを差し替えるため、model上のcolumn slotは
  保持され、pan・column密度変更・隣windowの移動は裏で普通にreflowし続ける
- **workspaceに1個**: 別windowをmaximizeすると既存は自動でunmaximize
  (core `setWindowFullscreenState`)。unmaximize時はslotのcolumn boxを再publishして
  元に戻す (pluginの`RECALCULATE_REASON_TOGGLE_FULLSCREEN` cache破棄と同じ役割)
- **focus lock**: 最大化中は方向focus・follow-mouse・pan後のfocus handoffが裏の
  windowへ届かない (coreのwindow-from-point fullscreen優先とdirection検索skip)。
  ただしmacOSはappが自分でfocusを奪えるため、AXからの外部focus報告は
  あえて受け入れる (奪い合いになるため。次のfocusコマンドでmaximizeへ戻る)
- **移動no-op**: 最大化window自体の`move`は無視 (core `moveWindowOrGroup`の
  `isFullscreen`早期return)。title-bar dragも持ち上げ無し・dropでtiling areaへ
  snap-back (compositorのno-op相当のmacOS表現)。workspace移動
  (`move-node-to-workspace`・overview drag) するとmaximizeは移動先workspaceへ付いていく
- **overview**: 最大化windowはreal box (見えているpage領域) をslotとは別に描き、
  他previewの上に重ねる (plugin `windowPreviewBox` + `fullscreenTargets`を最後に描く
  のと同じ)。hit-testも最前面優先
- **永続化**: `Workspace.maximized`はstate.jsonへ保存・復元し (v5 snapshotと互換、
  daemon再起動を跨いで維持)、`status`の各workspaceに`maximized`として出る
- native fullscreen (緑ボタン / mode 0) は従来どおり管理外 (下の制約)
  最後に重ね描きする。
  通常tiling中もfocused windowには`Sources/OverflowKit/UI/ActiveBorder.swift`がactive gradientの枠を
  付ける (Hyprland `col.active_border`相当): DropIndicatorと同じ作りのclick-through
  panel 1枚をwindowの実際のframeへ重ね、幅は`border_size`そのまま (`size = 0`で
  Hyprland同様無効)。frameはwindow-serverの単一window query (~1ms、AX IPCなし)
  で追跡する — daemonの書いたframeではなく実frameを見るため、AX書込が遅れる
  busyなappでもwindowと枠は離れない。移動中 (自前animation・armed drag・frame変化
  の0.5秒後まで・mouse chord入力直後) はdisplay link rate、安定後は約10Hzの低速
  pollへ落ちて常時負荷を避ける。overview開中・駐機corner (1pt sliver)・管理外
  windowへのfocus切替中は枠を消す。inactive色の枠は全実windowには描かない
  (全window追跡はpanelとqueryがwindow数分必要になるため。overviewがactive/inactive
  の全体像を持つ)。
- **角丸**: macOSのwindowはapp自身が角を丸めており (標準的なAppKit windowは
  Big Sur〜Sequoiaで約10pt、macOS 26 Tahoeはwindow styleごとに変わる — toolbar付きは
  大きく、titlebarのみは小さい)、公開APIで他processのwindow shapeは読めない。
  macOS 26+ではSkyLight private symbol `SLSWindowIteratorGetCornerRadii`
  (JankyBordersがTahoe対応で採用した手法) でwindow serverから各windowの実半径を
  読む (`AXKernel.windowCornerRadius`、dlopen/dlsym解決 — `_AXUIElementGetWindow`
  と同じ規律の2つ目にして最後のprivate API。Tahoe実機ではVivaldi 20pt/
  kitty 0ptのような真値が返る)。解決順はbundle identifier override >
  owner名override > server実測値 > `[border] corner-radius` (default 10pt)。
  serverが答を持たない古いmacOSではdefaultと
  `[border.corner-radius-overrides]` (keyはbundle
  identifier、fallbackでwindow-serverのowner名) の運用に戻る。実際の半径は
  `mac-overflow-overview measure-corners` で検証できる: 管理下の全windowを1回だけ
  SCScreenshotManagerでcaptureし (1px/point)、alpha maskの角を四半円モデルで
  フィットしてappごとの実半径を報告する。server回答の検証、古いmacOSでの実測、
  どうしても合わないappのpin出しに使う。実行中だけScreen Recording privacy
  indicatorが点く (明示的コマンドであり通常tiling中のcaptureは一切行わない)。
  ringの外側はその半径、内側は幅ぶん引いた半径、overview previewの枠も同じく
  丸まる (previewのcapture画像自体がappの角丸を含む。半径はpreview scaleに追従し、
  `0`でHyprland同様の直角になる)。

drag配置予覧は33b384aの`PlacementPreviewRenderer`に相当する移植。drag中のoverviewは、
pointer直下の固定矩形ghostではなく、dropで確定する結果をそのまま描く:

- 予覧はdropと同じ`Engine.planOverviewDrop` (中身は`Model.planMove`、pluginの
`movePreview`+`movedTarget`と同じ単一plan共有規律) で組み、WYSIWYGを構造で保証する
- drag元cardはdrag対象を除去した再flow状態、drop先cardはplan挿入済み状態を描画し、
挿入位置にaccent色の予覧枠 (fill 0.16 / 4px outline 0.95、pluginと同じ定数) を重ねる
- pointerがcard外(予覧なし)のときはcaptureを0.7 alpha + active枠で描く
  (pluginの`renderDraggedWindowAt`相当) — 旧来の半透明矩形はcapture無し時のfallback
- floating windowのdragは再flowなしの落下跌フレーム予覧のみ
- 通常画面dragのlive previewは対象windowをmodelから一時的にliftするため、release時の
  workspace解決は現在のassignment (lift後はnil) だけでなくdrag開始時snapshotへfallbackする。
  旧実装はここでdrop planを実行せず、2秒reconcileが再採用するまで実測1.434秒停止していた。
  releaseはorigin workspaceへ即時planMove・relayoutする
- macOSのSCStreamはwindowごとにnative解像度 (病的な巨大windowのみ最長4096pxでcap) で受け取り、sample callbackでCGContextの`.high` filter
  (Lanczos級。CIFilterのKVCは誤keyでNSException→daemon crashを起こすため不採用) によりoverviewが実際に描画するslotサイズ
  (model box × plan scale × monitor backing scale) へ縮小してから保持する (queueDepth=1で最新frameのみ)。縮小先のcolorspaceはsourceのまま
  (P3→sRGB変換で色が濁らないように)。SCK自身のwidth/height缩小 (旧実装: slot、さらに旧: 最長1600px) は内部scalerが唯一のresampleとなり、
  scaleが1に近いoverview (少数workspace) で一様にぼやけたthumbnailになっていた。native受信+高品質縮小でwindowのpixelと表示の間のresampleは
  管理下の1回だけになる。旧native Retina解像度×3 surface/windowは6windowで実測peak 513MB、3秒sampleの約20%をCoreImage
  CGImage化に費やしてdrag描画と競合していた (queueDepth=1で再発なし)

### サイドパネル

通常画面の右端に、workspace切替の影響を受けないdock領域を置く。内容は複数slot (`[panel.app.N]`)
で、既定はkitty terminal (`--single-instance --title overflow-panel` で専用windowを起動、
`overflow-panel` title marker付き。2026-11-16にVivaldi slotから差し替え)。
caps overlayとは独立に共存する。

- 画面右端の縦stripをclickすると開閉 (IPCは`panel <toggle|on|off|next|prev>`)。**視覚上あらゆる状態で透明** —
  idle・hover・開状態のどれでも装飾を描かず、状態はdock window自体の有無が表示する。
  ただしWindowServerは完全透明 (alpha=0) pixelへclickを配らないため、hit zone全体に
  1%黒fillを敷いて押せる状態を維持する (実用上視認不可能)。hit zone幅はinner-gap+
  外側gap (gap内には何もtilingされないためwindowを覆わない)、縦幅はwork areaの実質全長
  (上下12ptの余白のみ)。pill右端は画面右端に一致するため (右側Dockなし構成)、
  pointerを行き過ぎさせられないedge targetになる
- **strip上でscrollすると内容slotを切替える** (下回し=次、上回し=前、wrap)。選択slotのwindowだけがdockに表示され、
  他のdock済みwindowは右下corner駐機に入る。切替はframe swapのみで予約幅は不変のためtilingは動かない。
  IPCでも`panel next`/`panel prev`で切替できる
- 開いている間、primary monitorのtiling areaが「panel幅 + inner-gap」だけ狭まる。幅は
  `panel-width-fraction` (既定0.25 = 画面幅の1/4、0なら絶対値`panel-width`) がwork areaから計算する。
  `panel-width`はframeではなく上限値で、読み出しは保存幅と同じ`Engine.clampedPanelWidth`
  (160pt以上・work areaの6割・上限4096pt) を通る。work areaの6割を超える設定値は6割になる
  (1920ptのwork areaでは4096ptが1152pt)。
  2列表示は列を維持したまま狭く追従する (列が減るわけではない)
- **幅はdragで変更でき、記憶される**: dockの境界は双方向splitter。docked windowの左枠をdragするか、
  最右columnの右枠 (＝dockの左枠とinner-gap 1つ分だけ離れた境界) をタイリング側からdragすると幅が変わる
  (clamp: 160pt〜work areaの6割)。
  drag中は毎tick (40ms throttle) 予約幅が追従し、tilingは手の下でreal timeに動く — dock側からdragすれば
  panel windowが手に追従し (`previewPanelUserResize`)、タイリング側からdragすればdock windowが境界へ再接着して
  追従する (`previewPanelBoundaryResize`。手が持っているのはtiled windowのためdockのframeはengineが動かす)。
  解放時にdockは右端へ再接着しtiling予約が追従、幅は`state.json` (schema v6) の`MonitorSnapshot.panelWidth`へ
  ディスプレイごとに永続化され、toggle・daemon再起動・rebuildを跨いで維持される。display UUIDを持つディスプレイは
  解像度変更や再接続 (runtime idの振り直し) も跨ぐ。UUIDを返さないディスプレイの`runtime:` keyはidが変わると一致せず、
  保存幅は引き継がれない。restoreが復元しなかったディスプレイ (不在・suspended・WindowServer sessionやnative Spaceの
  不一致) の幅も、schema v10のoptional table (`panelWidthsByDisplay`、`DisplayIdentity` key) からrestore時にseedされるため、
  休眠contextがinstallされなくてもdockの幅へ戻る。休眠contextがinstallされるときは、そのcontextの記録の幅が使われる。
  休眠自体も同じWindowServer sessionと記録済みのnative Spaceを要し、どちらかが欠けるとそのsnapshotごと落ちるが、
  幅と密度はtableに残る。密度も幅も休眠contextで既定へ巻き戻らない。設定値は初期既定に降格。位置dragと高さ変更はrubber-bandで戻る
- **最大化** (Hyprland maximize parity): 表示中slotのwindowは`fullscreen` (Option+F / IPC `fullscreen toggle`) で
  tiling area全体へ最大化できる。最大化中はdock予約が消えてtiling columnは全幅へ再layoutされ、外枠dragで解除。
  slot切替・panel閉・window破棄で最大化は自動クリア
- panel windowはworkspace modelの外に置くため、workspace切替・pan・overview dropは
  構造的にpanelへ触れない。閉じている間は他の非active workspace windowと同じ
  右下corner駐機 (1pt sliver) に入る
- 開閉stateはstate.jsonに持たない。daemon再起動時は採用windowのframeから復元する
  (駐機zoneにあれば閉、dock frameにあれば開 — 2026-08-28改訂。旧「on-screenなら何でも開」は、dock window死亡後に開いた
  同app新規windowを吸い込んでいた)。
- **表示windowが死んでもdockは閉じない** (2026-11-12改訂)。意図的なclose (`⌘W`) や
  app側のupdate relaunchで表示中slotのwindowが死亡した場合、dockは開いたまま予約を保持し、専用windowの
  再launchで内容を回復する。app生存中なら短時間で、appご消えた場合はsession復元windowの再採用 (dock frame
  実在による背景採用) を待ってから再launchする。ただしdockに着いてから30秒未満しか生きなかったwindowのcloseが
  3回連続したslotは、再launchを止めて同じ断念state (閉・予約解放・回復なし) に入る (2026-11-25改訂)。
  30秒以上生きたwindowのclose、appのquitやupdate relaunch、`panel on`、slot切替はこの予算を
  初期化する。display再構成で消えたwindowはcloseに数えない。refill timerはarm時のdock displayを記録し、発火時に解決し直すため、
  表示再構成や、dockが属するnative Spaceへ戻る切替でmonitor contextが変わっても、同じdisplayのdockなら回復は
  give-upで終わらない。dockのdisplayが別displayへ移った、または消えた再構成だけがtimerを落とす (2026-11-25改訂)。UUIDの無いdisplayはid再発行で`DisplayIdentity`が変わるため、このidentity checkでgive-upする。dockのSpaceを離れている間にrefill timerが発火してもstampは残り、deadline内に戻れば再armしたfireがdockを回復する。deadlineを過ぎて戻った場合は`panelRecoverySweep`がdockを閉じる。規定時間内にwindowが現れなければdockは自ら閉じ、toggleは
  即座に応答する — 「開いているのに空」の状態を残さない。再launchを予定できないslot (bundle-idの無い
  owner-name専用slot、launch失敗) は満了を待たずに同じ断念経路を即座に実行し、待機中のlaunch (throttle内) は
  満了まで保持する。
- 閉じたwindowを再launchし続けないclose budget。dockに着いてから30秒未満しか生きなかったwindowのcloseが
  3回連続すると、dockは再launchせず閉じて予約を解放する。30秒以上生きたwindowのclose、appのquit/update relaunch、
  明示的な`panel on` (開いているdockへの再要求を含む)、`panel next`/scrollのslot切替は回数を初期化する。engineの
  再構成ではdock windowのidを損失予定として記録し、そのdestroyは数えず回数も初期化しない。生存が確認できたidは、
  slotがrecordを取り直したとき、Space restoreがwindowを戻したとき、reconcile sweepが2回続けて生存を見たときに
  損失予定setから外す。1回だけ生存が見えたidはclose animation中の死亡かもしれないのでmarkを残す。
  macOSはCGWindowIDを再利用するためidはwindow同一性ではない。閉じたdockを開く経路は`panel on`、
  dock frameでの採用再open、Space restoreで、いずれも回数を初期化するので、その次のclose 1回で再launchに戻る。
  `panel on`は1回launchし、dock frameでの採用再openとSpace restoreは保存済みのwindowを戻す。slot切替は回数を初期化するが、
  閉じたdockは開かない。回数と損失予定id setはmemoryのみで、daemon再起動で消える。
- 採用規則: `[panel.app.N]`の各slotに一致するappの**未所属**standard windowを1件ずつdock。ただし背景採用
  (reconcile掃引・created通知) が採用できるのはdock contentのみ — 駐機中、dock frame実在、`title-contains` marker一致、
  panel自身のlaunch待ちのいずれか。明示的な`panel on`は未所属windowを何でも採用できる。
  caps overlayが`claimFloatingWindow`でfloatingとして主張するwindowは全採用経路から除外され、`panel on`でもdockしない。
  `panel next`/`prev`でvacant slotへ切り替えたときも背景採用の規則だけを適用し、dock contentがなければそのslotの専用windowを起動する
  (2026-11-25改訂)。
  `title-contains` filter
  (既定では未使用) を持つslotは、titleにその文字列を含むwindowだけを採用する — 起動引数`--title`と対に
  なるmarkerで、通常tilingされるappから専用windowだけを識別する。workspace columnに所属済みのwindowは引き抜かない
  (dockは専用windowを持つ)。dock済みの間に開いた同appのwindowは通常どおりtilingされる。`panel on`/slot選択時に
  未所属windowがないときはappを起動して専用の新規window (`launch-argument`) を作らせ、それをdockする
- docked windowのdestroy誤検出対策: observerのdestroy ladderと単一window queryで「消えた」となっても、full window list
  で再検証し、その時点でidがまだ載っていればspuriousとしてrecordとslotをそのまま残す。それでも消えていれば250ms後に
  再検証し、なお消えていなければじめてdockを解体する。spuriousの間もdock windowは管理されたままで、次の2秒scanの
  再登録を待たずにmaximizeとrubber-bandの書込みが届く (2026-11-25)。Chromium系appはAX書込みでAX treeを
  組み替えるためdestroy通知が飛ぶがwindowは生存しており、初版はここでdock解体/再dockを繰り返して予約幅がflipして
  全windowのtilingが乱れていた (実測: daemon.logに同一window idのdestroyed/dock循環)
- panel windowの位置dragと高さ変更resizeはrelease後にdock frameへrubber-bandで戻る
  (幅変更は上記のとおりdrag中から予約に反映され、解放時に確定・永続化 — タイリング側からの境界dragも同様)。
  panelにfocusがある間の`focus`/`move`/`fullscreen`はno-op (またはfirst-available focus)。
  follow-mouseはpanel上でfocusを変えない (`panelContains` gate — panel領域のpointerで下のwindowを狙わず、
  clickでmacOSが自然にactivateする)。そのためpanel click後もfocusが奪われず、Option+F (最大化) がpanelに届く
- 横scrollのpan glide (animation有効時) もpanelを乱さない: staging/退出stripはmonitor端
  (完全に画面外) を使う (`panEdgeFrame`の`screen`引数 — tiling area右端はdock左端という内部境界で、
  そこに静止させるとcolumn本体がdock帯の上に乗る)。さらにdockが開いている間、右側affinityの入退出columnは
  sweepせず直接snapする (`panSlidePlan`の`dockOnRight` — 入場columnは自slotへ着地、退場columnはcorner駐機へ移動。
  macOSにはlayer-shellがなく、dock帯の横切りの裏側へ隠す手段がない。AXRaiseはChromium系が無視するため信頼できない。
  columnがdock境界で出現/消滅するのは「dockの裏から出てきた」見え方で、Hyprlandのlayer panelが無料で隠してくれるのと同じ)。
  実ウィンドウがdock帯を横切ることは構造的に起きない
- 既知の制限: animation有効時 (`animation.duration-ms > 0`) のworkspace slide中のみ、
  slide proxyの不透明coverが数十ms panelを覆う (duration 0既定では起きない)。複数monitorでは
  panelはprimary monitor固定

### 壁紙picker

画面左端に、壁紙のthumbnail listを表示するpickerを置く。サイドパネルdock
とは対照的に**tiling areaの予約を取らない** — 開いている間だけtilingの上に浮くtransientなoverlay
(floating level)で、選択・outside click・toggleで閉じる。

- 一覧は`[plugin.wallpaper] directory` の画像fileを拡張子filter (png/jpg/jpeg/tiff/heic/webp/gif等) して名前順に並べる。
  file名を`00-`/`01-`のようにzero-padすれば、その並びがそのまま表示順になる
- thumbnailはImageIO (`CGImageSourceCreateThumbnailAtIndex`) で最大512pxに縮小decodeし、
  background queueで順次差し込む (URL+mtime cache付き。元画像は4MB級もあるため全decodeしない)。
  decode前は薄いplaceholder card
- **clickで全desktopへ適用**: 旧helperと同一のAppleScript (`tell application "System Events" to
  repeat with desktopItem in desktops … set picture of desktopItem to POSIX file`) を
  `/usr/bin/osascript`で実行し、成功したらpickerを閉じる。初回のみAutomation (System Events) の
  permission promptが出る (拒否されたらdaemon.logに記録され、pickerは開いたまま)。
  適用後のoverview背景cacheはURL+mtime keyのため、次回openで自動的に新壁紙を拾う
- 現在の壁紙は`NSWorkspace.desktopImageURL`とsymlink解決で突き合わせ、active gradient枠
  (overviewのfocused windowと同じring) で強調する
- 開閉は (a) 画面左端のtoggle strip (右端のside panel stripと同じ透明strip。picker開中のstrip
  clickはoutside-click扱いにせずtoggleへ回す)、(b) IPC `wallpaper:toggle`、`wallpaper:on`、`wallpaper:off`。
  開閉stateは持たず、daemon起動時は常に閉
- 高さは内容に合わせて縮み (work areaのouter-gap内側、上端anchor)、溢れたらscroll。
  幅は固定 (`WallpaperPanelController.panelWidth`)。`wallpapers`が空ならpicker・stripとも無効。
  directoryは設定されているが画像が0件なら、drawerは「壁紙がありません」の1行分の高さで開く

### solid-black mode

壁紙が**真っ黒単色**のときだけ、自repo所有の半透明surfaceを「透ける表示」から
「完全な黒」に切り替える。それ以外の壁紙では何も変わらない。

- **判定はコンテンツベース** (`WallpaperTint.isSolidBlack`): 壁紙fileを≤24px
  thumbnailに縮小decodeし、全pixelがほぼ不透明かつ全channelが
  `solid-black-threshold` (default 8) 以下のときだけ真っ黒と判定する。
  生成済みの黒単色壁紙は合格、wallpaper3 (黒にflattenした被写体入り) は不合格。
  読めないfileは「真っ黒ではない」扱い (通常表示が安全default)
- **bar**: fillを無色透明から完全不透明の黒へ (`BarStyle.backgroundAlpha(
  solidBlackWallpaper:)`)。text色はそのまま
- **kitty**: 全remote-control socket (`/tmp/mykitty-*`) へ
  `kitty @ --to unix:… set-colors --all --configured`を放送。対象は
  runtimeで色を変えられるsurfaceのうちdotfilesが値を持つkey —
  `background`、`active_tab_background`、`inactive_tab_background` —
  を`solid-background` (`#000000`) に、`active_tab_foreground`を
  `solid-foreground` (default `#c0caf5`) に。戻るときは同じkey setを
  dotfiles kitty.confから導出した値 (`normal-*`) でpushし直す —
  **明示的`--configured`復元**。`set-colors --reset`は使わない:
  既存windowは戻るが新規windowが読むconfigured色は戻らない
  (kitty 0.48.2で実証)。`background_opacity`は触らない —
  真っ黒壁紙の上では`0.7 × #000000 = #000000`なので、ctrl+k/jの動的
  opacity操作はそのまま生きる
- **macOS titlebar**: runtimeでは変更できない (`set-colors`は
  `macos_titlebar_color`を受け取るが適用しない)。kitty.confへ
  `macos_titlebar_color background` (特殊値) を追記して
  背景色に追従させる — pushされた色に自動で合う。通常時の見た目は
  不変 (静的値#141414は背景色そのもの)。起動時optionなので導入時に
  一度kittyの再起動が必要
- **watchの分担**: bar processがclockの毎秒tickで`desktopImageURL`をpath+mtime
  cache付きで監視し (System Settings経由の変更にも追従)、自分のfillとkittyの
  両方を切替える。daemonはpicker適用直後 (適用path既知・desktopImageURLと
  競合しない)・起動時・新規kitty instance起動後 (Option tapのfresh起動、
  panelの`open -n`起動 — kitty.conf色で起動するため) に再pushする。
  両pusherは冪等 (同色のset-colorsは無変化)
- **既知の限界**: Dock/Spotlightから直接起動したkittyや、壁紙on/off
  素早い切替中に前mode色で生まれたwindowは一瞬ずれるが、barが30秒
  ごとに現在modeの色をre-assertするため自動で収束する
  (`[kitty] command`を空にするとkitty側だけ無効化できる)

### caps overlay

**Caps Lockでbrowserを画面中央に呼び出し、他のwindowを退避させる**overlay。対象は
`[plugin.caps-overlay]` `bundle-identifier` (default: Vivaldi。未起動ならappを
launchする)。

- **caps lockと通常windowの分離**: caps lockは**専用window**だけを
  所有する。所有windowがない場合、既存windowは決して奪わず
  `launch-argument` (default `--new-window`) で専用windowを新規に開き、
  その新規windowを所有する (`open -n -b` route — サイドパネルdockと
  同じ。panel初版のwindow窃取失敗の再発防止)。所有windowが閉じられ
  たらhiddenに落ち着き、次のsummonが新しい専用windowを開く。通常の
  Vivaldi windowはtileされ続け、caps lockの対象にならない。

- **toggle**: 表示=appをunhideし、所有する専用window (未所有なら
  `launch-argument`で新規launchされたwindow。既存windowは候補外、
  side panel dock中も候補外) をfocus画面のcentering area**全体** (work area − outer gap — ZENの
  maximizeと同じ「全面」定義。fraction設定は廃止) に配置して
  activateすると同時に、**同monitorの全tile windowを下端に沈める退避**
  をさせる (各windowはxを保ったまま下端直下へ — サイズ完全保存、
  column model不変) (app内のkey windowにする
  `kAXFocusedWindow`書き込み)。非表示=専用windowを**corner parking**
  で隠す (右パネルと同じframe管理 — `applyFrame` publish、Parkerの
  右下隅parking。app全体のhideは通常windowを道連れにし、minimizeは
  Dock表示・restore raceの原因になるため不採用)。capture・配置は
  settle pathに一本化され、AXのsettle遅れがあってもtickが回復する。
- **Caps Lockはconsume + 補正再送**: 修飾latchはHID層 (tapより上流) で
  確定するため、握り潰すだけでは以降のkeyDownにcaps flagsが載る。
  tapはkeyをconsumeした直後、**alpha-shiftを除去したtag付き補正
  flagsChangedを再送**してsessionの修飾stateを常にcaps OFFに戻す —
  大文字入力は発生しない。加えて**HID latch自体を毎押下後にreset**
  する (IOHIDSystem parameter connection) — keyboard LEDは一切点灯
  せず、OSとしてのCaps Lock機能は完全停止。Caps Lockはこのoverlayの
  専用key。押すたびにtoggle。`enable = false`でnativeに戻る
  (latch resetも停止)。
- **常に最前列 = 重なりをなくす (退避)**: shownの間、同monitorの
  ACTIVE workspaceに`overlayRetreat` flagが立ち、**全tile windowが
  それぞれのxのまま下端に沈む** — ZENと同じpublication-
  only override (サイズ完全保存・column model不変)。退避中は
  follow-mouse・方向focus・active border ringも待機 (zen-target parity)。覆うwindowが存在しない
  ため、どのwindowをactivateしても専用windowは覆えない。**最初の手動
  panで退避解除** (zen parity — 専用windowは表示維持、次のsummonで
  再arm)。zen保持中はzenがscreenを所有するためoverlayはhiddenに落ちる。
  **画面録画は不使用** (初版のScreenCaptureKit mirror方式は撤回 —
  stream再起動latencyで沈み込みが一瞬見え、録画indicatorが消えない
  ため。mirror/backstop/SCStreamは全廃)。userの移動・resizeは尊重される。
  退避のpublishはmonitorのlive slide coverを先に着地させてから行う
  (engineの他のpublicationと同じ規則。workspace切替中にCapsを押しても
  coverの下へ実frameを書かず、slideの駐機予約とsettleが先に走る)。
  この規則はtile windowの退避publishが対象で、overlay自身のcentered frame
  (`publishFrame`) だけはcoverの下で書かれる。
- **zen優先**: zen保持中はzenがscreenを所有するためoverlayはhidden
  に落ちる (Capsで再summon)。
- **focus hold**: summon直後、userが実際にclickするまでsummonが
  keyboard focusを所有し、daemon自身のfollow-mouse (pointer下の
  window再focus=app activate) は待機する — さもないとsummon liftと
  follow-mouseがactivation ping-pongを起こし、pointer下のwindow
  (kittyなど) が前面に跳ね出る (live report)。clickで_HOLD解除。
- **follow-mouse死角**: 専用windowのscreen areaは右パネルdockと同じ
  follow-mouse死角 — pointerがその上にあっても下のtilingをactivate
  しない。加えてsummon flight中 (launch→claim) はそのbundleの新規
  windowをtiling modelへ入れない (insert→extract往復の全tile layout
  flicker防止)。active borderのringも専用windowと重なるtileには描画され
  ない。
- **tiling除外・workspace model外 (window単位)**: overlayは専用windowを
  1つだけ管理し、そのwindowは**workspace modelの外**に置く (右パネルと
  同じ — idは`caps-overlay.json`に永続化され起動時にseed、tile済みなら
  即座にmodelから抜く)。pan・workspace切替のparkはworkspace配下にしか
  作用しない。app全体の管理は奪わない — 他のVivaldi windowは通常どおり
  tileされ、**右パネル (`panelApps`) も自由にdockできる** (独立)。
  windowの所属はshow/hide間で保持され、同じwindowを召喚し続ける。
- IPC: `caps-overlay:toggle`、`caps-overlay:status`。`[plugin.caps-overlay]` sectionは
  `reload-config`でlive反映 (bundle-identifierのtiling除外は新規window
  から、daemon再起動で完全)。
- Caps Lockはこのpluginが登録するchordである。`enabled = false`、またはpluginをinstall
  していなければ、Caps Lockは素のCaps Lockとして素通りし、`caps-overlay:toggle`は
  `disabled in config`を返す。

### zen mode

**作業対象を中央に置く**layout状態。workspaceごとの`zen`フラグで、対象windowを
中央揃え領域 (work area − outer gap、**panel予約なし**) の水平中央·幅
`[zen] width-fraction` (default 0.6)·全高にpinし、他のwindowをcorner駐機に退ける。
壁紙·bar·kitty色 (solid-black mode) には一切書き込まない — 直交する2軸として
独立管理される。

- **publication-only override**: `resolveTargetBoxes`のscreen box差し替え
  のみでcolumn modelは無傷 (maximizeと同じ仕組み)。退出はflagを消して
  relayoutするだけ — 通常publicationが元のcolumn boxを再計算し、windowは
  cornerから元のslotへglideする。復帰に失敗する経路がない
- **入口**: Option+Z、IPC `zen <toggle|on|off>` (`zen on`はfocused windowが
  対象。tiled windowのみ)。**zen中のmaximize chord (Option+F) はzen独自の
  最大化に流れる** — 中央対象がzen領域全幅に成長 (`zenMaximized`)、もう一度
  で設定幅に戻る。compositor全体の`maximized`はzen中は立たず、zen退出で
  通常layoutに戻る (過去のmaximizeは残らない)
- **side panel**: zen突入時に開いていれば一度閉じる。以後は既存のclick
  toggleのまま (右端stripのclickでのみ開く)。**中央揃えはdock予約を無視**
  するので対象boxはdock開閉で一切動かず、代わりにzen中のdockはz軸で
  **上に重なる**: 開いた直後と2秒reconcile tickごとに`kAXRaiseAction`
  (activationなし) でpanelを最前面に再assertする (`raisePanelAboveZen`)
- **選択導線 (overview hot zone)**: overviewのhover zoneは全状態で画面下中央
  (monitor下端8pt·中央600pt幅) — 従来のbottom-right cornerから移設
  (`overviewZoneTransition`、one-shot rearmは同じ規則)。Mission Control等の
  Dock process overlayが開いている間はzoneは無反応 (frontmostが
  `com.apple.dock`の間は抑制 — 下端のclickはoverlayの選択に属する)。overviewで選んだ
  windowがそのまま中央対象になる — browse元workspaceがzenの間、選択commitは
  `swapZenTarget(startIfAbsent: true)`に流れる (同一workspaceならswap、
  別workspaceなら選択先でzen開始)。zenでないbrowseは従来通り
- **外部選択の解釈 (Mission Control等)**: focus報告だけでは選択とみなさない。
  対象windowのclick、同appのmenu/popup、Dock/Mission Control、Cmd+Tab等で明示選択が確認された場合のみ、
  非active workspaceへ切替し、選択windowをfocusする。zen workspace上での選択は中央対象になる
  (`interpretExternalSelection`)。他appの遅延報告はこの許可に乗れず、hoverやlaunchが古い許可を失効させる。
- **focus gate**: follow-mouse無効·方向focusは対象にlock·engine発focusは
  対象へredirect (maximizeと同じ3 gate)。加えて対象のpage revealをskip。
  **active border (focused ring) も対象には描かない** (`shouldTrack`の
  `zenTarget` gateとquery着地時の再検証) — 中央表示自身が視覚的focusであり、
  ringは情報を持たない。zen退出でringは復帰する
- **pan退出**: zen中の最初のOption+wheel panはzenを切り、そのpublication
  でlayoutを復元して停止する (手動pan = 「columnsを取り戻す」意図)
- **永続化**: `WorkspaceSnapshot.zen` (state.json schema v7)。v6 fileは
  `zen = nil`で移行。stale idはhealed readで除去

## 表示までの遅延 (2026-08-22、open経路の掃除)

「overviewを開いてから内容が出揃うまでのもたつき」の内、構成を変えずに削れる分を削った
(動作・見た目は不変)。

- **desktop背景のdecodeをopenごとにやらない**: panelはcloseのたびに破棄され、
  旧実装は再openの最初の`draw`内で`NSImage(contentsOf:)`の同期disk読み込み+decodeを
  毎回やり直して最初の可視frameをブロックしていた。coordinatorがURL+mtime keyで
  decode結果を共有cacheし、open時にpanelを表示する前にprefetchする
  (wallpaper差し替えは次回openで反映という旧semanticsは維持)
- **capture列挙・frame変換をuserInitiated優先度で**: 旧実装はutility QoSのserial queueの
  中で`Task`を起ち上げていたため`SCShareableContent`列挙が優先度`.utility`を継承し、
  負荷下でthumbnailが出るまでが遅れた。列挙は1本だけ走らせ、走査中に到着したrefresh
  要求は1回の追いかけpassに統合する (overview open中のlayout publicationごとに
  列挙が積み重なるのを防ぐ)。`wanted` setはmain上でsnapshotしてからtaskへ渡す
  (backgroundからのlive property読みをやめてdata raceを除去)
- **frame到着を50ms tickまで待たない**: SCStreamのsample callbackがframeを格納した
  時点でmainへ再描画を促す (`onFrameArrival` → `noteCaptureFrame`)。旧実装は
  liveTimerの次の50ms tickを待つため、最初のthumbnail pop-inと動画のような動きが
  最大50ms遅れていた。needsDisplayはAppKitがcoalesceする
- **duration-0設定でもtransitionを1frame待たない**: `animate(to:)`はduration 0なら
  同期的にsettleする。旧実装はdisplay linkの最初のtickまで`progress = 0`
  (workspaceが画面サイズでstackした状態) のframeを1枚描いてから最終layoutへ飛ぶため、
  即時切替構成でも開閉時に一瞬flashが見えていた。`Animator`のduration-0即時適用と同じ規律
- **openはcapture起動から**: `open()`はpanel組み立ての前に`setOverview(open: true)`で
  SCShareableContent列挙・stream起動 (非同期) をkickし、panel組み立て・wallpaper prefetchと
  並走させる。あわせてclose中に`startCapture`が完了したraceで孤立したstreamが
  screen recording indicatorを掲げ続ける問題を、start完了時にcapture所有を再検査して止めることで修正した
- **macOS 26 title-bar control mirrorをwindowとして採用しない**: overview capture開始時、
  AppKitは各通常windowの左上に66×20ptの`AXDialog`を作り、そのchildをparent appから
  `com.apple.appkit.xpc.ThemeWidgetControlViewService`へ差し替える。このwindowはtitle-barの
  traffic-light controlを描くremote mirrorだが、`AXMinimizeButton`/`AXZoomButton`を持つため
  「dialog subroleでもmain controlsがあれば通常window」というTerminal互換heuristicに誤って
  合致し、元windowを132×40pxへ縮小した小さな四角がoverviewへ1つずつ追加されていた。
  `WindowCatalog.isThemeWidgetControlMirror`が作成時の厳密な66×20pt signature (±2pt)と、
  settle後のThemeWidget service childの両方を認識して`.unmanaged`にする。80×30等の一般的な
  小型dialogや通常サイズのdialogは除外しない。実機capture loopで4window×3回連続不出現を確認

## 表示までの遅延その2 (2026-08-24、panel再利用とprewarm)

2026-08-22の掃除の後もopenが体感100ms超で遅い問題の計測と修正。trace計測
(marker file有効化 + open経路の各段階のtimestamp) で分解すると、XPC列挙自体は
~25-30ms・panel組み立て~8ms・draw 2-8msと全部速いのに、**列挙結果をmainへ適用する
`DispatchQueue.main.async`が最初のdrawの後に80-160ms滞留**していた。原因は
「closeのたびにpanelを破棄し、openのたびに新規NSPanelを作る」構成: 全面積の
buffered panelを初めてcompositeさせるWindowServer側のsurface setupが最初のdrawの
直後にmainを塞ぎ、その背後の列挙適用・stream開始・描画をまとめて止めていた。

- **panelをcloseで破棄しない (再利用)**: `finishTransition`は`orderOut`だけ行い、
  panelとviewはdaemon寿命まで保持する。次回openは`setFrame`確認と`makeKey`だけを
  払い、新規panel作成時のfirst compositeが消える (実測: 列挙適用193ms→27ms)。
  代償としてmonitor 1枚あたり全面積のbacking (~30MB@Retina 1710×1110) が常駐するが、
  offscreen panelのbackingはWindowServerが圧迫時に回収でき、その場合は再検証
  ~40msで収まる (100秒間放置後のopenでも67ms)。古い「panelはclose毎に破棄」という
  仕様は設計意図ではなく挙動の記述だったため廃止。互いのdrag状態のリークを防ぐため
  close時に`resetTransientState` (drag対象・gesture原点のクリア) を行う
- **起動時prewarm**: daemon開始0.1秒後にpanelをalpha 0・`ignoresMouseEvents`で
  1frameだけ実際にpresentしてからorderOutする (`prewarm()`)。同一runloop turn内の
  orderFront→orderOutではframeがpresentされずsetup費用がuserの最初のopenに
  先送りされるため、`displayIfNeeded` + 50ms待ちで確実にcompositeさせる。
  これでdaemon起動後最初のopenの列挙適用も123-135ms→59msに収まる。prewarmは
  wallpaper decode cacheのwarm-upも兼ねる
- **active workspace優先のstream開始**: SCStreamの`startCapture`はScreenCaptureKit内部で
  ~18ms間隔に直列化され、window数が多いと最後のthumbnailが数百ms遅れる。
  `refreshCaptureWanted`が「各monitorのactive workspaceのwindow順」を
  `capture.startOrder`へ渡し、stream作成をその順で行う。見ているcard (focused workspace)
  から埋まり、体感の「出揃い」が早くなる

結果 (4 window・実測): panel可視 ~15-20ms、capture列挙適用 27ms (初回59ms)・
最初のthumbnail ~60-90ms・最後のthumbnail ~120-155ms。panel (背景・枠・placeholder) は
100ms予算内で出る。SCStream起動の直列化自体はOS内部のため、それ以上は
常時stream保持 (=privacy indicator常時点灯) しかなく、設計上不採用。

## workspace切替の追従性と詰まり (2026-08-25、snapshot proxyの回帰修正)

proxy animation導入 (snapshotで全windowを一斉glideさせる方式) で、overview panelの
掃除で得た知見がproxyに適用されておらず、切替のたびにlag・ちらつき・入力詰まりが
出ていた。すべて修正 (見た目・操作は不変):

- **proxy panelを切替ごとに新規作らない**: 新規全面積NSPanelの最初のcompositeは
  WindowServer surface setupでmainを80-160ms塞ぐ (2026-08-24の節と同原因)。
  monitorごとにpanelを保持して再利用し、起動時・画面接続時に不可視prewarmを1回だけ
  行う。カバーpanelの層も使い回し、layerだけ差し替える
- **wallpaper decodeを切替のcritical pathから外す**: 旧実装はproxy構築時にmain上で
  同期disk読み込み+decodeをしていた。URL+mtime keyのcacheに載せ、decode自体は
  capture task内 (非同期) で実行。差し替えは次回切替から反映 — overview背景と同じ規律
- **window captureを並列化**: 旧実装は`captureImage`を直列awaitしており、window数×
  数十msだけproxyの提示が遅れていた (「切替がもたつく」の直接原因)。
  `withThrowingTaskGroup`で一斉取得する
- **連続workspace切替で入力を落とさない**: 旧実装はproxy実行中の`switchWorkspace`を
  guardで黙って握り潰していた (rapid chordで最初の1回しか効かない)。
  実行中なら`finishNow()`で即着地 (layer targetは最終frameなので1frameで消える) してから
  新しい切替を実行。着地settleが空workspaceをpruneしてindexを詰めるため、
  切替先はindexでなくworkspace IDで再選択する (pruneで消えた空workspaceも
  Hyprland `workspace N`規則で再生成され、キーが1個も消えない)。
  `pan`がproxyと競合した場合も同じ着地規則 (edge-cross直後の連続scrollが
  新workspace内の続きとして流れる)
- **proxy実行中もevent gateが効く**: proxyはAX animatorを動かさないため
  `animator.hasActiveAnimations` gateをすり抜けて、reconcile・launch probe・drag解釈・
  follow-mouse・drag previewがカバー下でreal windowを書き換え、切替後のworkspaceが
  乱れていた。`Engine.slideInFlight` (animator OR proxy) に統一して全gateを修正。
  逆にpublication completion (`completeProxyWorkspaceSlide`) はAX animation実行中は
  settleを次のpublication completionへ譲る (下に割り込まない。`animationDidComplete`
  と同じ契約)
- **ActiveBorderのringをproxy中は隠す**: ring panelとカバーpanelが同levelのため、
  proxy中にringだけ実windowなしで滑走する四角が見えていた。proxy中はhideして
  高速追従pollも`slideInFlight`を見る

検証: Nix build + `--self-test` (model/engine/platform全部green)。切替echo・rapid chordの
実機挙動は手動確認・runtime testで検証する (上記はすべてコード経路の修正で、
操作・見た目のsemanticsは不変)。

## Cmd+Wで別workspaceのwindowが閉じられる (2026-08-26、kittyのfocused-window書き込み黙殺)

症状: kittyのwindowが複数workspaceに分散しているとき、あるworkspaceでCmd+Wを押すと
**表示中ではない別workspaceの駐機window**が閉じられる。キー入力は正しいwindowへ
届いているように見えるため、原因が掴みにくい。

実測による機構 (再現手順: kitty 2 windowを別workspaceに置き、`workspace`切替直後に
`kitty @ ls`の`is_focused`とAXFocusedWindow frameを観測。修正前は全サンプルで再現):

1. daemonのfocus書き込みは`kAXFocusedWindowAttribute`のsetのみ。kitty (GLFW系) は
   この書き込みを**AX errorなしに黙殺**する (実測: err=0なのにkey window不変)。
2. よってworkspace切替後もkittyのkey windowは切替前のwindowのまま=
   **旧workspace側で駐機中のwindow**。echo通知も来ないのでFocusArbiterの再assertも
   発火しない (intentは3秒で期限切れ、engine側は正しいfocusを信じたまま)。
3. Cmd+Wの`performClose:`はappのkey windowへ飛ぶため、表示外の駐機windowが閉じる。

修正 (`FocusController.focus`): 書き込み前に`kAXRaiseAction`を1回だけ実行する。
実測ではraise後に続けるとなぜか書き込みが効くようになる (raise単体でもkeyは移る)。
raiseは`FocusArbiter.raiseEligible` (純粋決定、self-testあり) で**active workspaceの
windowのみ**に制限する — 駐機windowをraiseすると1pxのclamp sliverが可視columnの
上に出る (raiseOrder契約が禁じるpeeking bug)。

検証: 修正版binaryで切替3ラウンド×2workspace+高速連続切替8往復×2、すべて
`kittyKey == そのworkspaceの可視window` (修正前は旧keyのまま全サンプルRED)。
nix build checkPhase (`--self-test`) green。

同じ調査で見つかった同族の問題2件 (2026-08-26):

- **駐機zone判定が実測frameを拒否していた** (`Parker.cornerDistance`): ガードは
  `y >= bottom-2`だったが、WindowServerの縦clampで駐機windowの実frameは
  topが bottom-28 に着地する (実測: 要求y=bottom-1→着地y=bottom-28)。そのため
  実frameを渡す全呼び出し元 (crash時再構築の駐機window取り込み、park書き込みechoの
  第二防御線、corner dropの復帰) が黙って死んでいた。zoneの縦許容を
  `Parker.parkZoneBottomTolerance` (30pt) に拡大。横ガード (≤2pt peek) は不変
  なので通常の画面内windowは入らない。実測frameの認識と非駐機の否認をself-testに追加。
- **非follow moveがkey windowを駐機側に残していた** (`moveNodeToWorkspace`): 移動した
  windowはfocusされたまま駐機するが、kittyはkey windowを持ち続けるため、可視workspaceを
  見ながらCmd+Wで駐機windowが閉じられる (上記と同じ症状の別経路、実測再現)。
  非follow move後に `focusWorkspaceAnchor` で残った可視windowへfocusを返す
  (`removeWindow`がsource workspaceのfocusを再anchor済みなので選択は自明)。
  実測: 修正後 kittyKey=可視window、`--follow` は従来どおり切替+追従。

## ワークスペース切替の変な拡大縮小と再レンダリング (2026-08-27、駐機サイズのscan stale)

症状: 切替のたびにwindowが一瞬拡大/縮小 (クロップ) されて見え、coverが消えた瞬間に
内容がジャンプする。CGWindowList高頻度サンプリング (cover panel可視区間 bracket +
各windowのframe遷移) で実測して特定:

- **駐機frameがscan staleなサイズを使っていた**: `parkFrame`はcatalog recordの
  frameをsize源にしていたが、record.frameは**2秒reconcile scanでしか更新されない**
  (AXObserverのmoved/resizedはframeを更新しない)。scanが「すでに古いサイズで駐機中」
  のwindowを観測すると駐機targetはその古いサイズのまま自己維持し、着地のたびに
  リサイズが往復する (実測: dock予約込みslot 1737 ↔ 駐機 2544 が毎往復。Vivaldi=
  Chromiumはサイズ適用がpositionより20〜60ms遅れるため中間stretchも発生)。
  修正: `parkFrame`は`lastApplied`(engine自身の最終書込、enqueue時に同期更新)
  を優先する。pane往復リサイズと再layoutが消える
- **slide proxyのsnapshotがクロップされていた**: incoming windowのsnapshotは
  **駐機中の実サイズ** (上記のstaleサイズ) でcaptureされるが、layer `from`/`to`は
  slotサイズだったため `resizeAspectFill` + `masksToBounds` で中央クロップ —
  約1/3横が切れた絵でslideし、cover消滅時に本物へジャンプ (「変な拡大縮小」の本体)。
  修正: entryの`from`はwindowの現サイズ (lastApplied優先) でstageし、layerが
  targetサイズへ補間 — 実windowがcover裏で行うのと同じresizeをslideも描く。
  サイズが一致するwindow (通常時) は挙動不変

検証: `--self-test`にparkサイズのregression testを追加 (scan-stale recordを撒いて
`park`がengine書込サイズを保持することを検査)。実機はCGWindowListモニタで
`<SIZE-CHANGE>`が切替時に出なくなることで確認できる。

## メモリ内訳と壁紙decodeの統合 (2026-08-28)

vmmap/heapで稼働中のdaemon (footprint ~100MB) を分解した結果、増減できる
大きな塊は2つで、片方は既知の設計代償・もう片方を修正した:

- **panel backing (IOSurface ~59MB)**: overview全面panel + slide proxy・
  ActiveBorderの画面追従panel群の`CA Whippet Drawable`。2026-08-24のpanel再利用の
  既知の代償 (圧迫時にWindowServerが回収、再検証~40ms)。変更なし
- **壁紙decode (~59MB)**: profile生成の5K (5120x2880) 黒壁紙を、slide proxyの
  prewarm cacheとoverviewのdesktop background cacheが**同一fileを別々にフルdecode**
  して保持していた (両方warmだと~118MB)

後者を`WallpaperCache.swift`に統合。両消費者はモニタへのscale-to-fillしか
しないため、decodeを**モニタ最長辺 (物理解像度) を上限**とするImageIOの
downsample-at-decode (壁紙pickerのthumbnailと同一手法。フル解像度bitmapは
割り当てない) に変え、キーはURL+mtimeのまま (壁紙変更は次回利用で反映 —
従来semantics)。boundはentryと共に保持し拡大要求時のみ再decode (大きい外部
モニタ接続で1回だけやり直し、縮小要求は既存decodeを再利用)。slide proxyと
overviewは`engine.wallpaperCache`で共用し、decode失敗はnilごとcache
(壊れたfileを毎draw再読みしない — 従来どおり)。

効果 (2560x1664 1枚の実測環境): 壁紙由来のimage memoryが最大~118MB →
~17MB×1枚。検証: `--self-test`にbound計算・hit/re-decode契約 (同一keyは
hit、縮小boundはhit、拡大boundとmtime変化は再decode)・実decodeの上限
(4000x2000 → 512x256、bound内はupscaleなし) を追加。

## 自動タイリングの信頼性 (実測で確認した修正込み)

構造面の規律 (Hyprland plugin 33b384a相当。個々の症状を直すのではなく、
問題が起きにくい経路に載せる):

- **全ての構造変更は純粋計画関数経由**: 通常表示drag・overview drop・新規window取り込みは
すべて`Model.planMove`/`planInsertion`(dropArea付き)が新しいstateを作り、Engineはそれを
採用するだけ (2026-08-21: 新規appの最初のwindowも`NSWorkspace`起動watchでcreated通知を
確実に拾う)。background reconcileは明示的な新規配置から分離され、取りこぼした
memberのみを追加する。既存columns・viewport・focusを再構築したり、後から動いたpointerへ
配置したりしない。無効なdrop点はplanがnilを返し、model無変更のままrelayoutが旧スロットへ戻す
(pluginの`movedTarget`と同じ契約)
- **挿入判定はX字分割 (対角線compass)**: 対象paneを2本の対角線で4つの三角形に分け、
pointerがいる三角形の向きへ配置する — 左右三角でcolumn分割 (前/後)、上下三角で同column内
stack (上/下)。判定`min(left,right) <= min(top,bottom)`の境界線が対角線そのもの
(i3/dwindle系dropのcompassと同一。対角線上のtieは水平、pane中心はwide paneなら左分割)。
33b384aは一時「縦横比でflipする」との理由でpane幅25%のside-zone+中央stackingに変えたが、
2026-08-22にX字方式へ戻した (pluginと同時に。parity維持)。判定点はマウス座標
(`dropJudgingPoint`。pluginはwindow中心判定だが、macOSのtitle-bar dragではpointerが
window内に常にあるため手の位置そのものが直感的)。workArea内のgapへのdropは
最近接paneへsnapし、area外は無効(nil)
- **relayoutは出版前にmodelを自己治癒する**: 毎回`Model.reconcile`で実window集合と突き
合わせ、消滅済みidを落としてからpublishする (pluginの`recalculate`規律)。
destroy通知取りこばしの被害が2秒timer待ちではなく1 publicationに収束する
- **overview dropはplanを検証してから採用**: nil planは何も変更せずdropを却下する
(pluginの`movePreview`検証+`movedTarget`確定と同じ2段構え)。非active workspace cardへの
dropは採用後に駐機し、宙に浮くwindowを残さない
- **page選択はHyprlandと同じ規則**: viewportは常に表示column数分のpage境界に位置する
  (`pageViewport` = floor(column/visible) * visible * columnWidth)。新規windowが新columnを
  作ったらそのpageへ移動し(newTarget規則)、focus変更はfocus先のpageを選択し(recalculate
  規則)、windowを閉じてもviewportは保持される(removeTarget規則)。pixel単位のrevealは
  column端を半分切り出してclamp覗きを露出させるため使わない
- **stable brokerがprofile上のdaemonを起動する**: broker appの署名をdaemon buildから
  分離し、更新時の`prepare-restart`で旧daemonとbrokerを正常終了する。
  launchdが新generationのbrokerを起動し、profile symlinkから新buildをspawnするため、
  process探索や独自restart pollingは不要

## daemon再起動での状態維持 (state persistence)

rebuildのたびにstable brokerはdaemonを新buildへ切り替える。以前はこの再起動でmodelが
すべて失われていた — SIGTERMのgrid復帰が全workspaceのwindowを画面に展開し、
新daemonは画面上の配置からcolumnを再構築するため、workspace所属・column順・
viewport・floating frame・focusが毎回リセットされていた (「buildすると画面の状態管理
がリセットされる」問題)。

AeroSpaceと同じく「daemonの状態はwindow側ではなく自分のmodelが単一の真実」とする方針で、
そのmodelを再起動を跨いで保存する:

- **model全体を`state.json`へsnapshotする** (`StatePersistence.swift`):
  monitorごとのworkspace一覧 (ID・column構造・viewport・focused・page group) と
  floating windowのdisposition (`naturallyFloating` / `userFloating` /
  `writeFailureFloating`)・保存frame・最終適用frame・focus。v5ではcolumn membershipを
  tiled placementそのもの、workspace内の`FloatingPlacement`をfloating placementそのもの
  とし、独立したassignment side tableを持たない。保存のタイミングは
  publicationのsettle完了後と2秒reconcileのたび (atomicなtmp+rename書込み)
- **windowのkeyはCGWindowID**: WindowServerがwindowの生存期間中一意に振るIDで、
  daemonの再起動を跨いで不変。復元時に生きていないidは`liveFiltered`が列・所属・
  focusからすべて掃き、採用pass (fullReconcile) がdaemon停止中に開いたwindowを
  通常どおり現workspaceへ採用する
- **generation置換と恒久停止を分ける**: 更新時はlaunchd agentを
  bootoutする前に`prepare-restart`を送り、旧daemonとbrokerを正常終了させる。
  `KeepAlive.SuccessfulExit = false`なので再起動raceはない。通常のSIGTERM/SIGHUPは
  state保存後に全windowを作業領域へ戻すため、service無効化も安全に収束する
- **snapshotが何も一致しないときは従来の画面再構築にfallback**: crash直後や別
  login sessionではCGWindowIDが変わるため、`rebuildFromWindows`が旧来どおり駐機
  window込みのgrid復帰を兼ねる
- 起動時のflock取得は最大2秒retryする: 交代直後の新daemonが旧daemonのlock解放を
  待ち、旧processとのraceでsuccessorが終了してlaunchdの再起動待ちになるのを防ぐ

## 外部ディスプレイへの配置

両方の画面が通常desktopを表示していれば、native Space IDが異なっても通常ドラッグとoverview dropで画面間を移動できる。floatingはfloatingのまま移動する。新規windowはアプリの旧windowの画面ではなく、ポインターがある画面へ配置する。title取得やslideで遅れても選択した画面を保持する。

非表示native Space・切断中のcontext・画面情報が未確定の状態への転送はしない。バックグラウンドのreconcileはポインターに追従せず、元の所有権を保つ。`SelfTestDisplayTransfer.swift`は双方向の配置と保護条件をfixtureで検証する。実際のAX移動・focusの確認は別途必要であり、画面設定や解像度は自動変更しない。

外部ディスプレイの切断時、退場したcontextの空でないワークスペースは生存画面へ接木 (graft) され、そのまま使える。key windowが退場側にあれば生存側は元のactiveワークスペースへ切り替わり、なければグラフトは非activeとして駐機される (`retiredDisplayWindowsParkOnSurvivor` / `retiredWorkspacesRemainUsableOnSurvivor`)。最小化中のwindowはDock状態のまま。再接続はグラフトを回収 (reclaim) し、元のworkspace id・構造・floating配置を復元する。displayがidやジオメトリを変えて存続する場合は休眠アーカイブで復元する。

### グローバルコマンドのポインタールーティング

ワークスペース切替 (Option+←/→・英数 s/d)・pan (Option+wheel・英数 a/f) は、ポインターがあるディスプレイを操作対象に解決する (`Engine.inputMonitorID`)。follow-mouseはポインターが空デスクトップや管理外surfaceを通過する間は前回のfocusを保持するため、focus基準の旧実装では外部モニター上の操作が内蔵画面に飛んでいた。ポインターが管理外・suspended画面にあるときはfocus、それも無ければ1番モニターへフォールバックする。このroutingはディスプレイの選択のみで、native Space帰属の根拠にはしない。

方向focus・move・move-node-to-workspace・maximizeも、コマンド解釈前にfocusをポインター画面のworkspace anchorへengine内でのみ再同期する (`alignInputFocusToPointer`。AX書込なし)。closeだけは例外で、破壊的操作のため実際のキーウィンドウ (focus) に対して動く。`SelfTestDisplayRouting.swift`が両画面の分離を検証する。

### 列数 (Cmd+Option+2/3/4) のディスプレイ単位化 (2026-10-23追伸)

`columns` chordはポインターのあるディスプレイのみに適用され、他方のlayoutを変えない (`Engine.visibleColumnsByDisplay` override、無設定ならconfig既定値)。overrideはディスプレイ (`DisplayIdentity`) をkeyとする。keyはmacOSが返すdisplay UUIDで、UUIDを返さないディスプレイだけ`runtime:<MonitorId>`に落ちる。display UUIDを持つディスプレイは、解像度変更や再接続でruntime idが振り直されても同じ設定を引き継ぐ。`runtime:` keyのディスプレイはidが変わると一致せず、entryを引き継がない。IPCは`columns <N|next|prev> [--monitor DISPLAY_ID]`。密度は表示中contextとともにsnapshot (schema v10のoptional拡張) へ保存・復元され、rebuild後も各画面の設定が戻る。休眠contextの密度はsnapshotの`DisplayIdentity` keyのtableから復元され、restore時に表示中のディスプレイは自身のcontext recordから受け取る。切断中のdaemon再起動を跨いで不在だったディスプレイも、復帰時にはsnapshotの`DisplayIdentity` keyのtableから列数と保存幅を取り戻す。

## windowを開いた/閉じた瞬間のちらつき (5つの修正)

Hyprlandはcompositorが全geometryを持ち、appは自分のwindowを動かせない。macOSは
appもwindowを動かす (出現animation、menu操作) ため、それとの競合を扱う:

- **windowを閉じた直後のreflow遅延もprobe-firstで解消 (実測2026-08-21: close→reflow
  552ms→27ms)**: 旧実装のdestroy確認は「flat 0.5秒の寛限期→全app走査 (`catalog.refresh`、
  main threadで数十ms)」で、閉じたwindowは消えたのに残ったwindowの拡張が半秒以上
  待たされる「閉じるときのもたつき」の原因だった。AXのdestroy通知はwindow serverが
  windowを落とすより早く届く (実測: 通知時点でserverに残存、50ms以内に消滅) ため、
  通知時点から累積10/30/70/150/310msの計6回、単一windowのCGWindowList生存probe
  (~1ms、AX IPCなし、専用queue) で検証する。通常の50ms以内の消滅は56ms probeで
  確定し、reflowとAX着地に25msとscheduler slackを残す。ladder総計は旧寛限期の0.5秒を超えず、
  最後まで生きていればdestroy+recreateのmorphとして通知を破棄する (旧挙動と同じ)。
  確認後の除去も全走査ではなく`catalog.forget`の単一record削除で済ませる
- **採用はcreated通知elementをobserver thread上で単一分類器`WindowCatalog.classifyCreated`
  で分類、書き込み前のAX読み取りは2回だけ (appear-then-place解消。
  実測2026-08-21: 配置遅延165-439ms→15-30ms)**:
  旧実装は (1) created通知を固定0.15秒待ち、 (2) main threadでCGWindowList全体copy+
  app内全AX window走査で再分類し、 (3) 書き込み前にrole/subrole/frame×2/ボタンprobe×2/
  owner/titleの最大8回のcross-process読み取りをしていた。window生成直後のappはbusyで
  1読み取り≈20msかかるため、通知→書き込みが165ms (通知が未達の場合はreconcile待ちの
  439ms) — その間にappは自分の (中央寄せ) frameをcompositeし、「一度表示されてから移動」
  する2段階が見えていた。現在は全採用経路 (created通知・launch後sweep・reconcile単独採用)
  が同じ単一分類器と同じengine入口 (`windowCreated`→`adoptCreatedWindow`) を通り、
  分類policyと採用の保証 (focus承認・0.6秒再assert・slide保留) が経路間でdivergeしない。
  分類は標準subrole (`AXStandardWindow`) ならAX読み取り2回 (role+subrole) でtiled確定、
  recordのframeとowner名は単一windowのwindow-server query (~1ms、AX IPCなし) から取得して
  placeholderが存在せず、titleだけ配置書き込み後に遅延読み取りする (`NewWindowDraft`)。
  要素がまだ応答しない (subrole未回答・frame 0×0) 場合は**同一element**をwarm-up ladder
  (20/40/50ms間隔、probe queue上) で再分類し、ready観測間隔を50ms以下に保つ。
  尽きたらidだけengineへ渡して1回のfull scan
  fallback、最終backstopは2秒reconcile。採用時、新規window自身はanimationに入れず目標
  frameを即時publishする (`relayoutSnapSplit`) — animation設定時も隣接windowのreflowだけが
  動き、新規windowは最初から自分のslotに出現する。ユーザー操作のdrop (drag・overview) は
  従来どおりslideする
- **新規windowの移動は1秒間drag解釈しない** (`DragGate`): menu clickでwindowを開くと
  button押下中にappの出現animationがmoved通知を出し、「button押下中の移動=drag」の
  heuristicが真新しいwindowをdragと誤認、menu位置のpointerで`planMove`が再実行されて
  layout全体が2回組み替わっていた (画面がちらついてwindowが色んな方向に動く主因)
- **挿入reflowはanimation有効時は必ずanimateする**: `animated:false`のAX書き込みは
  1枚ずつ数ms差で届き、隣接windowが段階的にsnapしてちらつく。Hyprlandのcompositor
  animationと同じ位置づけで、常にduration分補間する。`duration-ms = 0` (default、
  AeroSpace方式) では即時適用が設定の意向であり、staggerはanimationを隠す動きが
  存在しないだけの同型現象になる
- **採用0.6秒後に目標frameを再assert**: appの出現animationが配置後に自分の
  (中央寄せ) frameを上書きする綱引きに勝つ。2秒reconcileのdrift-healも2秒未満の
  新規windowを除外し、animation中の全window即時snapを避ける

- **drop解釈はbutton releaseのpollで発火する**: title bar dragの最後の移動通知は
  button押下中に届くため、release後の通知待ちではdropを取りこぼす
  (実測: windowが置き去りになりlayoutが更新されない)。armed windowを40ms
  pollし、release時に`Model.planMove` (workAreaをdropAreaとする単一の移動plan) で再挿入する
- **dragは同時に1 windowだけarmする** (`mayArmDrag`): macOSはbutton 1回で1 windowしか
  動かさない。drag中の別windowの移動は (a) previewの隣接fill書込みのechoが
  0.35秒echo窓を遅れて抜けたもの、または (b) macOSタブ結合windowがleaderに
  +10px固定offsetで追従するもの (実測: kitty 2windowがlockstepで同時arm、両方liftされて
  2つのdrop previewが競合し「青い予測枠が壊れる」状態)。armed window自身のeventは
  通し続け (preview tick継続)、追従側はframe cacheの更新だけ行う
- **枠リサイズの検出は通知種別ではなく観測sizeで分類する** (`isResizeObservation`):
  macOSはoriginが動くresize (左/上edge、4cornerのうち3つ) では`AXMoved`を`AXResized`より
  先に届けるため、通知種別でgestureを分類すると最初のmoved通知がtitle-bar dragと誤認され、
  live previewがwindowをmodelからliftしたままrelease時のresize解釈がassignmentを見失い、
  layoutが壊れたまま取り残される (報告: 「macのウィンドウの枠の制御検出」bug)。
  Hyprlandはpress時のbind (`MBIND_RESIZE`/`MBIND_MOVE`) でgesture種別を把握するため、
  macOS側では観測frameのsize変化 (≥0.5px — 2×displayの最小可視step) がその等価情報。
  逆に純moveで`AXResized`を吐くappでも誤armしない。自前書込みの通知がecho除去で
  飲まれてcache frameが古い場合に備え、最後に適用したtargetのsizeと一致する変化は
  move扱いする。armed dragが途中でresizeに再分類された場合はdrag開始時snapshotで
  liftを復元する — Hyprlandの`beginGroupedResize`は常に無傷のmodelから始まり、
  resize解釈にwindowのassignmentが必要なため。拒否されたresizeはpage選択を変えない
  (pluginの`discardNewInvalidGroup`と同じ復元)
- **枠リサイズの各辺は独立に自分の境界を動かす** (`applyUserResize`の軸分離、Hyprland grouped resize parity):
  水平辺はcolumn split (または後述のdock境界) へ、垂直辺はrow splitへ、それぞれ独立して反映され、
  動かせない辺 (画面端・隣接なし) はその軸だけスキップされる。かつては4辺のdeltaから最大の1辺だけを
  選んでおり、 (a) corner掴みで「負けた」軸が捨てられて何も起きない、 (b) ほぼ水平なdragでも僅かな
  縦ブレで解釈edgeが反転して境界が動かない — 同じ掴み方がドラッグ方向で挙動が変わる状態があった
  (「掴む場所によって挙動が変わる」報告)。macOSはcornerから両軸gestureを開始するため、
  両辺が動いた場合は両境界が同時に動く
- **枠リサイズ中も隣接windowはreal timeに追従する** (`resizePreview` → `applyUserResize(live:)`、
  Hyprland grouped-resize parity): かつてはresize中に隣接windowが影響を受けず、
  releaseで初めて再renderされていた (独立にresizeが適用されてから確定 — 利用実感として
  「リサイズ中に隣接windowが変わるべき」)。現在はarm時にgesture開始前のworkspace状態
  (tiled) または保存dock幅 (panel) をsnapshotし、毎tick (40ms throttle、drag previewと同じ)
  そのoriginを復元してから現在の観測frameで境界deltaを再適用し、**リサイズ中のwindow
  自体を除く**隣接windowだけをviewport固定で再配置する (手が持っているwindowは書かない —
  dragPreviewと同規則。`beginGroupedResize`も常に無傷のmodelから開始する)。
  panel windowの左枠dragは同じtickで予約幅を観測幅へ動かし、tilingを手の下で追従させる
  (`previewPanelUserResize`。panel window自体への書込みはreleaseの再接着1回のみ)。
  逆側からも同じtickが働く: 最右columnの右枠dragは予約幅を境界deltaへ動かし (`previewPanelBoundaryResize`)、
  dock windowを移動する境界へlive再接着する — 手が持っているのはtiled windowなのでdockのframeはengineが持つ。
  どちらの側から掴んでも境界は1本のsplitterとして動く (旧実装はタイリング側から掴んでも何も起きなかった —
  右側に隣接columnが存在しないため境界解釈が即snap-backし、1列workspaceではpage group自体がなかった)。
  release解釈はoriginを復元してから最終frameを一度で解釈するため、
  live preview導入前のrelease意味論と完全に一致する (previewがmodelを汚すことはない)
- **drag中のpreviewはlift後も毎tick更新し、着地pageを予測して描く**: 旧実装は
  lift後のwindowが`assignments`から消える (columns派生) ため`dragPreview`が
  2tick目以降最初のguardでreturnし、indicatorが初期slotに凍結していた
  (実測trace: 135回のpreview tickに対しindicator更新8回。81ad78fがstored table
  時代に直した凍結がdeclarative化で再発)。現在はdrag開始時のworkspaceを
  callerが明示的に渡す。さらに着地slotが現在page外になるdrop (右三角への新column
  挿入など) は、release時のrelayoutがpage revealすることを見越したviewport
  (`projectedDropViewport`、`selectFocusedPage`のoff-page規則の純粋投影) で描く —
  旧実装はdrag開始時viewportのまま画面外 (実測: 1710px画面でx=1715) に描いて
  preivewが全く見えなかった
- **外部移動はapplierの書込みcacheを失効させる**: 「前回書込みと同一目標なら
  書き込みskip」の最適化が、用户drag後の復帰を握り潰すことがある
  (実測: `columns 2`でも迷子windowが戻らない)。非echo移動・リサイズで必ず失効させる。
  書込みのretry ladderを使い切った (断念した) windowも同じ失効の対象である。
  拒否されたtargetは着地していないため、cacheの最後に受理されたframeは窓の位置の
  証拠にならない。失効しないと、断念後のrelayoutが同一targetを重複判定で飛ばし、
  窓はappが戻したframeに残る (実測: 再出版で書込み0回)。次の出版は1度だけ書き、
  成功すればcacheを再記録するので、以後の同一targetの出版はskipされる。この失効は
  断念したstrikeがまだそのlaneの最新である場合に限る (2026-11-25追加)。ticketの
  確認と失効は同じlockで行い、間に新しい公開が入った場合はその公開のcacheを残す
- **retryは受理済みのsizeを再送しない** (2026-11-25追加): ladderのstrikeはsizeを
  書いてからpositionを書き、positionだけが拒否されると次のstrikeへ進む。cacheが
  持つ前回受理frameは古いままなので、従来は同じsizeを毎回送っていた (実測:
  位置だけ拒否される窓の3 ladder降格episodeでposition 30回に対しsize 30回、
  うち27回が再送)。現在はsizeの受理をitemが同じladderへ持ち越す (同episodeは
  size 3回・position 30回)。verify laneのforceSizeはこのskipより優先する
  (AXがsuccessを返してもappが適用しなかったsizeはprobeのmismatchが書き直す)。
  新しい出版は空のflagで始まる
- **2秒reconcileは所有権とpublicationを別々にhealする**: 所有者のないtiled/floating
  windowを回収する。`userFloating`/`writeFailureFloating`も管理対象で、意図的除外とは区別する。
  可視目標からの漂移に加え、非active workspaceやpage外のwindowが画面へ逃げたら駐機へ戻す。
  workspace選択とfloating保存frameは保持し、正常なclamp済み駐機は書き直さない。
- **workspace modelがruntime placementのowner** (2026-08-20追加、2026-08-21改訂):
  以前の独立`assignments`表は、盲目passでcolumnsだけが空になると孤立idを保持し、再採用を
  永久に妨げた。現在はtiled locationをcolumns、floating locationを`workspace.floating`
  から導出するため、表同士のdriftと専用orphan-healを構造的に削除した。pinnedだけは
  workspace外のtyped `PinnedPlacement`が所有する
- **floating除去もremoveWindowに集約する**: destroy通知を逸したfloating windowが
  `workspace.floating`に残る幽霊を防ぐため、tiled columns・floating frame・pinned
  membershipを同じ除去経路で掃除する。多数派盲目guardも導出した全membershipを数える
- **SIGTERM復帰はAX queueをflushしてからexitする**: 非同期drainとexit(0)の
  競合で復帰配置が失われることがある

画面ロック・FUS中はAXが盲目化するため、過半数一括消失は盲目とみなして
model破壊を禁止する(majority-blindness guard)。かつては連続3 pass (約6秒) で
証拠を信頼して除去に降っていたため、MacBookのlidを閉めて開いた直後の
login window滞在 (指紋認証でも6秒を超える) だけでmodel全体が解体され、
追従する`persistState`が空のmodelをstate.jsonへ上書きし、再login後の採用が
全workspaceを1つの再構成gridへ平らげていた (「再loginするとタイリングが
戻らない」問題)。現在は`SessionSight` (`CGSSessionScreenIsLocked`・
`kCGSSessionOnConsoleKey`) がsession不可を真理として握り、盲目中は (1) 消失
(過半数一括に限らず1件でも — 単独window model・部分的消失は過半数閾値の
保護外だった) を何pass経ても実closeとみなさない (`Engine.blindnessVerdict` —
streakは盲目前の値を保持し、unlock後の可視passで解消)、(2) `healModel`がcatalog不在idを
stripしない (lid覚醒の画面再構成がlock中に`relayoutAll`を直接呼んでも
active workspaceが解体されない)、(3) AX書込timeoutを書込失敗demotionに
勘定しない。unlock後はmodelが無傷のまま残るため再構成不要で、drift-healが
macOS側の移動だけを元に戻す。

画面listの再構築 (`screensChanged` → `WorkspaceStore.rebuild`) もlid開閉と同じ
盲点だった (2026-08-28修正)。AppKitは再構成の途中経過として空のscreen listを
通知することがあり、それを鵜呑みにすると全monitorのworkspaceが破棄されて
次の`persistState`が空snapshotを書き込んでいた。また覚醒時にCoreGraphicsが
同じpanelに新display idを振ると、orphan mergeが新規seedの空workspace 1を先頭に
置いてid重複を生み、`active`がその空workspaceを指したままだった — 全windowが
不可視workspaceの背後にparkされたまま戻らない。現在は (1) 空listは過渡状態と
みなしてrebuild全体をno-opにする (確定したGUI sessionに画面0枚は存在しない)、
(2) seed済みprimaryはorphan listを継承し (前置きではなく)、生存primaryは自分の
active選択をsort後のindexへ再mapし、id重複は未使用idへ振り替え、listは常に
sort済みを維持する。衝突したworkspaceもcolumn・floating frame・focus・zenなどの
状態ごと保持する (first-winsで捨てると、切断した画面のwindow所属が失われる)。

持続化も同じ盲点を抱えていた (2026-08-28修正)。`snapshotForPersistence`は
`catalog.records`の存在でfloating配置とlastAppliedを圧縮するため、lock中の
`persistState`は劣化snapshotを最後の良いsnapshotの上に書いていた — 現在は盲目中
(`persistState`・`persistStateNow`・`prepareHandover`) 書込み自体をskipする
(滞在中はmodelが変わらないため損失なし)。またlock中のdaemon再起動は
`restore(from:)`が盲目catalogでlive filterして失敗し、`rebuildFromWindows`が空
modelを最初のtickで永続化していた — 現在は純粋決定核`Engine.restorePlan`が
盲目restoreはsnapshotを無filterでinstallし (sightedはrecordでveto)、
dispositionのrecord反映はsighted/blind問わず`pendingTilingModeRestores`経由で
reconcile body先頭 (adoption前) に集約する (recordが無くても既定のtiledへ
採用されない。window消失時は`removeWindow`が保留entryを掃除)。restore失敗時も
盲目中は再構築をdeferする。

## 100ms応答・単一publication契約

- 入力受付から最終tiling frameの観測までを100ms以下とする。animated切替は最初の
  補間frame (AX publication + slack) を予算内に着地させ、以降のdurationはglide
  (運動) として扱う — Hyprland pluginの`windowsMove`/`slidevert`と同じ100ms
  (`speed=1`) を上限とする (`duration-ms = 0`が即時切替の既定)。
- panのpublication regimeは構成で分かれる (`Engine.panPublishesEveryFlush`)。
  **animated構成はflush (20ms batch) ごとにglideをretargetする** — Hyprlandが
  `scroll_event_delay = 0`でノッチごとにsupersedeするのと同じ。retargetはframe書込みを
  増やさない (tickerが書込みを所有、supersedeされたentryは補間中frameから再anchor)
  ため書込みstreamは1回の連続glideと等しい。保留するとfront-loaded bezier
  (時間40%で距離92%) と~60msのpublish cadenceが噛み合って「滑る→止まる」の
  デッドタイムが出る。**instant構成 (既定) はburst単位で最大1回の書込みsweep**
  (leading/trailing/progress 45ms) を維持する — 100ms監査の経済性。
  workspace端のcrossは切替と同じ縦slide。
- 新規appのtargeted probeはPIDごとに1件だけ逐次実行し、起動後20–760msを20ms間隔で
  走査する。read-only scanはframe laneと分離し、warm-up再probe間隔も50ms以下とする。
- closeはWindowServer消滅を56ms以内のdense probeで確定し、全app AX走査をcritical pathへ
  入れない。
- AX messaging timeoutは通常20ms、frame publicationは同一PID内の全position/size callで
  25msを分配する (下限8ms)。busyな1 appが他appを止めず、多window appも初回publication budgetを
  超えない。retry timer/count/latest targetはPID laneが所有し、windowごとの期限を混ぜない。
- `FrameApplier`はwindowごとの最新targetへcoalesceし、supersede済みframeと未変化frameを
  書かない。pan時はslot間でsizeを保存してappの不要なcontent redrawを起こさず、
  publication generationにより古いsettleが新しいlayoutへ割り込むちらつきを防ぐ。
  書き込みは検証付き (上記Verified publication): 不一致probeはengine経由で書き直し、
  予算を使い切ればappのframeを受容して同一targetをskipする。animatorのtickに全体の
  drain gateは置かない — 同一PIDの整列はlaneの直列性が保証し、遅いappは最新frameへ
  coalesceしてeasing曲線上で追いつく (以前の全局gateは遅いapp 1つが全窓のglideを止めた)。
  workspace slide proxyのcaptureは150msのhard deadlineを持ち、超過時は即時実publicationへ
  fallbackする (実測1.4秒の切替を根絶)

## テスト

```bash
nix-build -E 'with import <nixpkgs> {}; callPackage ./pkgs/mac-overflow-overview.nix {}'
result/bin/mac-overflow-overview --self-test
```

`checkPhase`が`--self-test`を実行する。Hyprland版ctestの互換性testに加え、
bezier移植・config parser (寛容なparseのissueとplugin設定のcursor、nixの`settings`からrenderした設定文、`--config PATH`のparseを含む)・駐機geometry・workspace navigation・IPC parserの
testを含む。AXとScreenCaptureKitの実機挙動は手動確認。`--self-test`のtraceは
一時ディレクトリへ書き、liveの`trace.log`と`trace.enabled`には触れない。

`--self-test`と`--bench`は`Sources/OverflowSelfTests/` (`OverflowSelfTests`) に入る。`-enable-testing`の
costを`--bench`のmedian (5回、2026-11-26) で比べた。Xcode 27.2のbuildでは、flagなしの
単一moduleに対してflagありは0.97–1.02倍、3 module分けは0.97–1.03倍だった。nix (swift 5.10.1)
のbuildでは、分ける前に対して0.92–1.00倍だった。いずれもrun間の揺らぎの中にある。

`checkPhase`はその前に`tools/layer-gate.py`を走らせる。moduleごとのSILと各ファイルが
書いた型名からディレクトリ間の参照を読み、層順序 (`Model`, `Support`,
`Spaces`/`Bar`, `Windows`/`Persistence`/`Slide`, `Contract`, `Engine`, `UI`,
`Daemon`/`OverflowSelfTests`, `Plugins`, `CLI`) の上向き参照が`tools/layer-baseline.tsv`に載った対以外に
ないことを確かめる。`Plugins`は`plugins/`と`external/`の各ディレクトリが入る予約rankで、pluginが
別のpluginを名指すと`plugin A uses plugin B`として落ちる。載った対が解消されたら行を消す
(消さないと失敗する)。毎回、`Model/`に`Engine`を書き足したコピー、`Model/`に
`CapsOverlay.Feature`を書き足したコピー、`Wallpaper/`に
`CapsOverlay.Feature`を書き足したコピーをgateが拒むことも確かめる。
`python3 tools/layer-gate.py --compare-xref DIR`は`tools/xref.py`の出力との差を並べる。

`checkPhase`は次に`tools/readme-tables.py --check`を走らせる。構成の表が`Sources/`と
`plugins/`と`tests/`の全ファイルを1回ずつ挙げ、ディレクトリごとの層とファイル数のblockが木と一致し、
設定キーの表が`Config.swift`のキーと`plugins/`の`PluginSettings` accessor呼び出しのkeyと一致することを確かめる。表のblockは
`--write --config DIR` (DIRは`tools/config-usage.py --out`の出力) で作り直す。

`checkPhase`はその横で`tools/nix-settings.py --check`を走らせる。`pkgs/mac-overflow-overview-settings.nix`は`tools/nix-settings.py --write`が作る生成物で、`Config.swift`にkeyを足すとき、pluginが`PluginSettings`で読むkeyを足すとき、defaultや範囲を変えるときに生成し直す。build treeの`Config.swift`と`plugins/`から作り直したmoduleがcommitされたfileと違えばbuildが落ちる (`nixの`settings`引数`)。生成にnixは要らないが、moduleを評価する証明 (`tools/config-render-check.py`) には`nix-instantiate`が要るので、そちらはlocal gateである。

`checkPhase`は次に`tools/apple-api.py --check`を走らせる。SDKの定数のどれにも受け持ちが1つあり、
`handled`の証拠のfileがその定数を実際に使い、`covered`の先が`handled`で、製品fileがSDKの値を
文字列で書き直さず、SDKにも`tools/apple-api-undeclared.tsv`にもない`AX`の名前を使わないことを確かめる。毎回、
受け持ちの行を1つ消したコピーをgateが拒むことも確かめる。XcodeのSDKが変わったら
`--update`が増えた定数と減った定数を出力し、増えた分には受け持ちを書く。

`checkPhase`は次に`tools/plugin-api.py --check`を走らせる。`tools/plugin-api.tsv`は
`OverflowKit`と`OverflowSelfTests`のpublicな宣言とpublicな型のmemberを1行ずつ並べた表で、
`--check`はtext走査で作り直した表と突き合わせる (`--write`で書き直す)。pluginが見えるのは
この表のうち`audience`が`plugin`の行だけ。続いて`modules/api`だけに対して`Engine`、
`DaemonMain`、plugin moduleを名指す3つのprobeを`swiftc -typecheck`し、3つとも拒まれることと、`tests/fixture-plugin/`が`modules/api`だけに対してcompileできることを確かめる。

### pluginを足す

1. `plugins/<Name>/Plugin.swift`に`public final class Feature: OverflowPlugin`を置く。
2. `swift package purge-cache`を実行する。SwiftPMのmanifest cacheは`Package.swift`の内容でしか無効化されず、directoryの追加を見ない。
3. `python3 tools/plugin-list.py --emit-swift > Sources/CLI/InstalledPlugins.swift`で合成根を作り直す (選択なしなので`plugins/`の全directoryが乗る)。
4. `python3 tools/plugin-list.py --check`と`swift build`で確かめる。nix buildは`plugins`をunsetにすれば`plugins/<Name>/`を自動で選ぶ。

`python3 tools/concurrency-warnings.py --out DIR`は`-strict-concurrency=complete`で
コンパイルし、診断を行ごとに`concurrency-warnings.tsv`、ファイルごとの数
(`-by-file.tsv`)、ディレクトリ・種類・上位ファイルのsummaryに分ける。`-typecheck`は
SILの隔離検査を飛ばす (実測でsending系が0件、`-emit-sil -wmo`では91件) ので、
`-emit-sil -wmo`でコンパイルする。`@MainActor`などの注釈はまだ足していない。

`SelfTestLifecycle.swift`は実際のengine入口を通る10個の回帰testを追加する:
native Space往復と画面間focus flip、切替前のpublication/pan/focus要求の無効化、
不可視windowの誤retag・誤採用防止、駐機と複数画面の所属、新規・floating・panel・
遅延採用のSpace gate、caps overlay focus中のsnapshot整合性、画面切断時の
workspace ID衝突による状態消失を検証する。

`SelfTestSpaceRouting.swift`はさらに9個の回帰testを持つ: focus flip後のdisplay-local
往復と他displayの編集/focus維持、queued AXと遅延resultの取消、late titleのgate、
拒否focusの原子性、panel destination認可、drag/resize originの取消、他displayのgesture
維持、同一Spaceへ戻っても失効するgeneration、hibernate中に所属が変わったwindowの
display-local pruneを検証する。fake AX elementと一時state pathを使い、daemonを起動しない。

`SelfTestDisplayIsolation.swift`と`SelfTestSpaceTopology.swift`は別displayのpan/animation/focusを
保つ切替、9→新設3、構造変更前のmove認可、移転後の旧final snap/target消去防止、
完全snapshotのdecodeと確認、unknownからの回復、共有Space、UUID再構成を検証する。
保存ownerはdisplay UUID・native Space ID・WindowServer lifetimeで照合する。
schema v10は休眠contextと元の画面座標も保存する。v9以前からのmigrationでは、存在しなかったcontextや座標・ownerを捏造しない。`status.monitors[]`の`nativeSpace`と
`publicationSuspended`で可視contextの認可状態を確認できる。
複数実画面とAX clamp/駐機露出の受入は別途必要であり、これらのfixtureは代替にならない。

`SelfTestRestart.swift`は、Cmd+Q後の自動focusによるworkspace/page移動の防止、画面切断・ミラーリング相当の縮退と再接続、切断中の再起動、休眠native Spaceの復元、起動直後のAX/画面情報待ち、WindowServer列挙失敗を検証する。daemon停止中に切断されたdisplayのうち、生存画面へ移動したwindowはgraftし、駐機中や別Spaceのcontextは維持する。これらは存在しないPIDのfixtureであり、実際のAirPlay切替や出力解像度の検証ではない。

runtime regression test (実機・screen unlock済みが必要。Hyprland版`tests/`と同じ位置付け):

```bash
pkgs/mac-overflow-overview/tests/runtime-snapback.sh    # pan後のviewport snap-back検出
pkgs/mac-overflow-overview/tests/runtime-recovery.sh    # unlock後の再採用・幽霊掃除
pkgs/mac-overflow-overview/tests/runtime-restart.sh     # daemon再起動 (prepare-restart) 前後の構造一致
pkgs/mac-overflow-overview/tests/runtime-place-latency.sh  # open/move/pan/workspace/columns/closeの遅延予算
pkgs/mac-overflow-overview/tests/runtime-fullscreen.sh  # maximize toggle・focus lock・復帰 (Hyprland版runtime-unmaximize.sh対応)
pkgs/mac-overflow-overview/tests/runtime-panel.sh       # サイドパネルdockの開閉・予約・workspace非干渉
pkgs/mac-overflow-overview/tests/runtime-wallpaper.sh  # 壁紙pickerの開閉・左端配置 (適用は手動確認)
```

いずれもscreen lock中はskip (exit 2)。lock中もmodelは無傷で残る
(`SessionSight`が盲目中の破壊を禁止) ため、unlock後にmodelが追従していることを
`runtime-recovery.sh`が、`prepare-restart`での再起動を跨いでworkspace構造が
保たれることを`runtime-restart.sh`が検証する。

`runtime-place-latency.sh`は専用の一時workspaceとtest-owned kitty windowだけをfixtureにし、
CGWindowList bounds pollingでopen、column密度変更、方向move、pan、burst/supersede、
workspace move+follow、closeの各publicationを測る。既存のuser windowは移動しない。
trigger process起動から最終frameまでのend-to-end遅延が予算内 (default 100ms、`TILING_MS`で調整)
であることを検証する。実行中daemonのstore pathが選択したCLI buildと一致することを先に検証する。
比較はpathだけで、同じpathの古いdaemonは通る。
fixture windowだけを監視する。120Hzの1 display interval以上滞留した非最終frameを
中間frame露出として失敗させ、単なるchange eventの個数は使わない。
新規windowの採用はpointerのmonitorに従うため、runはpointerを計測対象のmonitorの
workArea中央へ移し、終了時に元の位置へ戻す。複数monitor接続時は`--monitor DISPLAY_ID`で
対象を選ぶ (1枚接続時は省略可。2枚以上で省略すると接続中のidを出してexit 2)。
`workspace`と`columns`はすべて`--monitor`付きで送り、fixture workspaceはそのmonitorの
最大workspace id + 1、column密度はそのmonitorの`visibleColumns`を読む。各計測の後は
`status`の`delivery`をpollし、`settling == false`かつ`outstanding`が空かつ`gaveUp`が空になるまで最大3秒待ち、
fixture windowが`unplaced`に現れた計測を失敗させる。`gaveUp`にfixture idが現れた計測はその場で失敗させる。
着地判定が読む`delivery`のkey (`settling`・`outstanding`・`unplaced`・`gaveUp`) が欠けたstatusは、そのschema以前のdaemonとしてpollを続けずその場で失敗させ、現行buildでの再起動を促す。
`outstanding`はfixture idだけに絞るので、fixture以外のwindowが`outstanding`に残っていても計測を失敗させない。
open計測は最初のprobeを含めすべて結果行に載り、失敗すればrunも失敗する。pointerのwarpが拒否されたときはstderrに1行出すだけで、
runの成否は採用monitorの検証が決める。1回のrunは1 monitorを測り、最終行に
monitor idを出す。2枚ならmonitorごとに実行して行を並べる。kittyとkitten
(remote control) が必要。

## 制約

- Swift 5.10 + apple-sdk_14 でビルドする
- 3本指swipeの横取りはmacOSが許さないため再現しない
- 駐機は所属monitorのcorner単位。横並びmulti-monitorでは
  隣接monitorに駐機windowの本体が見える。単体monitor運用では問題にならない
- 駐機windowはMission Control/Cmd+Tabに現れ続ける
- native fullscreen appは本物のSpaceを作るため管理外
- native Space (仮想デスクトップ) とは次の方式で併用する: (display, native Space) ごとに独立したworkspace群を持ち、変更displayだけを差し替える (SIP無効化不要のCGS読み取り専用SPI)。focus flipは所有権を変えない。windowを別displayの異なるSpaceへAX移動したことにしてpanel採用する機能はない。Mission Controlの未観測移動は所属刻印を解決できず、元contextに残る既知の制約。永続化は同じWindowServer lifetime内の可視・休眠contextを対象とする。切断中の実windowのOSによる移動や、別WindowServer lifetimeへの完全復元は保証しない
