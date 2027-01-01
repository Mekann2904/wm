import Foundation

public struct OverviewPlan {
    public var scale: Double = 0
    public var scrollable: Bool = false
    public var workspaceCards: [Box] = []

    public init(scale: Double = 0, scrollable: Bool = false, workspaceCards: [Box] = []) {
        self.scale = scale
        self.scrollable = scrollable
        self.workspaceCards = workspaceCards
    }
}

public struct ContentTransform {
    public var scale: Double = 0
    public var left: Double = 0
    public var top: Double = 0

    public init(scale: Double = 0, left: Double = 0, top: Double = 0) {
        self.scale = scale
        self.left = left
        self.top = top
    }
}

public struct ContentInsets {
    public var top: Double = 0
    public var right: Double = 0
    public var bottom: Double = 0
    public var left: Double = 0

    public init(top: Double = 0, right: Double = 0, bottom: Double = 0, left: Double = 0) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }
}

public enum OverviewModel {
    public struct SidebarLayout {
        public struct Slice {
            public let monitor: MonitorInfo
            public let frame: Box
            public let mini: Box
            public let scale: Double

            public init(monitor: MonitorInfo, frame: Box, mini: Box, scale: Double) {
                self.monitor = monitor
                self.frame = frame
                self.mini = mini
                self.scale = scale
            }
        }

        public let main: Box
        public let slices: [Slice]

        public init(main: Box, slices: [Slice]) {
            self.main = main
            self.slices = slices
        }
    }

    public static let defaultSidebarFraction: Double = 0.3

    public static func sidebarLayout(
        panelWidth: Double,
        panelHeight: Double,
        sidebarFraction: Double,
        presented: MonitorId,
        monitors: [MonitorInfo]
    ) -> SidebarLayout {
        let foreign = monitors.filter { $0.id != presented }
        let full = SidebarLayout(main: Box(width: panelWidth, height: panelHeight), slices: [])
        guard !foreign.isEmpty, panelWidth > 0, panelHeight > 0, sidebarFraction.isFinite else {
            return full
        }
        let fraction = min(max(sidebarFraction, 0), 0.6)
        let sidebarWidth = (panelWidth * fraction).rounded()
        let main = Box(x: 0, y: 0, width: panelWidth - sidebarWidth, height: panelHeight)
        let padding = 14.0
        let labelHeight = 20.0
        let count = Double(foreign.count)
        let sliceHeight = (panelHeight - padding * (count + 1)) / count
        var slices: [SidebarLayout.Slice] = []
        var y = padding
        for monitor in foreign {
            let frame = Box(
                x: panelWidth - sidebarWidth + padding,
                y: y,
                width: sidebarWidth - padding * 2,
                height: sliceHeight
            )
            let contentHeight = sliceHeight - labelHeight
            guard monitor.frame.width > 0, monitor.frame.height > 0,
                frame.width > 0, contentHeight > 0
            else {
                y += sliceHeight + padding
                continue
            }
            let scale = min(frame.width / monitor.frame.width, contentHeight / monitor.frame.height)
            let mini = Box(
                x: frame.x + (frame.width - monitor.frame.width * scale) / 2,
                y: y + labelHeight + (contentHeight - monitor.frame.height * scale) / 2,
                width: monitor.frame.width * scale,
                height: monitor.frame.height * scale
            )
            slices.append(SidebarLayout.Slice(monitor: monitor, frame: frame, mini: mini, scale: scale))
            y += sliceHeight + padding
        }
        return slices.isEmpty ? full : SidebarLayout(main: main, slices: slices)
    }

    public static func sidebarPointToLocal(_ point: Point, slice: SidebarLayout.Slice) -> Point? {
        guard slice.scale > 0, slice.mini.contains(point) else { return nil }
        return Point(
            x: (point.x - slice.mini.x) / slice.scale,
            y: (point.y - slice.mini.y) / slice.scale
        )
    }

