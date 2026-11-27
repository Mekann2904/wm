# Apple の API と WM の受け持ち (一対一)

Apple が window manager のために用意した定数の一つ一つに、WM の受け持ちを対応させる。SDK 27.2 の header から 547 個の定数を数え、WM が使う SDK 外の名前を 3 個、SDK が公開していない関数を 11 個、表に載せる。

- `handled` (対応)。証拠の製品 file がその定数を使う。
- `covered` (同一の状態を別で受理)。別の handled の定数が同じ状態を運ぶ。
- `excluded` (対象外)。規則と理由が付く。規則は次の表の 9 個。

「Apple の説明」は SDK の header がその定数に書いた文をそのまま載せる。header が書いていないものは `-` になる。表は `python3 tools/apple-api.py --write-doc` が書く。

| 規則 | 意味 |
|---|---|
| `assistive-tech` | screen reader など支援技術のための定数。WM は支援技術ではない。 |
| `content` | window が開く中身 (文書、URL、識別子、file)。WM は app と subrole で扱い、中身で規則を決めない。 |
| `file-volume` | file と volume の操作の通知。window manager の仕事ではない。 |
| `no-command` | それを起こす WM の command がない。WM は利用者の操作で window を閉じることだけをする。 |
| `not-window` | top-level の window ではない表面 (menu、help tag、dock item、popover など)。 |
| `own-process` | WM 自身の process の生命周期。他の app の window には影響しない。 |
| `swift-name` | Swift では enum の case として同じ値を使う。C の定数名は code に現れない。 |
| `system-drawn` | 描画と色は system が担う。WM は素の AppKit の描画に任せる。 |
| `widget` | window の中の部品に関する定数。WM は top-level の window を扱い、部品には触らない。 |

<!-- apple-api-table -->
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

`tools/apple-api.py --check` がこの表と `Sources/` を突き合わせる。SDK の定数は `tools/apple-api-sdk.tsv`、
受け持ちは `tools/apple-api-dispositions.tsv`、SDK が宣言しない名前は `tools/apple-api-undeclared.tsv` にある。

