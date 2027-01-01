import AppKit
import Foundation
import WmCore

/// The overview: every workspace of a display as a strip of its windows' pictures, to
/// choose, drag and place with the pointer. The feature claims the overview role from the
/// kernel and answers its asks; without the claim it has no panels and its command fails.
public final class Feature: WmPlugin, OverviewPresenting {
    /// Safety fallback cadence while the overview is open (idle fingerprint check is ~1 us);
    /// layout, focus, and resize updates are also pushed immediately via `windowDecorations`.
    static let refreshInterval: CFTimeInterval = 0.05

    public static let commands: [PluginCommandSpec] = [
        Feature.make("overview <toggle|on|off>", on: Feature.self) { feature, arguments in
            feature.perform(arguments)
        }
    ]

    private var config: Config
    private(set) var coordinator: OverviewCoordinator?
    private var liveTimer: Timer?

    public init(context: PluginContext) {
        config = context.config
        guard let source = context.host.claim(overview: self) else { return }
        let coordinator = OverviewCoordinator(
            source: source, host: context.host, readConfig: { [weak self] in self?.config ?? Config() })
        coordinator.onOpennessChanged = { [weak self] open in self?.setLiveRefresh(open) }
        context.host.windowDecorations.observe { [weak coordinator] _ in
            coordinator?.scheduleEventRefresh()
        }
        self.coordinator = coordinator
    }

    public func start() {}

    public func stop() {
        coordinator?.close(immediate: true)
    }

    public func prewarm() {
        coordinator?.prewarm()
    }

    public func reload(context: PluginContext) {
        config = context.config
    }

    private func perform(_ arguments: [String]) -> Ipc.Response {
        guard let coordinator else {
            return .failure("overview: another feature holds the overview")
        }
        let action = arguments.first ?? "toggle"
        let opening = action == "on" || (action == "toggle" && !coordinator.isOpen)
        if opening, !PermissionBroker.request(.screenRecording) {
            PermissionBroker.presentGrantFlow(for: .screenRecording)
            return .failure(
                "overview requires Screen Recording permission; \(PermissionBroker.line(for: .screenRecording))"
                    + " (the pane and the app are open in Finder); retry once it is on"
            )
        }
        switch action {
        case "on":
            coordinator.open()
        case "off":
            coordinator.close()
        case "toggle":
            coordinator.toggle()
        default:
            return .failure("overview: expected toggle|on|off, got `\(action)`")
        }
        return .success()
    }

    /// Whether the live timer runs: from the moment the overview opens until it closes.
    var refreshesWhileOpen: Bool { liveTimer != nil }

    /// The timer that redraws an open overview at the refresh cadence, from the moment it
    /// opens until it closes.
    private func setLiveRefresh(_ open: Bool) {
        if open, liveTimer == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: Feature.refreshInterval, repeats: true) { [weak self] _ in
                guard let self, self.isOpen else { return }
                self.refresh()
            }
            RunLoop.main.add(timer, forMode: .common)
            liveTimer = timer
        } else if !open, let timer = liveTimer {
            timer.invalidate()
            liveTimer = nil
        }
    }
}

extension Feature {
    public var isOpen: Bool { coordinator?.isOpen ?? false }
    public var openedAt: CFAbsoluteTime? { coordinator?.openedAt }
    public var lastReveal: OverviewReveal? { coordinator?.lastReveal }

    public func close(immediate: Bool) { coordinator?.close(immediate: immediate) }
    public func refresh() { coordinator?.refresh() }
    public func contextWillChange(on monitor: MonitorId) { coordinator?.contextWillChange(on: monitor) }
    public func workspaceChanged(monitorID: MonitorId) { coordinator?.workspaceChanged(monitorID: monitorID) }
    public func captureFrameArrived(id: WindowId) { coordinator?.captureFrameArrived(id: id) }
    public func captureImageRefused() { coordinator?.captureImageRefused() }
}
