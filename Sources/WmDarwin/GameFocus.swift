import AppKit
import WmCore

package final class GameFocus {
    private var handoff: (source: NSRunningApplication, window: WindowId?, target: NSRunningApplication)?

    package init() {}

    package static func target(in windows: [CGWindowSnapshot], owner: (pid_t) -> WineProcess?) -> CGWindowSnapshot? {
        var steam: CGWindowSnapshot?
        for window in windows where window.layer == 0 {
            switch owner(window.pid) {
            case .game: return window
            case .steam where window.onScreen && steam == nil: steam = window
            default: continue
            }
        }
        return steam
    }

    package func toggle(previous: WindowRecord?, focus: (WindowId, pid_t) -> Ipc.Response?) -> Ipc.Response {
        guard let front = NSWorkspace.shared.frontmostApplication else {
            return .failure("focus game: no foreground application")
        }
        if let handoff, handoff.target == front, !handoff.source.isTerminated {
            if let id = handoff.window, let response = focus(id, handoff.source.processIdentifier) {
                return response
            }
            return raise(handoff.source)
        }
        if WindowClassification.wineProcess(pid: front.processIdentifier) == .game {
            guard let previous, let app = NSRunningApplication(processIdentifier: previous.pid), app != front else {
                return .failure("focus game: no previous application")
            }
            return focus(previous.windowID, previous.pid) ?? raise(app)
        }
        guard let windows = AXKernel.windowList(),
            let window = Self.target(in: windows, owner: WindowClassification.wineProcess),
            let app = NSRunningApplication(processIdentifier: window.pid), app != front
        else { return .failure("focus game: no other Steam game or client window") }
        let response = focus(window.id, window.pid) ?? raise(app)
        if response.ok {
            let sourceID = previous?.pid == front.processIdentifier ? previous?.windowID : nil
            handoff = (front, sourceID, app)
        }
        return response
    }

    private func raise(_ app: NSRunningApplication) -> Ipc.Response {
        let element = WindowElements.applicationElement(pid: app.processIdentifier)
        let result = AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        return result == .success ? .success() : .failure("focus game: activation failed (\(result.rawValue))")
    }
}
