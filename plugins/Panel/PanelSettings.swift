import WmCore

/// One slot of the panel: a table `[plugin.panel.app.<n>]`, in file order.
struct PanelApp: Equatable {
    var bundleIdentifier = ""
    var ownerName = ""
    var titleContains = ""
    var launchArgument = ""
}

/// The panel's settings: `[plugin.panel]`, which a file written before the plugin read its own
/// section spells `[panel]`, and its `app` tables.
struct PanelSettings: Equatable {
    var apps: [PanelApp] = []
    var widthFraction: Double = 0.25
    var width: Double = 420

    init(apps: [PanelApp] = [], widthFraction: Double = 0.25, width: Double = 420) {
        self.apps = apps
        self.widthFraction = widthFraction
        self.width = width
    }

    /// Reads the plugin's section. A number out of range keeps its default and is reported; a
    /// table that names no app is reported at its header and dropped.
    init(_ settings: PluginSettings) {
        widthFraction = settings.double("width-fraction", default: widthFraction, in: 0...0.6)
        width = settings.double("width", default: width, in: 160...4096)
        apps = settings.tables(under: "app").compactMap { table in
            var app = PanelApp()
            app.bundleIdentifier = table.string("bundle-identifier", default: "")
            app.ownerName = table.string("owner-name", default: "")
            app.titleContains = table.string("title-contains", default: "")
            app.launchArgument = table.string("launch-argument", default: "")
            guard !app.bundleIdentifier.isEmpty || !app.ownerName.isEmpty else {
                table.reject("the section has no app matcher (bundle-identifier or owner-name); the slot is dropped")
                return nil
            }
            return app
        }
    }
}
