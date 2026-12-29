@testable import Launcher
import Cocoa

enum ThemeSelfTest {
    static func run() -> Int32 {
        var failures = 0

        func check(_ condition: Bool, _ label: String) {
            if condition {
                print("[PASS] \(label)")
            } else {
                failures += 1
                print("[FAIL] \(label)")
            }
        }

        // Walker resources/themes/default at the pinned rev.
        check(
            launcherWidth == 600,
            "panel width maps layout.xml width-request 600px to 600pt"
        )
        check(
            contentInset == 20 && panelCornerRadius == 20,
            "box padding and radius map .box-wrapper 20px to 20pt"
        )
        check(
            iconSize == 32,
            "icons map Walker's large icon size 32px to 32pt"
        )
        check(
            rowHeight == 2 * 10 + 32,
            "row height maps .item-box padding 10px around a 32px icon"
        )

        return Int32(failures)
    }
}
