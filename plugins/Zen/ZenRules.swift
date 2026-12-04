import Foundation
import WmCore

/// Zen's pure rules: the centered box a workspace's solitary window takes.
enum ZenRules {
    static func valid(_ widthFraction: Double) -> Bool {
        0 < widthFraction && widthFraction <= 1
    }

    /// The work area less the outer gap: the area a zen box centers in, whatever the build reserves at an edge.
    static func area(of monitor: MonitorInfo, outerGap: Double) -> Box {
        monitor.workArea.insetBy(max(outerGap, 0))
    }

    static func targetBox(area: Box, widthFraction: Double) -> Box {
        let width = max(1, (area.width * widthFraction).rounded())
        return Box(
            x: (area.x + (area.width - width) / 2).rounded(),
            y: area.y.rounded(),
            width: width,
            height: max(1, area.height.rounded())
        )
    }

    static func show(_ value: Double) -> String {
        if value == value.rounded(), let whole = Int64(exactly: value) { return String(whole) }
        return String(value)
    }
}

struct ZenSettings {
    static let defaultWidthFraction = 0.6

    var widthFraction = defaultWidthFraction

    init(_ settings: PluginSettings) {
        widthFraction = settings.double("width-fraction", default: widthFraction)
        if !ZenRules.valid(widthFraction) {
            settings.fail("width-fraction", "= \(ZenRules.show(widthFraction)) is outside (0, 1]; the key keeps its default")
            widthFraction = Self.defaultWidthFraction
        }
    }
}
