protocol OverviewPresenting: AnyObject {
    var isOpen: Bool { get }
    func close(immediate: Bool)
    func refresh()
    func contextWillChange(on monitor: MonitorId)
    func workspaceChanged(monitorID: MonitorId)
}

protocol ActiveBorderPresenting: AnyObject {
    func stop()
    func hideNow()
    func noteAppearanceChanged()
    func noteExternalFrameChange(_ id: WindowId)
}