### Accessibility の通知 (37)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXAnnouncementRequestedNotification`` | Notification to request an announcement to be spoken. | 対象外 | `assistive-tech` 読み上げの要求。 |
| ``kAXApplicationActivatedNotification`` | Notification that an application was activated. | 対応 | `Windows/WindowObserver.swift` app の活性化。SDK が宣言する名前で、frontmost の変化と同じ道を通す。 |
| ``kAXApplicationDeactivatedNotification`` | Notification that an application was deactivated. | 対応 | `Windows/WindowObserver.swift` app の非活性化。activity として記録し scan を速くするだけ。focus の帰属は新しい frontmost の通知で決まる。 |
| ``kAXApplicationHiddenNotification`` | Notification that an application has been hidden. | 対応 | `Windows/WindowObserver.swift` app の hide。window が画面から離れるので即座に scan し直す。 |
| ``kAXApplicationShownNotification`` | Notification that an application is no longer hidden. | 対応 | `Windows/WindowObserver.swift` app の show。window が戻るので即座に scan し直す。 |
| ``kAXCreatedNotification`` | Notification that an element was created. | 同一の状態を別で受理 | `kAXWindowCreatedNotification` 要素の作成。WM は window の作成だけを app 要素で受ける。 |
| ``kAXDrawerCreatedNotification`` | Notification that a drawer was created. | 対応 | `Windows/WindowObserver.swift` drawer の作成。window と同じ分類に通す。role が AXWindow の要素だけを window として扱う。 |
| ``kAXElementBusyChangedNotification`` | Notification that an element's busy state has changed. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXFocusedUIElementChangedNotification`` | Notification that the focused UI element has changed. | 同一の状態を別で受理 | `kAXFocusedWindowChangedNotification` window の中の要素の focus。WM は window の focus だけを追う。 |
| ``kAXFocusedWindowChangedNotification`` | Notification that the focused window changed. | 対応 | `Windows/WindowObserver.swift` 作成済みの window の focus。engine は focused window として受理する。 |
| ``kAXHelpTagCreatedNotification`` | Notification that a help tag was created. | 対象外 | `not-window` help tag は親 window に付く表面。 |
| ``kAXLayoutChangedNotification`` | Notification that the layout changed. | 同一の状態を別で受理 | `kAXMovedNotification` layout の変化は各 window の moved と resized で届く。 |
| ``kAXMainWindowChangedNotification`` | Notification of a change in the main window. | 対応 | `Windows/WindowObserver.swift` main window の変化。Apple は値に新しい main window を載せる。focused と同じ道を通す。 |
| ``kAXMenuClosedNotification`` | Notification that a menu has been closed. | 対象外 | `not-window` menu は top-level の window ではない。 |
| ``kAXMenuItemSelectedNotification`` | Notification that a menu item has been seleted. | 対象外 | `not-window` menu は top-level の window ではない。 |
| ``kAXMenuOpenedNotification`` | Notification that a menu has been opened. | 対象外 | `not-window` menu は top-level の window ではない。 |
| ``kAXMovedNotification`` | Notification that this element has moved. | 対応 | `Windows/WindowObserver.swift` 外部の移動。echo check を通ってから engine が解釈する。 |
| ``kAXResizedNotification`` | Notification that this element has been resized. | 対応 | `Windows/WindowObserver.swift` 外部のリサイズ。echo check を通ってから engine が解釈する。 |
| ``kAXRowCollapsedNotification`` | Notification that a row in an outline has been collapsed. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXRowCountChangedNotification`` | Notification that the number of rows in this table has changed. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXRowExpandedNotification`` | Notification that a row in an outline has been expanded. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXSelectedCellsChangedNotification`` | Notification that the selected cells have changed. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXSelectedChildrenChangedNotification`` | Notification that a different subset of this element's children were selected. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXSelectedChildrenMovedNotification`` | Notification that the selected children have moved. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXSelectedColumnsChangedNotification`` | Notification that the set of selected columns changed. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXSelectedRowsChangedNotification`` | Notification that the set of selected rows changed. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXSelectedTextChangedNotification`` | Notification that a different set of text was selected. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXSheetCreatedNotification`` | Notification that a sheet was created. | 対応 | `Windows/WindowObserver.swift` sheet の作成。window と同じ分類に通す。role が AXWindow の要素だけを window として扱う。 |
| ``kAXTitleChangedNotification`` | Notification that the title changed. | 対応 | `Windows/WindowObserver.swift` title の変化。AXTitle を読み直して record と面を更新する。 |
| ``kAXUIElementDestroyedNotification`` | The returned UIElement is no longer valid in the target application. You can still use the local reference with calls like CFEqual (for example, to remove it... | 対応 | `Windows/WindowObserver.swift` 閉じ確認の ladder の起点。 |
| ``kAXUnitsChangedNotification`` | Notification that the units have changed. | 対象外 | `widget` window の中の部品 (row、cell、text) の通知。 |
| ``kAXValueChangedNotification`` | This notification is sent when the value of the UIElement's <b>value</b> attribute has changed, not when the value of any other attribute has changed. | 同一の状態を別で受理 | `kAXMovedNotification` 値の変化は属性ごとの通知 (moved、resized、title、miniaturized) で受ける。 |
| ``kAXWindowCreatedNotification`` | Notification that a window was created. | 対応 | `Windows/WindowObserver.swift` window の作成。分類して draft を出す。 |
| ``kAXWindowDeminiaturizedNotification`` | Notification that a window is no longer minimized. | 対応 | `Windows/WindowObserver.swift` 復元。window server の list を真実に即座に scan し直す。 |
| ``kAXWindowMiniaturizedNotification`` | Notification that a window was minimized. | 対応 | `Windows/WindowObserver.swift` 最小化。window server の list を真実に即座に scan し直す。 |
| ``kAXWindowMovedNotification`` | Notification that a window moved. | 対応 | `Windows/WindowObserver.swift` moved の旧名。同じ道を通す。 |
| ``kAXWindowResizedNotification`` | Notification that a window was resized. | 対応 | `Windows/WindowObserver.swift` resized の旧名。同じ道を通す。 |

### Accessibility の通知の userInfo key (4)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXAnnouncementKey`` | Notification info key used to specify an announcement to be spoken with a notification. | 対象外 | `assistive-tech` 読み上げの要求の userInfo。 |
| ``kAXPriorityKey`` | Notification info key used to specify a priority for the notification. See AXPriority. | 対象外 | `assistive-tech` 読み上げの要求の userInfo。 |
| ``kAXUIElementTitleKey`` | Notification info key used to specify the title of an element to be spoken with a notification. | 同一の状態を別で受理 | `kAXUIElementDestroyedNotification` 通知の userInfo の key。WM は callback の element 引数を使う。 |
| ``kAXUIElementsKey`` | Notification info key used to specify an element. | 同一の状態を別で受理 | `kAXUIElementDestroyedNotification` 通知の userInfo の key。WM は callback の element 引数を使う。 |

### NSWorkspace の通知 (21)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``NSWorkspace.activeSpaceDidChangeNotification`` | - | 対応 | `Spaces/SpaceSight.swift` Space の切替。 |
| ``NSWorkspace.didActivateApplicationNotification`` | - | 対応 | `UI/InputController.swift` frontmost の app。Dock が活性化したら Mission Control 等の overlay として扱う。 |
| ``NSWorkspace.didChangeFileLabelsNotification`` | - | 対象外 | `file-volume` file と volume の操作。 |
| ``NSWorkspace.didDeactivateApplicationNotification`` | - | 対応 | `Windows/WindowObserver.swift` 非活性化。activity として記録する。 |
| ``NSWorkspace.didHideApplicationNotification`` | - | 対応 | `Windows/WindowObserver.swift` hide。app の window が画面から離れるので即座に scan し直す。 |
| ``NSWorkspace.didLaunchApplicationNotification`` | - | 対応 | `Windows/WindowObserver.swift` 起動した app を observe する。 |
| ``NSWorkspace.didMountNotification`` | - | 対象外 | `file-volume` file と volume の操作。 |
| ``NSWorkspace.didPerformFileOperationNotification`` | - | 対象外 | `file-volume` file と volume の操作。 |
| ``NSWorkspace.didRenameVolumeNotification`` | - | 対象外 | `file-volume` file と volume の操作。 |
| ``NSWorkspace.didTerminateApplicationNotification`` | - | 対応 | `PluginCapsOverlay/CapsOverlay.swift` `Windows/WindowObserver.swift` 終了した app を忘れる。 |
| ``NSWorkspace.didUnhideApplicationNotification`` | - | 対応 | `Windows/WindowObserver.swift` unhide。window が戻るので即座に scan し直す。 |
| ``NSWorkspace.didUnmountNotification`` | - | 対象外 | `file-volume` file と volume の操作。 |
| ``NSWorkspace.didWakeNotification`` | - | 対応 | `Windows/WindowObserver.swift` wake で scan を再開し、topology からやり直す。 |
| ``NSWorkspace.screensDidSleepNotification`` | - | 対応 | `Windows/WindowObserver.swift` display が消えている間は window list を scan しない。 |
| ``NSWorkspace.screensDidWakeNotification`` | - | 対応 | `Windows/WindowObserver.swift` display が付いたら scan を再開し、topology からやり直す。 |
| ``NSWorkspace.sessionDidBecomeActiveNotification`` | - | 対応 | `Windows/WindowObserver.swift` session が戻ったら scan を再開し、topology からやり直す。 |
| ``NSWorkspace.sessionDidResignActiveNotification`` | - | 対応 | `Windows/WindowObserver.swift` 別の user が使っている間は scan しない。 |
| ``NSWorkspace.willLaunchApplicationNotification`` | - | 同一の状態を別で受理 | `NSWorkspaceDidLaunchApplicationNotification` 起動前には window がない。起動済みの通知で受ける。 |
| ``NSWorkspace.willPowerOffNotification`` | - | 対応 | `Windows/WindowObserver.swift` 電源が落ちる前に状態を保存する。 |
| ``NSWorkspace.willSleepNotification`` | - | 対応 | `Windows/WindowObserver.swift` sleep の前に状態を保存する。 |
| ``NSWorkspace.willUnmountNotification`` | - | 対象外 | `file-volume` file と volume の操作。 |

### NSApplication の通知 (19)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``NSApplication.didBecomeActiveNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.didChangeOcclusionStateNotification`` | Upon receiving this notification, you can query the NSApplication for its occlusion state. Note that this only notifies about changes in the state of the occ... | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.didChangeScreenParametersNotification`` | - | 対応 | `Bar/StatusBar.swift` `Engine/Engine.swift` `PluginWallpaper/WallpaperPanel.swift` `UI/SidePanelButton.swift` display の構成の変化。 |
| ``NSApplication.didFinishLaunchingNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.didHideNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.didResignActiveNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.didUnhideNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.didUpdateNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.protectedDataDidBecomeAvailableNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.protectedDataWillBecomeUnavailableNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.shouldBeginSuppressingHighDynamicRangeContentNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.shouldEndSuppressingHighDynamicRangeContentNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.willBecomeActiveNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.willFinishLaunchingNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.willHideNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.willResignActiveNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.willTerminateNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.willUnhideNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |
| ``NSApplication.willUpdateNotification`` | - | 対象外 | `own-process` 自プロセスの NSApplication の通知。WM は他アプリの窓を対象にし、自プロセスの起動と終了は CLI が担う。 |

### NSScreen の通知 (1)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``NSScreen.colorSpaceDidChangeNotification`` | - | 対象外 | `system-drawn` display の color profile の変化。WM は素の AppKit の描画に任せる。 |

### Accessibility の action (10)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXCancelAction`` | Simulate a Cancel action, such as hitting the Cancel button. | 対象外 | `widget` window の中の部品の action。 |
| ``kAXConfirmAction`` | Simulate pressing Return in the UIElement, such as a text field. | 対象外 | `widget` window の中の部品の action。 |
| ``kAXDecrementAction`` | Decrement the value of the UIElement. | 対象外 | `widget` window の中の部品の action。 |
| ``kAXIncrementAction`` | Increment the value of the UIElement. | 対象外 | `widget` window の中の部品の action。 |
| ``kAXPickAction`` | Select the UIElement, such as a menu item. | 対象外 | `widget` window の中の部品の action。 |
| ``kAXPressAction`` | Simulate clicking the UIElement, such as a button. | 対応 | `Engine/EngineFocus.swift` close command が close button を press する。 |
| ``kAXRaiseAction`` | - | 対応 | `Engine/EngineZen.swift` `PluginCapsOverlay/CapsOverlay.swift` `Windows/AXKernel.swift` focus command が window を raise する。 |
| ``kAXShowAlternateUIAction`` | Show alternate or hidden UI. | 対象外 | `widget` window の中の部品の action。 |
| ``kAXShowDefaultUIAction`` | Show default UI. | 対象外 | `widget` window の中の部品の action。 |
| ``kAXShowMenuAction`` | - | 対象外 | `widget` window の中の部品の action。 |

### Accessibility の属性 (153)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXAMPMFieldAttribute`` | Convenience attribute that yields the AM/PM field of a time field element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXAllowedValuesAttribute`` | An array of the allowed values for a slider or other widget that displays a large value range, but which can only be set to a small subset of values within t... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXAlternateUIVisibleAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXAttributedStringForRangeParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXBoundsForRangeParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXCancelButtonAttribute`` | A convenience attribute so assistive apps can quickly access a window's cancel button element, if any. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXCellForColumnAndRowParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXChildrenAttribute`` | Indicates the sub elements of a given element in the visual element hierarchy. A tab group's kAXChildrenAttribute is an array of tab radio button elements. A... | 対応 | `Windows/WindowCatalog.swift` 作成時に ThemeWidget の mirror を判別するために子の pid を読む。 |
| ``kAXClearButtonAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXCloseButtonAttribute`` | A convenience attribute so assistive apps can quickly access a window's close button element. | 対応 | `Engine/EngineFocus.swift` close command が press する button。 |
| ``kAXColumnCountAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXColumnHeaderUIElementsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXColumnIndexRangeAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXColumnTitleAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXColumnTitlesAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXColumnsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXContentsAttribute`` | A convenience attribute so assistive apps can find interesting child elements of a given element, while at the same time avoiding non-interesting child eleme... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXCriticalValueAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXDayFieldAttribute`` | Convenience attribute that yields the day field of a date field element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXDecrementButtonAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXDefaultButtonAttribute`` | A convenience attribute so assistive apps can quickly access a window's default button element, if any. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXDescription`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXDescriptionAttribute`` | A localized, human-readable string that indicates an element's purpose in a way that is slightly more specific than the kAXRoleDescriptionAttribute, but whic... | 対象外 | `assistive-tech` 支援技術向けの説明文。 |
| ``kAXDisclosedByRowAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXDisclosedRowsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXDisclosingAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXDisclosureLevelAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXDocumentAttribute`` | - | 対象外 | `content` window が開く文書。WM は app と subrole で扱い、中身で規則を決めない。 |
| ``kAXEditedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXElementBusyAttribute`` | Indicates that an element is busy. This status conveys that an element is in the process of updating or loading and that new information will be available wh... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXEnabledAttribute`` | Indicates whether the element can be interacted with by the user. For example, a disabled push button's kAXEnabledAttribute will be false. | 同一の状態を別で受理 | `kAXPressAction` close command は close button を press する。押せなければ press が失敗するだけで、WM は先に Enabled を読まない。 |
| ``kAXExpandedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXExtrasMenuBarAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXFilenameAttribute`` | - | 対象外 | `content` window が開く file。WM は app と subrole で扱い、中身で規則を決めない。 |
| ``kAXFocusedApplicationAttribute`` | - | 同一の状態を別で受理 | `kAXFocusedWindowChangedNotification` frontmost は通知の pid で受け、属性では読まない。 |
| ``kAXFocusedAttribute`` | Indicates whether the element is the current keyboard focus. It should be writable for any element that can accept keyboard focus, though you can only set th... | 同一の状態を別で受理 | `kAXFocusedWindowAttribute` どの window が focus しているかは app の AXFocusedWindow で読む。 |
| ``kAXFocusedUIElementAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXFocusedWindowAttribute`` | - | 対応 | `PluginCapsOverlay/CapsOverlay.swift` `Windows/AXKernel.swift` frontmost の app の focused window を読む。 |
| ``kAXFrontmostAttribute`` | - | 同一の状態を別で受理 | `kAXRaiseAction` app の活性化は NSRunningApplication.activate と AXRaise で行う。 |
| ``kAXFullScreenButtonAttribute`` | kAXFullScreenButtonAttribute | 対象外 | `no-command` native fullscreen への切り替えを button からしない。状態は SDK 外の AXFullScreen 属性で読む。 |
| ``kAXGrowAreaAttribute`` | A convenience attribute so assistive apps can quickly access a window's grow area element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXHandlesAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXHeaderAttribute`` | A convenience attribute whose value is an element that is a header for another element. For example, an outline element has a header attribute whose value is... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXHelpAttribute`` | A localized, human-readable CFStringRef that offers help content for an element. | 対象外 | `assistive-tech` 支援技術向けのヘルプ。 |
| ``kAXHiddenAttribute`` | - | 同一の状態を別で受理 | `kAXApplicationHiddenNotification` app の hide は通知で受け、状態は読まない。 |
| ``kAXHorizontalScrollBarAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXHorizontalUnitDescriptionAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXHorizontalUnitsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXHourFieldAttribute`` | Convenience attribute that yields the hour field of a time field element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXIdentifierAttribute`` | - | 対象外 | `content` app 固有の window の識別子。WM は app と subrole で扱い、中身で規則を決めない。 |
| ``kAXIncrementButtonAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXIncrementorAttribute`` | Convenience attribute that yields the incrementor of a time field or date field element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXIndexAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXInsertionPointLineNumberAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXIsApplicationRunningAttribute`` | - | 同一の状態を別で受理 | `NSWorkspaceDidLaunchApplicationNotification` 起動と終了の通知で把握する。 |
| ``kAXIsEditableAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXLabelUIElementsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXLabelValueAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXLayoutPointForScreenPointParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXLayoutSizeForScreenSizeParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXLineForIndexParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXLinkedUIElementsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMainAttribute`` | Whether a window is the main document window of an application. For an active app, the main window is the single active document window. For an inactive app,... | 対応 | `PluginCapsOverlay/CapsOverlay.swift` caps overlay が target の window を main にする。 |
| ``kAXMainWindowAttribute`` | - | 対応 | `PluginCapsOverlay/CapsOverlay.swift` caps overlay が app の main window を読む。 |
| ``kAXMarkerTypeAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMarkerTypeDescriptionAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMarkerUIElementsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMatteContentUIElementAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMatteHoleAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMaxValueAttribute`` | Only used in conjunction with kAXValueAttribute and kAXMinValueAttribute, this attribute represents the maximum value that an element can display. This is us... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMenuBarAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMenuItemCmdCharAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMenuItemCmdGlyphAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMenuItemCmdModifiersAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMenuItemCmdVirtualKeyAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMenuItemMarkCharAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMenuItemPrimaryUIElementAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMinValueAttribute`` | Only used in conjunction with kAXValueAttribute and kAXMaxValueAttribute, this attribute represents the minimum value that an element can display. This is us... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXMinimizeButtonAttribute`` | A convenience attribute so assistive apps can quickly access a window's minimize button element. | 対応 | `Windows/AXKernel.swift` window が main window の操作を持つかの判別。 |
| ``kAXMinimizedAttribute`` | Whether a window is currently minimized to the dock. | 対応 | `Windows/AXKernel.swift` 最小化の状態を読む。 |
| ``kAXMinuteFieldAttribute`` | Convenience attribute that yields the minute field of a time field element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXModalAttribute`` | Whether a window is modal. | 同一の状態を別で受理 | `kAXSubroleAttribute` modal は AXDialog の subrole で分類する。 |
| ``kAXMonthFieldAttribute`` | Convenience attribute that yields the month field of a date field element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXNextContentsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXNumberOfCharactersAttribute`` | The total number of characters (not bytes) in an editable text element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXOrderedByRowAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXOrientationAttribute`` | An indication of whether an element is drawn and/or interacted with in a vertical or horizontal manner. Elements such as scroll bars and sliders offer the kA... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXOverflowButtonAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXParentAttribute`` | Indicates the element's container element in the visual element hierarchy. A push button's kAXParentElement might be a window element or a group. A sheet's k... | 同一の状態を別で受理 | `kAXWindowsAttribute` 階層を辿らず、pid から app 要素を作って AXWindows を読む。 |
| ``kAXPlaceholderValueAttribute`` | kAXPlaceholderValueAttribute | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXPositionAttribute`` | The global screen position of the top-left corner of an element. | 対応 | `Engine/FrameApplier.swift` `PluginCapsOverlay/CapsOverlay.swift` `Windows/AXKernel.swift` frame の読み書き。 |
| ``kAXPreviousContentsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXProxyAttribute`` | A convenience attribute so assistive apps can quickly access a window's document proxy element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXRTFForRangeParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXRangeForIndexParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXRangeForLineParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXRangeForPositionParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXRoleAttribute`` | Identifies the basic type of an element. | 対応 | `PluginCapsOverlay/CapsOverlay.swift` `Windows/AXKernel.swift` `Windows/WindowCatalog.swift` window かどうかの判別。 |
| ``kAXRoleDescriptionAttribute`` | Required for all elements. Even in the worst case scenario where an element cannot | 対象外 | `assistive-tech` 支援技術向けの role の説明。 |
| ``kAXRowCountAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXRowHeaderUIElementsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXRowIndexRangeAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXRowsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXScreenPointForLayoutPointParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXScreenSizeForLayoutSizeParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSearchButtonAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSecondFieldAttribute`` | Convenience attribute that yields the seconds field of a time field element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSelectedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSelectedCellsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSelectedChildrenAttribute`` | Indicates the selected sub elements of a given element in the visual element hierarchy. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSelectedColumnsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSelectedRowsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSelectedTextAttribute`` | The selected text of an editable text element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSelectedTextRangeAttribute`` | The range of characters (not bytes) that defines the current selection of an editable text element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSelectedTextRangesAttribute`` | An array of noncontiguous ranges of characters (not bytes) that defines the current selections of an editable text element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXServesAsTitleForUIElementsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSharedCharacterRangeAttribute`` | Optional? | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSharedFocusElementsAttribute`` | Returns an array of elements that also have keyboard focus when a given element has keyboard focus. A common usage of this attribute is to report that both a... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSharedTextUIElementsAttribute`` | Optional? | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXShownMenuUIElementAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSizeAttribute`` | The vertical and horizontal dimensions of the element. | 対応 | `Engine/FrameApplier.swift` `PluginCapsOverlay/CapsOverlay.swift` `Windows/AXKernel.swift` frame の読み書き。 |
| ``kAXSortDirectionAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSplittersAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXStringForRangeParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXStyleRangeForIndexParameterizedAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXSubroleAttribute`` | More specifically identifies the type of an element beyond the basic type provided | 対応 | `PluginCapsOverlay/CapsOverlay.swift` `Windows/WindowCatalog.swift` tiled、floating、unmanaged の分類。 |
| ``kAXTabsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXTextAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXTitleAttribute`` | The localized, human-readable string that is displayed as part of the element's normal visual interface. For example, an OK button's kAXTitleElement is the s... | 対応 | `Engine/EngineEvents.swift` `Windows/WindowCatalog.swift` title を読む。 |
| ``kAXTitleUIElementAttribute`` | - | 対象外 | `assistive-tech` 支援技術向けの title の要素。 |
| ``kAXToolbarButtonAttribute`` | A convenience attribute so assistive apps can quickly access a window's toolbar button element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXTopLevelUIElementAttribute`` | This is very much like the kAXWindowAttribute, except that the value of this attribute can be an element with role kAXSheetRole or kAXDrawerRole. It is a sho... | 同一の状態を別で受理 | `kAXWindowsAttribute` 階層を辿らず、pid から app 要素を作って AXWindows を読む。 |
| ``kAXURLAttribute`` | - | 対象外 | `content` window が開く URL。WM は app と subrole で扱い、中身で規則を決めない。 |
| ``kAXUnitDescriptionAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXUnitsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXValueAttribute`` | A catch-all attribute that represents a user modifiable setting of an element. For example, the contents of an editable text field, the position of a scroll ... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXValueDescriptionAttribute`` | Used to supplement kAXValueAttribute. This attribute returns a string description that best describes the current value stored in kAXValueAttribute. This is ... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXValueIncrementAttribute`` | Only used in conjunction with kAXValueAttribute, this attribute represents the amount a value will change in one action on the given element. In particular, ... | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXValueWrapsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXVerticalScrollBarAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXVerticalUnitDescriptionAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXVerticalUnitsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXVisibleCellsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXVisibleCharacterRangeAttribute`` | The range of characters (not bytes) that are scrolled into view in the editable text element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXVisibleChildrenAttribute`` | Indicates the visible sub elements of a given element in the visual element hierarchy. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXVisibleColumnsAttribute`` | Indicates the visible column sub-elements of a kAXBrowserRole element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXVisibleRowsAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXVisibleTextAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXWarningValueAttribute`` | - | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXWindowAttribute`` | A short cut for traversing an element's parent hierarchy until an element of role kAXWindowRole is found. Note that the value for kAXWindowAttribute should n... | 同一の状態を別で受理 | `kAXWindowsAttribute` 階層を辿らず、pid から app 要素を作って AXWindows を読む。値は role の AXWindow と同じ文字列。 |
| ``kAXWindowsAttribute`` | - | 対応 | `Engine/EngineEvents.swift` `PluginCapsOverlay/CapsOverlay.swift` `Windows/WindowCatalog.swift` app の window 一覧。 |
| ``kAXYearFieldAttribute`` | Convenience attribute that yields the year field of a date field element. | 対象外 | `widget` window の中の部品の属性。WM は window 要素の属性だけを読む。 |
| ``kAXZoomButtonAttribute`` | A convenience attribute so assistive apps can quickly access a window's zoom button element. | 対応 | `Windows/AXKernel.swift` window が main window の操作を持つかの判別。 |

### Accessibility の role (58)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXApplicationRole`` | - | 同一の状態を別で受理 | `kAXWindowsAttribute` app 要素は pid から作る。 |
| ``kAXBrowserRole`` | An element that contains columns of hierarchical data. Examples include the column view in Finder windows and Open/Save dialogs. Carbon's Data Browser in col... | 対象外 | `widget` window の中の部品。 |
| ``kAXBusyIndicatorRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXButtonRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXCellRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXCheckBoxRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXColorWellRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXColumnRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXComboBoxRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXDateFieldRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXDisclosureTriangleRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXDockItemRole`` | - | 対象外 | `not-window` Dock の item。 |
| ``kAXDrawerRole`` | - | 同一の状態を別で受理 | `kAXDrawerCreatedNotification` drawer は作成の通知で受け、分類は unmanaged になる。 |
| ``kAXGridRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXGroupRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXGrowAreaRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXHandleRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXHeadingRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXHelpTagRole`` | - | 対象外 | `not-window` 親 window に付く表面。 |
| ``kAXImageRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXIncrementorRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXLayoutAreaRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXLayoutItemRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXLevelIndicatorRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXListRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXMatteRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXMenuBarItemRole`` | - | 対象外 | `not-window` top-level の window ではない。 |
| ``kAXMenuBarRole`` | - | 対象外 | `not-window` top-level の window ではない。 |
| ``kAXMenuButtonRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXMenuItemRole`` | - | 対象外 | `not-window` top-level の window ではない。 |
| ``kAXMenuRole`` | - | 対象外 | `not-window` top-level の window ではない。 |
| ``kAXOutlineRole`` | An element that contains row-based data. It may use disclosure triangles to manage the display of hierarchies within the data. It may arrange each row's data... | 対象外 | `widget` window の中の部品。 |
| ``kAXPopUpButtonRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXPopoverRole`` | - | 対象外 | `not-window` 親 window に付く子 window。AXWindows に現れない。 |
| ``kAXProgressIndicatorRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXRadioButtonRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXRadioGroupRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXRelevanceIndicatorRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXRowRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXRulerMarkerRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXRulerRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXScrollAreaRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXScrollBarRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXSheetRole`` | - | 対応 | `Windows/WindowCatalog.swift` subrole の分類で AXSheet が来た場合の保険。sheet は普通 role が AXSheet で subrole ではない。 |
| ``kAXSliderRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXSplitGroupRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXSplitterRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXStaticTextRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXSystemWideRole`` | - | 同一の状態を別で受理 | `kAXFocusedApplicationChangedNotification` system-wide 要素は legacy の frontmost 通知の登録にだけ使う。 |
| ``kAXTabGroupRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXTableRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXTextAreaRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXTextFieldRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXTimeFieldRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXToolbarRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXUnknownRole`` | - | 対象外 | `not-window` role が不明な要素。WM は role が AXWindow の要素だけを window として扱う。 |
| ``kAXValueIndicatorRole`` | - | 対象外 | `widget` window の中の部品。 |
| ``kAXWindowRole`` | - | 対応 | `PluginCapsOverlay/CapsOverlay.swift` `Windows/AXKernel.swift` `Windows/WindowCatalog.swift` role が AXWindow の要素だけを window として扱う。 |

### Accessibility の subrole (37)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXApplicationDockItemSubrole`` | - | 対象外 | `not-window` Dock の item。 |
| ``kAXCloseButtonSubrole`` | - | 同一の状態を別で受理 | `kAXCloseButtonAttribute` 値が同じ。WM は属性名として使う。 |
| ``kAXContentListSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXDecorativeSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXDecrementArrowSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXDecrementPageSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXDefinitionListSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXDescriptionListSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXDialogSubrole`` | - | 対応 | `Windows/WindowCatalog.swift` main window の操作を持てば tiled、持たなければ floating に追う。 |
| ``kAXDockExtraDockItemSubrole`` | - | 対象外 | `not-window` Dock の item。 |
| ``kAXDocumentDockItemSubrole`` | - | 対象外 | `not-window` Dock の item。 |
| ``kAXFloatingWindowSubrole`` | - | 対応 | `Windows/WindowCatalog.swift` main window の操作を持てば tiled、持たなければ floating に追う。 |
| ``kAXFolderDockItemSubrole`` | - | 対象外 | `not-window` Dock の item。 |
| ``kAXFullScreenButtonSubrole`` | - | 対象外 | `no-command` native fullscreen への切り替えを button からしない。 |
| ``kAXIncrementArrowSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXIncrementPageSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXMinimizeButtonSubrole`` | - | 同一の状態を別で受理 | `kAXMinimizeButtonAttribute` 値が同じ。WM は属性名として使う。 |
| ``kAXMinimizedWindowDockItemSubrole`` | - | 対象外 | `not-window` Dock の item。 |
| ``kAXOutlineRowSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXProcessSwitcherListSubrole`` | - | 対象外 | `not-window` Cmd+Tab の切替器。 |
| ``kAXRatingIndicatorSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXSearchFieldSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXSecureTextFieldSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXSeparatorDockItemSubrole`` | - | 対象外 | `not-window` Dock の item。 |
| ``kAXSortButtonSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXStandardWindowSubrole`` | - | 対応 | `PluginCapsOverlay/CapsOverlay.swift` `Windows/WindowCatalog.swift` tiled に分類する。 |
| ``kAXSwitchSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXSystemDialogSubrole`` | - | 対応 | `Windows/WindowCatalog.swift` main window の操作を持てば tiled、持たなければ floating に追う。 |
| ``kAXSystemFloatingWindowSubrole`` | - | 同一の状態を別で受理 | `kAXSubroleAttribute` subrole の switch の default で unmanaged になる。 |
| ``kAXTableRowSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXTimelineSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXToggleSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXToolbarButtonSubrole`` | - | 対象外 | `widget` window の中の部品、または window の button の subrole。 |
| ``kAXTrashDockItemSubrole`` | - | 対象外 | `not-window` Dock の item。 |
| ``kAXURLDockItemSubrole`` | - | 対象外 | `not-window` Dock の item。 |
| ``kAXUnknownSubrole`` | - | 同一の状態を別で受理 | `kAXSubroleAttribute` subrole が不明な window は switch の default で unmanaged になる。 |
| ``kAXZoomButtonSubrole`` | - | 同一の状態を別で受理 | `kAXZoomButtonAttribute` 値が同じ。WM は属性名として使う。 |

### Accessibility の属性値 (向きと並び順) (6)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXAscendingSortDirectionValue`` | - | 対象外 | `widget` 部品の向きと並び順の値。 |
| ``kAXDescendingSortDirectionValue`` | - | 対象外 | `widget` 部品の向きと並び順の値。 |
| ``kAXHorizontalOrientationValue`` | - | 対象外 | `widget` 部品の向きと並び順の値。 |
| ``kAXUnknownOrientationValue`` | - | 対象外 | `widget` 部品の向きと並び順の値。 |
| ``kAXUnknownSortDirectionValue`` | - | 対象外 | `widget` 部品の向きと並び順の値。 |
| ``kAXVerticalOrientationValue`` | - | 対象外 | `widget` 部品の向きと並び順の値。 |

### Accessibility の関数の option (1)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXTrustedCheckOptionPrompt`` | - | 対応 | `Windows/AXKernel.swift` accessibility の許可を求める prompt。 |

### Accessibility の error code (16)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXErrorAPIDisabled`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorActionUnsupported`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorAttributeUnsupported`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorCannotComplete`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorFailure`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorIllegalArgument`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorInvalidUIElement`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorInvalidUIElementObserver`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorNoValue`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorNotEnoughPrecision`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorNotImplemented`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorNotificationAlreadyRegistered`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorNotificationNotRegistered`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorNotificationUnsupported`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorParameterizedAttributeUnsupported`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |
| ``kAXErrorSuccess`` | - | 対象外 | `swift-name` Swift では AXError の case (AXError.success など) として同じ値を使う。C の定数名は code に現れない。 |

### Accessibility の attributed text (24)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXAttachmentTextAttribute`` | An <code>AXUIElementRef</code> value for the accessibility object representing the text attachment. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXAutocorrectedTextAttribute`` | A <code>CFBooleanRef</code> value that indicates whether the text was autocorrected. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXBackgroundColorTextAttribute`` | A <code>CGColorRef</code> value that describes the background color. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXFontFamilyKey`` | Optional key of the {@link kAXFontTextAttribute} dictionary for the font family name in a <code>CFStringRef</code>. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXFontNameKey`` | Required key of the {@link kAXFontTextAttribute} dictionary for the font name in a <code>CFStringRef</code>. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXFontSizeKey`` | Required key of the {@link kAXFontTextAttribute} dictionary for the font size in a <code>CFNumberRef</code>. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXFontTextAttribute`` | A dictionary (a <code>CFDictionaryRef</code>) of two or more font keys. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXForegoundColorTextAttribute`` | - | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXForegroundColorTextAttribute`` | A <code>CGColorRef</code> value that describes the foreground color. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXLinkTextAttribute`` | An <code>AXUIElementRef</code> value used to access the object to which the specified range of text links. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXListItemIndexTextAttribute`` | A <code>CFNumberRef</code> value that indicates the line index. Each list item increments the index, even for unordered lists. The first item should have index 0. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXListItemLevelTextAttribute`` | A <code>CFNumberRef</code> value that indicates the indent level. Each sublist increments the level. The first item should have level 0. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXListItemPrefixTextAttribute`` | A <code>CFAttributedStringRef</code> value that indicates the prepended string of the list item. If the string is a common unicode character (e.g. a bullet •), return that unicode character. For lists with images before the text, return a reasonable label of the image. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXMarkedMisspelledTextAttribute`` | A <code>CFBooleanRef</code> value that indicates whether the text is visibly shown as misspelled | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXMisspelledTextAttribute`` | A <code>CFBooleanRef</code> value that indicates whether the text is misspelled. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXNaturalLanguageTextAttribute`` | A <code>CFStringRef</code> value that indicates the language in which the text will be spoken aloud by the system. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXReplacementStringTextAttribute`` | A <code>CFStringRef</code> value that indicates the string that will replace the text. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXShadowTextAttribute`` | A <code>CFBooleanRef</code> value that indicates whether the text displays shadow. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXStrikethroughColorTextAttribute`` | A <code>CGColorRef</code> value that describes the color of the strikethrough. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXStrikethroughTextAttribute`` | A <code>CFBooleanRef</code> value that indicates whether the text displays strikethrough. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXSuperscriptTextAttribute`` | A <code>CFNumberRef</code> value that indicates whether the text is superscript (value > 0) or subscript (value < 0). | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXUnderlineColorTextAttribute`` | A <code>CGColorRef</code> value that describes the color of the underlining. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXUnderlineTextAttribute`` | A <code>CFNumberRef</code> value that describes the underline style (see {@link //apple_ref/c/tdef/AXUnderlineStyle AXUnderlineStyle} for possible values). | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |
| ``kAXVisibleNameKey`` | Optional key of the {@link kAXFontTextAttribute} dictionary for the font display name in a <code>CFStringRef</code>. | 対象外 | `assistive-tech` attributed text の accessibility。window の中の文字列のためのもの。 |

### Accessibility の web content (160)

| 定数 | Apple の説明 | 状態 | WM の受け持ち |
|---|---|---|---|
| ``kAXARIAAtomicAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXARIAColumnCountAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXARIAColumnIndexAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXARIACurrentAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXARIALiveAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXARIAPosInSetAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXARIARelevantAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXARIARowCountAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXARIARowIndexAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXARIASetSizeAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXAccessKeyAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXActiveElementAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXActiveElementChangedNotification`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXApplicationAlertDialogSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXApplicationAlertSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXApplicationDialogSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXApplicationGroupSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXApplicationLogSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXApplicationMarqueeSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXApplicationStatusSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXApplicationTimerSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXAttributedStringForTextMarkerRangeParameterizedAttribute`` | The text in the range with style information applied as attributes. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXAudioSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXBoundsForTextMarkerRangeParameterizedAttribute`` | The screen-space bounding rectangle of the text in the range. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXBrailleLabelAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXBrailleRoleDescriptionAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXCaretBrowsingEnabledAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXCodeStyleGroupSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXConvertRelativeFrameParameterizedAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXCurrentStateChangedNotification`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDOMClassListAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDOMIdentifierAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDatetimeValueAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDefinitionSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDeleteStyleGroupSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDescribedByAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDetailsSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDidSpellCheckStringAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDocumentArticleSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDocumentMathSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDocumentNoteSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXDropEffectsAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXEditableAncestorAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXEmptyGroupSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXEndTextMarkerAttribute`` | The position immediately after the last character in the document. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXErrorMessageElementsAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXExpandedChangedNotification`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXExpandedTextValueAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXFieldsetSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXFileUploadButtonSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXFocusableAncestorAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXGrabbedAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXHasDocumentRoleAncestorAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXHasPopupAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXHasWebApplicationAncestorAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXHighestEditableAncestorAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXHighlightStringAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXImageMapRole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXIndexForTextMarkerParameterizedAttribute`` | The 0-based character index of the given marker. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXInlineTextAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXInsertStyleGroupSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXIntersectionWithSelectionRangeAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXInvalidAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXInvalidStatusChangedNotification`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXIsSuggestedDeletionStringAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXIsSuggestedInsertionStringAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXIsSuggestionStringAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXKeyShortcutsAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLandmarkBannerSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLandmarkComplementarySubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLandmarkContentInfoSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLandmarkMainSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLandmarkNavigationSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLandmarkRegionSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLandmarkSearchSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLayoutCompleteNotification`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLeftLineTextMarkerRangeForTextMarkerParameterizedAttribute`` | The range of the line at or immediately before the marker. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLeftWordTextMarkerRangeForTextMarkerParameterizedAttribute`` | The word the marker is on, looking left: the word containing the | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLengthForTextMarkerRangeParameterizedAttribute`` | The number of characters covered by the range, in UTF-16 code units. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLineForTextMarkerParameterizedAttribute`` | The 0-based index of the line containing the marker. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLineTextMarkerRangeForTextMarkerParameterizedAttribute`` | The range of the line containing the marker. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLinkUIElementsAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLiveRegionChangedNotification`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLiveRegionCreatedNotification`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLoadCompleteNotification`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLoadedAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXLoadingProgressAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathBaseAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathFenceOperatorSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathFencedCloseAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathFencedOpenAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathFencedSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathFractionDenominatorAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathFractionNumeratorAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathFractionSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathIdentifierSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathLineThicknessAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathMultiscriptSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathNumberSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathOperatorSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathOverAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathPostscriptsAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathPrescriptsAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathRootIndexAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathRootRadicandAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathRootSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathRowSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathSeparatorOperatorSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathSquareRootSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathSubscriptAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathSubscriptSuperscriptSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathSuperscriptAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathTableCellSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathTableRowSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathTableSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathTextSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathUnderAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMathUnderOverSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXMeterSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXNextLineEndTextMarkerForTextMarkerParameterizedAttribute`` | The position at the end of the line containing or following the | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXNextParagraphEndTextMarkerForTextMarkerParameterizedAttribute`` | The position at the end of the paragraph containing or following the | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXNextSentenceEndTextMarkerForTextMarkerParameterizedAttribute`` | The position at the end of the sentence containing or following the | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXNextTextMarkerForTextMarkerParameterizedAttribute`` | The next character position. Returns NULL at the end of the document. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXNextWordEndTextMarkerForTextMarkerParameterizedAttribute`` | The position at the end of the next word forward — the end of the | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXOwnsAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXParagraphTextMarkerRangeForTextMarkerParameterizedAttribute`` | The range of the paragraph containing the marker. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXPopupValueAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXPreventKeyboardDOMEventDispatchAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXPreviousLineStartTextMarkerForTextMarkerParameterizedAttribute`` | The position at the start of the line containing or preceding the | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXPreviousParagraphStartTextMarkerForTextMarkerParameterizedAttribute`` | The position at the start of the paragraph containing or preceding | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXPreviousSentenceStartTextMarkerForTextMarkerParameterizedAttribute`` | The position at the start of the sentence containing or preceding the | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXPreviousTextMarkerForTextMarkerParameterizedAttribute`` | The previous character position. Returns NULL at the start of the | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXPreviousWordStartTextMarkerForTextMarkerParameterizedAttribute`` | The position at the start of the previous word backward — the start | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXRightLineTextMarkerRangeForTextMarkerParameterizedAttribute`` | The range of the line at or immediately after the marker. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXRightWordTextMarkerRangeForTextMarkerParameterizedAttribute`` | The word the marker is on, looking right: the word containing the | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXRubyInlineSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXRubyTextSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXSelectedTextMarkerRangeAttribute`` | The current selection, or a zero-length range at the caret if there is | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXSentenceTextMarkerRangeForTextMarkerParameterizedAttribute`` | The range of the sentence containing the marker. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXStartTextMarkerAttribute`` | The position immediately before the first character in the document. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXStringForTextMarkerRangeParameterizedAttribute`` | The plain text contained in the range. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXStyleTextMarkerRangeForTextMarkerParameterizedAttribute`` | The largest range surrounding the marker over which the visual | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXSubscriptStyleGroupSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXSummarySubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXSuperscriptStyleGroupSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXTabPanelSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXTermSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXTextInputMarkedTextMarkerRangeAttribute`` | The range covering text that's been provisionally inserted by an input | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXTextMarkerForIndexParameterizedAttribute`` | The marker at the given character index. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXTextMarkerForPositionParameterizedAttribute`` | The marker at the visual position closest to the given screen-space | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXTextMarkerIsValidParameterizedAttribute`` | Whether the marker still refers to a meaningful position in the | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXTextMarkerRangeForLineParameterizedAttribute`` | The range of the line with the given 0-based index. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXTextMarkerRangeForUIElementParameterizedAttribute`` | The full range of text represented by an accessibility element. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXTextMarkerRangeForUnorderedTextMarkersParameterizedAttribute`` | A range whose start is the earlier of two markers in document order | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXTimeGroupSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXUIElementForTextMarkerParameterizedAttribute`` | The most-specific accessibility element containing the given position. | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXUserInterfaceTooltipSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXValueAutofillAvailableAttribute`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXVideoSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |
| ``kAXWebApplicationSubrole`` | - | 対象外 | `assistive-tech` web content の accessibility。native の window には現れない。 |

### SDK が宣言しない名前 (3)

| 名前 | 値 | 状態 | WM の受け持ち |
|---|---|---|---|
| `AXUtilityWindow` | `AXUtilityWindow` | SDK にはない | `Windows/WindowCatalog.swift` SDK は subrole を宣言しないが、utility window はこの値を出す。main window の操作を持てば tiled、持たなければ floating に追う。 |
| `kAXFocusedApplicationChangedNotification` | `AXFocusedApplicationChanged` | SDK にはないが system が出す | `Windows/WindowObserver.swift` SDK 27.2 の header にはないが、system-wide 要素はこれを出す。SDK が宣言する代替は kAXApplicationActivatedNotification、kAXApplicationDeactivatedNotification、NSWorkspace.didActivateApplicationNotification、NSWorkspace.didDeactivateApplicationNotification で、WM はどちらも受ける。 |
| `kAXFullScreenAttribute` | `AXFullScreen` | SDK にはない | `Engine/Engine.swift` `Windows/AXKernel.swift` `Windows/WindowCatalog.swift` SDK にはないが AppKit の window は出す。native fullscreen の判定に読むだけ。書き込みはしない。 |

### SDK が公開していない関数 (11)

| symbol | 用途 | 公開の代替 | WM の受け持ち |
|---|---|---|---|
| `CGSCopyManagedDisplaySpaces` | display ごとの Space の一覧。 | none | `Spaces/SpaceSight.swift` SLSCopyManagedDisplaySpaces の旧名。SDK に Space の id を返す公開の関数はない。公開にあるのは切替の通知 NSWorkspace.activeSpaceDidChangeNotification だけ。 |
| `CGSGetActiveSpace` | active な Space の id。 | none | `Spaces/SpaceSight.swift` SLSGetActiveSpace の旧名。SDK に Space の id を返す公開の関数はない。 |
| `CGSMainConnectionID` | SkyLight の connection id。Space を読む前の準備。 | none | `Spaces/SpaceSight.swift` CGSCopyManagedDisplaySpaces と同じ API 群の旧名。SLSMainConnectionID を先に探し、無ければこれに落ちる。どちらも SDK は宣言しない。 |
| `CGSSessionScreenIsLocked` | 画面が lock されているかの key。 | none | `Spaces/SessionSight.swift` CGSessionCopyCurrentDictionary は公開の関数で、kCGSessionOnConsoleKey は公開の key。この key だけ SDK が宣言しない。読めなければ lock されていないものとして扱う。 |
| `SLSCopyManagedDisplaySpaces` | display ごとの Space の一覧。 | none | `Spaces/SpaceSight.swift` dlsym で SkyLight から引き、見付からなければ nil。Space の id を返す公開の API は SDK 27.2 にない。 |
| `SLSGetActiveSpace` | active な Space の id。 | none | `Spaces/SpaceSight.swift` dlsym で SkyLight から引き、見付からなければ nil。Space の id を返す公開の API は SDK 27.2 にない。 |
| `SLSMainConnectionID` | SkyLight の connection id。Space と corner radius を読む前の準備。 | none | `Spaces/SpaceSight.swift` `Windows/AXKernel.swift` dlsym で SkyLight から引き、見付からなければ nil。 |
| `SLSWindowIteratorAdvance` | corner radius の query の iterator を進める。 | none | `Windows/AXKernel.swift` 5 つの symbol が揃って初めて query を組み、揃わなければ角落りの半径を測らない。他 app の window の corner radius を返す公開の API は SDK 27.2 にない。 |
| `SLSWindowIteratorGetCornerRadii` | window の corner radius を読む。 | none | `Windows/AXKernel.swift` 他 app の window の corner radius を返す公開の API は SDK 27.2 にない。NSViewCornerRadii と NSWindow.isOnActiveSpace は自分の window にだけ効く。読めなければ設定の cornerRadius で描く。 |
| `SLSWindowQueryResultCopyWindows` | corner radius の query の結果から iterator を取り出す。 | none | `Windows/AXKernel.swift` 他 app の window の corner radius を返す公開の API は SDK 27.2 にない。 |
| `SLSWindowQueryWindows` | window の一覧に corner radius の query を出す。 | none | `Windows/AXKernel.swift` 他 app の window の corner radius を返す公開の API は SDK 27.2 にない。 |

<!-- /apple-api-table -->
