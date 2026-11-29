import OverflowKit

struct ActiveBorderSettings {
    static let defaultGlowRadius = 10.0

    var glowColor = ""
    var glowRadius = defaultGlowRadius

    init(_ settings: PluginSettings) {
        glowColor = settings.string("glow-color", default: glowColor)
        if !glowColor.isEmpty, Config.rgbaHex(glowColor) == nil {
            settings.fail(
                "glow-color",
                "`glow-color` = `\(glowColor)` is not a #rrggbb or #rrggbbaa color; the key keeps its default"
            )
            glowColor = ""
        }
        glowRadius = settings.double("glow-radius", default: glowRadius)
        if glowRadius < 0 {
            settings.fail(
                "glow-radius",
                "`glow-radius` = \(glowRadius) is below 0; the key keeps its default"
            )
            glowRadius = Self.defaultGlowRadius
        }
    }
}
