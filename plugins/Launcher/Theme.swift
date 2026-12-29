import Cocoa

// Walker's upstream default theme (Kanagawa palette), mapped 1:1 from the
// GTK CSS pixel values to AppKit points. CSS px and points are the same
// logical unit: AppKit already multiplies by the Retina backing scale, so
// halving the CSS values "for 2x" renders the panel at half size (the
// original Retina bug this file once had). Reference: walker
// resources/themes/default at the pinned rev — layout.xml width-request
// 600px, .box-wrapper padding 20px / border-radius 20px, .item-box padding
// 10px around 32px large icons, .keybinds font-size 12px.
let launcherWidth: CGFloat = 600
let rowHeight: CGFloat = 52
let iconSize: CGFloat = 32
let maxVisibleRows = 7
let searchRowHeight: CGFloat = 40
let contentInset: CGFloat = 20
let searchListGap: CGFloat = 10
let footerHeight: CGFloat = 56
let panelBottomInset: CGFloat = 20
let panelCornerRadius: CGFloat = 20

// After this many seconds the cached scan is refreshed in the background on
// the next open. Newly installed apps therefore appear without the open path
// ever blocking on I/O.
let scanStalenessInterval: TimeInterval = 30

// Humans perceive ~100ms as instantaneous. The whole keypress-to-paint path
// is budgeted below that: synchronous open work stays in single-digit ms so
// the fade (easeOut: clearly readable within its first ~30ms) completes in
// 80ms with headroom to spare.
let openAnimationDuration: TimeInterval = 0.08

// Exact colors from Walker's upstream default theme CSS.
let windowColor = NSColor(srgbRed: 0.122, green: 0.122, blue: 0.157, alpha: 1) // #1f1f28
let searchColor = NSColor(srgbRed: 0.145, green: 0.145, blue: 0.184, alpha: 1)
let accentColor = NSColor(srgbRed: 0.329, green: 0.329, blue: 0.427, alpha: 1) // #54546d
let selectionColor = accentColor.withAlphaComponent(0.25)
let labelColor = NSColor(srgbRed: 0.949, green: 0.925, blue: 0.737, alpha: 1)
