@testable import WmCore
import Foundation

extension SelfTest {
    mutating func permissionBrokerRules() {
        let host = PermissionBroker.host(
            containingExecutable: "/Users/x/Applications/Home Manager Apps/wm-accessibility-host.app/Contents/MacOS/wm-accessibility-host"
        )
        check(
            host?.path == "/Users/x/Applications/Home Manager Apps/wm-accessibility-host.app",
            "the broker is the .app around the parent's executable, spaces kept"
        )
        check(host?.name == "wm-accessibility-host", "the broker's name is the bundle without .app")
        check(
            PermissionBroker.host(containingExecutable: "/sbin/launchd") == nil,
            "a parent outside any bundle (launchd, a shell) is no broker"
        )
        check(
            PermissionBroker.host(containingExecutable: "/nix/store/x-wm-0.1.0/bin/wm") == nil,
            "a daemon started directly names no broker"
        )
        check(
            PermissionBroker.host(containingExecutable: "/X/Host.app/Contents/Frameworks/F.helper/Versions/A/F") == nil,
            "a helper inside a framework is not the host's own executable"
        )
        check(
            PermissionBroker.Permission.screenRecording.paneURL?.absoluteString.hasSuffix("Privacy_ScreenCapture") == true,
            "the Screen Recording grant flow opens its own pane"
        )
        check(
            PermissionBroker.Permission.accessibility.paneURL?.absoluteString.hasSuffix("Privacy_Accessibility") == true,
            "the Accessibility grant flow opens its own pane"
        )
    }
}