    public static func sidebarRectFromLocal(_ box: Box, slice: SidebarLayout.Slice) -> Box {
        guard slice.scale > 0 else { return Box() }
        return Box(
            x: slice.mini.x + box.x * slice.scale,
            y: slice.mini.y + box.y * slice.scale,
            width: box.width * slice.scale,
            height: box.height * slice.scale
        )
    }

    public static func plan(
        _ outputWidth: Double,
        _ outputHeight: Double,
        _ workspaceCount: Int,
        _ activeWorkspace: Int,
        _ maximumScale: Double = 0.9
    ) -> OverviewPlan {
        var result = OverviewPlan()
        guard outputWidth > 0, outputHeight > 0, workspaceCount > 0 else { return result }

        let fitScale = 1.0 / Double(workspaceCount)
        result.scale = min(fitScale, maximumScale)
        result.scrollable = false

        let cardWidth = outputWidth * result.scale
        let cardHeight = outputHeight * result.scale
        let totalHeight = cardHeight * Double(workspaceCount)
        let left = (outputWidth - cardWidth) / 2.0
        let top = (outputHeight - totalHeight) / 2.0

        result.workspaceCards.reserveCapacity(workspaceCount)
        for index in 0..<workspaceCount {
            result.workspaceCards.append(
                Box(
                    x: left,
                    y: top + Double(index) * cardHeight,
                    width: cardWidth,
                    height: cardHeight
                )
            )
        }
        return result
    }

    public static func planContent(
        _ outputWidth: Double,
        _ outputHeight: Double,
        _ contentBounds: [Box],
        _ centeredWorkspace: Int,
        _ maximumScale: Double = 0.9
    ) -> OverviewPlan {
        var result = OverviewPlan()
        guard outputWidth > 0, outputHeight > 0, !contentBounds.isEmpty,
              maximumScale.isFinite, maximumScale > 0 else { return result }

        var logicalTotalHeight = 0.0
        var logicalMaximumWidth = 0.0
        for content in contentBounds {
            guard content.width > 0, content.height > 0 else { continue }
            logicalTotalHeight += content.height
            logicalMaximumWidth = max(logicalMaximumWidth, content.width)
        }
        guard logicalTotalHeight > 0, logicalMaximumWidth > 0 else { return result }

        let scale = min(
            maximumScale,
            outputWidth * maximumScale / logicalMaximumWidth,
            outputHeight / logicalTotalHeight
        )
        guard scale.isFinite, scale > 0 else { return result }
        let renderedTotalHeight = logicalTotalHeight * scale
        var top = (outputHeight - renderedTotalHeight) / 2.0
        result.workspaceCards.reserveCapacity(contentBounds.count)
        for content in contentBounds {
            guard content.width > 0, content.height > 0 else {
                result.workspaceCards.append(Box())
                continue
            }
            let width = content.width * scale
            let height = content.height * scale
            result.workspaceCards.append(
                Box(
                    x: (outputWidth - width) / 2.0,
                    y: top,
                    width: width,
                    height: height
                )
            )
            top += height
        }
        result.scrollable = false
        result.scale = scale
        return result
    }

    public static func transition(
        _ finalPlan: OverviewPlan,
        _ outputWidth: Double,
        _ outputHeight: Double,
        _ activeWorkspace: Int,
        _ progress: Double
    ) -> OverviewPlan {
        if finalPlan.workspaceCards.isEmpty { return finalPlan }

        let amount = min(max(progress, 0.0), 1.0)
        if amount >= 1.0 { return finalPlan }
        var result = finalPlan
        let active = min(max(activeWorkspace, 0), finalPlan.workspaceCards.count - 1)
        for index in result.workspaceCards.indices {
            let initial = Box(
                x: 0,
                y: Double(index - active) * outputHeight,
                width: outputWidth,
                height: outputHeight
            )
            let final = finalPlan.workspaceCards[index]
            result.workspaceCards[index] = Box(
                x: initial.x + (final.x - initial.x) * amount,
                y: initial.y + (final.y - initial.y) * amount,
                width: initial.width + (final.width - initial.width) * amount,
                height: initial.height + (final.height - initial.height) * amount
            )
        }
        result.scale = 1.0 + (finalPlan.scale - 1.0) * amount
        return result
    }

