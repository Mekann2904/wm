import Foundation
import WmCore
import WmDarwin
import WmKernel

extension SelfTest {
    mutating func permissionBrokerRules() {
        let host = PermissionHost.host(
            containingExecutable: "/Users/x/Applications/Home Manager Apps/wm-accessibility-host.app/Contents/MacOS/wm-accessibility-host"
        )
        check(
            host?.path == "/Users/x/Applications/Home Manager Apps/wm-accessibility-host.app",
            "the broker is the .app around the parent's executable, spaces kept"
        )
        check(host?.name == "wm-accessibility-host", "the broker's name is the bundle without .app")
        check(
            PermissionHost.host(containingExecutable: "/sbin/launchd") == nil,
            "a parent outside any bundle (launchd, a shell) is no broker"
        )
        check(
            PermissionHost.host(containingExecutable: "/nix/store/x-wm-0.1.0/bin/wm") == nil,
            "a daemon started directly names no broker"
        )
        check(
            PermissionHost.host(containingExecutable: "/X/Host.app/Contents/Frameworks/F.helper/Versions/A/F") == nil,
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
        check(
            PermissionBroker.line(for: .screenRecording).hasPrefix("screenRecording is missing: this daemon runs without a broker app"),
            "without the daemon's answers a line names no host app"
        )
        let system = (PermissionBroker.check, PermissionBroker.ask, PermissionBroker.describe, PermissionBroker.revealHostApp)
        defer {
            PermissionBroker.check = system.0
            PermissionBroker.ask = system.1
            PermissionBroker.describe = system.2
            PermissionBroker.revealHostApp = system.3
        }
        let guidance = PermissionBroker.line(for: .accessibility)
        PermissionHost.install()
        let installed = PermissionBroker.line(for: .accessibility)
        check(installed == guidance || installed.contains("accessibility is missing for "),
              "installed guidance names the broker or keeps the unhosted fallback")
        PermissionBroker.check = { _ in false }
        PermissionBroker.ask = { $0 == .screenRecording }
        PermissionBroker.describe = { "\($0.rawValue) from the script" }
        check(
            PermissionBroker.request(.screenRecording) && !PermissionBroker.request(.accessibility)
                && PermissionBroker.line(for: .accessibility) == "accessibility from the script",
            "installed answers decide what a plugin is told and what it is granted"
        )
    }
}
