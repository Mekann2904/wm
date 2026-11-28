import OverflowKit

struct WallpaperSettings {
    var directory = ""

    init(_ settings: PluginSettings) {
        directory = settings.string("directory", default: "")
        if !directory.isEmpty, !(directory.hasPrefix("/") || directory.hasPrefix("~")) {
            settings.fail(
                "directory",
                "= `\(directory)` is not an absolute path or a ~ path; the plugin keeps its default"
            )
            directory = ""
        }
    }
}