    public static func fitContent(
        _ workspaceCard: Box,
        _ workspaceHeight: Double,
        _ contentWidth: Double
    ) -> ContentTransform {
        if workspaceHeight <= 0 || contentWidth <= 0
            || workspaceCard.width <= 0 || workspaceCard.height <= 0
        {
            return ContentTransform()
        }

        let scale = min(
            workspaceCard.width / contentWidth,
            workspaceCard.height / workspaceHeight
        )
        return ContentTransform(
            scale: scale,
            left: workspaceCard.x + (workspaceCard.width - contentWidth * scale) / 2.0,
            top: workspaceCard.y + (workspaceCard.height - workspaceHeight * scale) / 2.0
        )
    }

    public static func contentCard(
        _ workspaceCard: Box,
        _ workspaceHeight: Double,
        _ contentWidth: Double,
        _ insets: ContentInsets
    ) -> Box {
        let paddedWidth = contentWidth + insets.left + insets.right
        let paddedHeight = workspaceHeight + insets.top + insets.bottom
        if paddedWidth <= 0 || paddedHeight <= 0
            || workspaceCard.width <= 0 || workspaceCard.height <= 0
        {
            return Box()
        }

        let scale = min(
            workspaceCard.width / paddedWidth,
            workspaceCard.height / paddedHeight
        )
        let left = workspaceCard.x + (workspaceCard.width - paddedWidth * scale) / 2.0
        let top = workspaceCard.y + (workspaceCard.height - paddedHeight * scale) / 2.0
        return Box(
            x: left + insets.left * scale,
            y: top + insets.top * scale,
            width: contentWidth * scale,
            height: workspaceHeight * scale
        )
    }

    public static func visualContentBox(
        _ contentLogicalBox: Box,
        _ currentLogicalBox: Box,
        _ currentVisualBox: Box
    ) -> Box {
        Box(
            x: contentLogicalBox.x + currentVisualBox.x - currentLogicalBox.x,
            y: contentLogicalBox.y + currentVisualBox.y - currentLogicalBox.y,
            width: currentVisualBox.width,
            height: currentVisualBox.height
        )
    }

    public static func mapContentBox(
        _ workspaceCard: Box,
        _ workspaceHeight: Double,
        _ contentWidth: Double,
        _ logicalBox: Box
    ) -> Box {
        let transform = fitContent(workspaceCard, workspaceHeight, contentWidth)
        return Box(
            x: transform.left + logicalBox.x * transform.scale,
            y: transform.top + logicalBox.y * transform.scale,
            width: logicalBox.width * transform.scale,
            height: logicalBox.height * transform.scale
        )
    }

    public static func unmapContentPoint(
        _ workspaceCard: Box,
        _ workspaceHeight: Double,
        _ contentWidth: Double,
        _ point: Point
    ) -> Point? {
        let transform = fitContent(workspaceCard, workspaceHeight, contentWidth)
        guard transform.scale > 0 else { return nil }

        let contentWidthRendered = contentWidth * transform.scale
        let contentHeightRendered = workspaceHeight * transform.scale
        let pointX = point.x - transform.left
        let pointY = point.y - transform.top
        guard pointX >= 0, pointX <= contentWidthRendered,
            pointY >= 0, pointY <= contentHeightRendered
        else { return nil }

        return Point(x: pointX / transform.scale, y: pointY / transform.scale)
    }
}

extension OverviewModel {
    /// A screen frame inside the tiling area, in the content coordinates the overview draws
    /// (the viewport offset applied, the area's origin removed).
    public static func contentBox(of frame: Box, in area: Box, viewport: Double) -> Box {
        Box(
            x: frame.x - area.x + viewport,
            y: frame.y - area.y,
            width: frame.width,
            height: frame.height
        )
    }
}
