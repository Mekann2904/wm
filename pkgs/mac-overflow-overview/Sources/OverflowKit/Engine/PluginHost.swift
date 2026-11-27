import Foundation
protocol InputExtensionClaiming: AnyObject {
    func claim(inputExtension: any InputExtension) -> Bool
}

public final class PluginCommands {
    private var specs: [String: PluginCommandSpec] = [:]

    public init() {}

    @discardableResult public func add(_ command: PluginCommandSpec) -> Bool {
        guard specs[command.name] == nil else { return false }
        specs[command.name] = command
        return true
    }

    public func command(named name: String) -> PluginCommandSpec? {
        specs[name]
    }
}

extension Engine: PluginHost {
    public var monitors: [MonitorInfo] { store.monitors }

    public var records: [WindowId: WindowRecord] { catalog.records }

    public var floatingWindowIDs: Set<WindowId> {
        get { catalog.floatingWindowIDs }
        set { catalog.floatingWindowIDs = newValue }
    }

    public func workspaces(for monitor: MonitorId) -> [Workspace] {
        store.workspaces(for: monitor)
    }

    public func activeWorkspace(for monitor: MonitorId) -> Workspace? {
        store.activeWorkspace(for: monitor)
    }

    public func claim(layoutExtension entry: any LayoutExtension) -> Bool {
        guard layoutExtension == nil else {
            let line = "[mac-overflow-overview] \(type(of: entry)) cannot claim the layout extension; it has an owner\n"
            FileHandle.standardError.write(Data(line.utf8))
            return false
        }
        layoutExtension = entry
        return true
    }

    public func claim(inputExtension entry: any InputExtension) -> Bool {
        input?.claim(inputExtension: entry) ?? false
    }

    @discardableResult public func add(command: PluginCommandSpec) -> Bool {
        commands.add(command)
    }

    public func parkFrame(
        windowSize: (width: Double, height: Double),
        monitor: MonitorInfo,
        corner: ParkCorner? = nil
    ) -> Box {
        parker.parkedFrame(
            windowSize: windowSize,
            monitor: monitor,
            corner: corner ?? ParkCorner.parkingCorner(for: monitor, monitors: store.monitors)
        )
    }

    public func noteWallpaperApplied(_ url: URL) {
        backgroundChanged.send(url)
    }
}
