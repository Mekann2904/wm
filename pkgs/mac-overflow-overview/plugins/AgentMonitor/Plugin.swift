import AppKit
import OverflowKit

public final class Feature: BarPlugin {
    private let monitor: CodingAgentMonitor
    private var sessions: [CodingAgentSession] = []
    private var dismissedTriagePids: Set<Int32> = []
    private var items: [WeakCardItem] = []

    public init(context: BarContext) {
        monitor = CodingAgentMonitor(remoteHosts: AgentMonitorSettings(context.settings).remoteHosts)
    }

    public func start() {
        monitor.onChange = { [weak self] sessions in
            self?.publish(sessions)
        }
        monitor.start()
    }

    public func stop() {
        monitor.stop()
    }

    public func makeItem(for slot: BarSlot) -> (any BarItem)? {
        guard slot == .leading else { return nil }
        let item = AgentCardsItem()
        item.sessions = sessions
        item.onPress = { [weak self] sessionIndex, button in
            self?.press(sessionIndex: sessionIndex, button: button)
        }
        items.append(WeakCardItem(item))
        items.removeAll { $0.value == nil }
        return item
    }

    private func publish(_ sessions: [CodingAgentSession]) {
        for session in sessions where session.state != .needsTriage {
            dismissedTriagePids.remove(session.pid)
        }
        self.sessions = sessions.filter {
            !($0.state == .needsTriage && dismissedTriagePids.contains($0.pid))
        }
        for item in items {
            item.value?.sessions = self.sessions
        }
    }

    private func press(sessionIndex: Int, button: BarPress) {
        guard sessions.indices.contains(sessionIndex) else { return }
        switch button {
        case .left: click(sessions[sessionIndex])
        case .right: dismiss(sessions[sessionIndex])
        }
    }

    private func click(_ session: CodingAgentSession) {
        switch CodingAgentDetection.cardClickAction(for: session) {
        case .openWorkdir(let cwd):
            KittyJump.launchWorkdir(cwd: cwd)
        case .focusLocalWindow(let pid):
            KittyJump.focusWindow(pid: pid)
        case .launchRemoteShell(let host):
            KittyJump.launchRemoteShell(host: host)
        case .dismissTriage:
            break
        case nil:
            break
        }
    }

    private func dismiss(_ session: CodingAgentSession) {
        guard case .dismissTriage(let pid)? = CodingAgentDetection.cardDismissAction(for: session)
        else { return }
        dismissedTriagePids.insert(pid)
        sessions = sessions.filter { !($0.state == .needsTriage && $0.pid == pid) }
        for item in items {
            item.value?.sessions = sessions
        }
        monitor.dismissTriage(pid: pid)
    }
}

private final class WeakCardItem {
    weak var value: AgentCardsItem?

    init(_ value: AgentCardsItem) {
        self.value = value
    }
}
