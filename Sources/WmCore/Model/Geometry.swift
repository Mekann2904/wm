import Foundation

public struct Point: Equatable {
    public var x: Double = 0
    public var y: Double = 0

    @inlinable
    public init(x: Double = 0, y: Double = 0) {
        self.x = x
        self.y = y
    }
}

public struct Box: Equatable, Codable {
    public var x: Double = 0
    public var y: Double = 0
    public var width: Double = 0
    public var height: Double = 0

    @inlinable
    public init(x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    @inlinable
    public func contains(_ point: Point) -> Bool {
        point.x >= x && point.x < x + width && point.y >= y && point.y < y + height
    }
}

extension Box {
    @inlinable
    public func overlaps(_ other: Box) -> Bool {
        visibleWithinWidth(of: other)
            && height > 0 && other.height > 0
            && y < other.y + other.height
            && other.y < y + height
    }

    @inlinable
    public func visibleWithinWidth(of area: Box) -> Bool {
        width > 0 && area.width > 0 && x < area.x + area.width && x + width > area.x
    }

    @inlinable
    public func insetBy(_ amount: Double) -> Box {
        let width = max(0, width - 2 * amount)
        let height = max(0, height - 2 * amount)
        return Box(x: x + amount, y: y + amount, width: width, height: height)
    }

    @inlinable
    public func clamped(into area: Box) -> Box {
        Box(
            x: min(max(x, area.x), area.x + max(area.width - width, 0)),
            y: min(max(y, area.y), area.y + max(area.height - height, 0)),
            width: width,
            height: height
        )
    }

    /// The same frame, moved so that a strip of `strip` points stays inside `area` on every edge it
    /// hangs past. A frame narrower or shorter than the strip stays inside whole in that axis.
    @inlinable
    public func hangingInside(_ area: Box, strip: Double) -> Box {
        let strip = max(strip, 0)
        let keptX = min(strip, width)
        let keptY = min(strip, height)
        return Box(
            x: min(max(x, area.x + keptX - width), area.x + area.width - keptX),
            y: min(max(y, area.y + keptY - height), area.y + area.height - keptY),
            width: width,
            height: height
        )
    }
}
