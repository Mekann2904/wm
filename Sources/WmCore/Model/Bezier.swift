import Foundation

public struct BezierCurve {
    public static let bakedPoints = 255
    public static let defaultControlPoints = (
        (x: 0.0, y: 0.75),
        (x: 0.15, y: 1.0)
    )

    @usableFromInline
    internal var baked: ContiguousArray<(x: Double, y: Double)>

    public init(p1x: Double, p1y: Double, p2x: Double, p2y: Double) {
        var table = ContiguousArray<(x: Double, y: Double)>()
        table.reserveCapacity(Self.bakedPoints)
        let invN = 1.0 / Double(Self.bakedPoints)
        let c1x = 3.0 * p1x
        let c1y = 3.0 * p1y
        let c2x = 3.0 * p2x
        let c2y = 3.0 * p2y
        for i in 0..<Self.bakedPoints {
            let t = Double(i + 1) * invN
            let t2 = t * t
            let t3 = t2 * t
            let u = 1.0 - t
            let tu2 = t * u * u
            let t2u = t2 * u
            table.append((
                x: tu2 * c1x + t2u * c2x + t3,
                y: tu2 * c1y + t2u * c2y + t3
            ))
        }
        self.baked = table
    }

    private static let defaultCurve = BezierCurve(
        p1x: defaultControlPoints.0.x,
        p1y: defaultControlPoints.0.y,
        p2x: defaultControlPoints.1.x,
        p2y: defaultControlPoints.1.y
    )

    public static func `default`() -> BezierCurve {
        defaultCurve
    }

    @inlinable
    public func value(_ x: Double) -> Double {
        if x >= 1.0 { return 1.0 }
        if x <= 0.0 { return 0.0 }
        // The table starts at its first point in, not at the origin: before it, the curve is
        // the line from (0, 0) to that point.
        let first = baked[0]
        if x < first.x {
            return first.y * (x / first.x)
        }

        var index = 0
        var below = true
        var step = (Self.bakedPoints + 1) / 2
        while step > 0 {
            if below {
                index += step
            } else {
                index -= step
            }
            if index < 0 {
                index = 0
            } else if index > Self.bakedPoints - 1 {
                index = Self.bakedPoints - 1
            }
            below = baked[index].x < x
            step >>= 1
        }

        var lowerIndex = index
        if !below || index == Self.bakedPoints - 1 {
            lowerIndex = index - 1
        }
        if lowerIndex < 0 {
            lowerIndex = 0
        } else if lowerIndex > Self.bakedPoints - 2 {
            lowerIndex = Self.bakedPoints - 2
        }

        let lower = baked[lowerIndex]
        let upper = baked[lowerIndex + 1]
        let dx = upper.x - lower.x
        if dx <= 0 {
            return lower.y
        }

        let percent = (x - lower.x) / dx
        if percent.isNaN || percent.isInfinite {
            return lower.y
        }
        return lower.y + (upper.y - lower.y) * percent
    }
}

public enum Interpolation {
    @inlinable
    public static func lerp(_ from: Double, _ to: Double, _ amount: Double) -> Double {
        from + (to - from) * amount
    }

    @inlinable
    public static func box(_ from: Box, _ to: Box, _ amount: Double) -> Box {
        Box(
            x: lerp(from.x, to.x, amount),
            y: lerp(from.y, to.y, amount),
            width: from.width == to.width ? to.width : lerp(from.width, to.width, amount),
            height: from.height == to.height ? to.height : lerp(from.height, to.height, amount)
        )
    }
}
