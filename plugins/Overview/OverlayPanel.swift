import AppKit
import CoreGraphics
import Foundation

import WmCore

import WmWidgets

final class OverlayPanel: NSPanel {
    private weak var coordinator: OverviewCoordinator?
    private let monitorID: MonitorId

    init(coordinator: OverviewCoordinator, monitorID: MonitorId) {
        self.coordinator = coordinator
        self.monitorID = monitorID

        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        ignoresMouseEvents = false
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // The overlay shows SDR content only; an extended-range backing store on the built-in
        // display would cost 16 MB per panel and run every draw through the RGBAf16 paths.
        colorSpace = .sRGB

        let view = OverlayView(coordinator: coordinator, monitorID: monitorID)
        contentView = view
    }

    override var canBecomeKey: Bool { true }

    func resetTransientState() {
        (contentView as? OverlayView)?.resetInteraction()
    }
}

struct OverviewDragGesture {
    private(set) var startPoint: Point?
    private(set) var currentPoint: Point?

    mutating func begin(at point: Point) {
        startPoint = point
        currentPoint = point
    }

    mutating func move(to point: Point) {
        currentPoint = point
    }

    mutating func reset() {
        startPoint = nil
        currentPoint = nil
    }

    func shouldDrop(at releasePoint: Point, threshold: Double = 4) -> Bool {
        guard let startPoint else { return false }
        return abs(startPoint.x - releasePoint.x) > threshold
            || abs(startPoint.y - releasePoint.y) > threshold
    }
}

final class OverlayView: NSView {
    private weak var coordinator: OverviewCoordinator?
    private let monitorID: MonitorId
    private var dragWindowID: WindowId?
    private var dragGesture = OverviewDragGesture()
    private var drawingHeld = false
    private final class PendingBackdrop {
        let key: OverviewAppearance.BackdropCache.Key
        let group = DispatchGroup()
        var bitmap: CGImage?

        init(key: OverviewAppearance.BackdropCache.Key) {
            self.key = key
        }
    }

    private static let backdropQueue = DispatchQueue(
        label: "wm.overview.backdrop",
        qos: .userInteractive
    )
    private var backdrop = OverviewAppearance.BackdropCache()
    private var pendingBackdrop: PendingBackdrop?

    init(coordinator: OverviewCoordinator, monitorID: MonitorId) {
        self.coordinator = coordinator
        self.monitorID = monitorID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contentsFormat = .RGBA8Uint
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("OverlayView is created programmatically")
    }

    func resetInteraction() {
        dragWindowID = nil
        dragGesture.reset()
    }

    /// CoreAnimation keeps what the view last drew, images included, until the view draws again:
    /// nine seconds after a close the last thumbnails still held 7.8 MB and the draw ops 4 MB. One
    /// empty draw right after the close lets them go; the panel is at alpha 0 and goes out at once.
    func forgetDrawing() {
        pendingBackdrop = nil
        drawingHeld = true
        needsDisplay = true
        displayIfNeeded()
        drawingHeld = false
        backdrop.release()
    }

    /// Warms the system font and CoreText text metrics off the first open's critical path so
    /// drawing multi-display sidebar labels does not stall the first reveal.
    static func prewarmTextMetrics() {
        _ = ("Display 1" as NSString).size(withAttributes: sidebarLabelAttributes)
    }

    /// Starts composing the Retina backdrop off the main thread at `open()` so it runs in parallel
    /// with window captures and is ready to blit by the time the reveal gate passes.
    func precomposeBackdrop(image: CGImage?, progress: Double) {
        guard let image, bounds.size.width > 0, bounds.size.height > 0 else { return }
        let key = OverviewAppearance.BackdropCache.Key(
            picture: image,
            size: bounds.size,
            scale: window?.backingScaleFactor ?? 1,
            opacity: OverviewAppearance.backdropOpacity(progress: progress)
        )
        guard backdrop.key != key, pendingBackdrop?.key != key else { return }
        // Fast path: 1:1 sRGB BGRA wallpapers resolve zero-copy synchronously without
        // dispatching a background thread or allocating a 16 MB duplicate bitmap.
        if let direct = OverviewAppearance.BackdropCache.directBackdrop(key) {
            pendingBackdrop = nil
            backdrop.adopt(key: key, bitmap: direct, zeroCopy: true)
            return
        }
        let pending = PendingBackdrop(key: key)
        pending.group.enter()
        pendingBackdrop = pending
        Self.backdropQueue.async {
            pending.bitmap = autoreleasepool {
                OverviewAppearance.BackdropCache.composeBackdrop(key)
            }
            pending.group.leave()
        }
    }

    private static let placeholderFillColor = NSColor(calibratedWhite: 0.75, alpha: 0.15).cgColor
    private static let ghostFillColor = NSColor.white.withAlphaComponent(0.2).cgColor
    private static let sidebarStrokeColor = NSColor.white.withAlphaComponent(0.12).cgColor
    private static let sidebarLabelAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
        .foregroundColor: NSColor.labelColor.withAlphaComponent(0.85),
    ]
    private var cachedSidebarBg: (hex: String, color: CGColor)?

    private func sidebarBackgroundColor(_ hex: String) -> CGColor {
        if let cached = cachedSidebarBg, cached.hex == hex { return cached.color }
        let color: CGColor
        if let c = Config.rgbaHex(hex) {
            color = NSColor(
                srgbRed: CGFloat(c.red),
                green: CGFloat(c.green),
                blue: CGFloat(c.blue),
                alpha: 0.92
            ).cgColor
        } else {
            color = NSColor.black.withAlphaComponent(0.85).cgColor
        }
        cachedSidebarBg = (hex, color)
        return color
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard !drawingHeld else { return }
        guard let coordinator else { return }
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        drawDesktopBackground(context: context, progress: coordinator.progress)

        guard let plan = coordinator.plan(for: monitorID) else { return }
        guard let currentPlan = coordinator.currentPlan(for: monitorID) else { return }

        let progress = CGFloat(coordinator.progress)
        let centeredIndex = coordinator.centeredCardIndex(for: monitorID, in: plan.workspaces)
        let activePreview = coordinator.activePreviewID(for: monitorID)

        for (index, workspace) in plan.workspaces.enumerated() {
            guard currentPlan.workspaceCards.indices.contains(index) else { continue }
            let card = currentPlan.workspaceCards[index]
            guard needsToDraw(CGRect(x: card.x, y: card.y, width: card.width, height: card.height)) else {
                continue
            }

            drawWindows(
                workspace: workspace,
                index: index,
                card: card,
                plan: plan,
                activePreviewID: activePreview,
                context: context
            )
        }

        for slice in coordinator.sidebarSlices(for: monitorID) {
            let frame = slice.frame
            guard needsToDraw(CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)) else {
                continue
            }
            drawSidebarSlice(slice, context: context)
        }

        if let centeredIndex,
            currentPlan.workspaceCards.indices.contains(centeredIndex) {
            let card = currentPlan.workspaceCards[centeredIndex]
            let cardRect = CGRect(x: card.x, y: card.y, width: card.width, height: card.height)
            let radius = min(12, card.width * 0.03, card.height * 0.03)
            let path = CGPath(
                roundedRect: cardRect,
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
            context.setStrokeColor(
                NSColor.controlAccentColor.withAlphaComponent(0.45 * progress).cgColor
            )
            context.setLineWidth(2)
            context.addPath(path)
            context.strokePath()
        }

        let backingScale = max(window?.backingScaleFactor ?? 1, 1)
        if let selection = coordinator.selection, dragWindowID == nil,
            let placement = coordinator.overviewPlacement(for: selection)
        {
            let frame = placement.frame
            let rect = OverviewAppearance.pixelAlignedRect(
                CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height),
                backingScale: backingScale
            )
            BorderDrawing.drawBorder(
                coordinator.config.border,
                active: true,
                radius: coordinator.source.cornerRadius(for: selection),
                scale: placement.scale,
                in: context,
                rect: rect
            )
        }
        if let dragWindowID, let dragPoint = dragGesture.currentPoint,
            coordinator.placementPreview == nil
        {
            let placement = coordinator.overviewPlacement(for: dragWindowID)
            let size = placement?.frame ?? Box(width: 120, height: 80)
            let ghostRect = OverviewAppearance.pixelAlignedRect(
                CGRect(
                    x: dragPoint.x - size.width / 2,
                    y: dragPoint.y - size.height / 2,
                    width: size.width,
                    height: size.height
                ),
                backingScale: backingScale
            )
            let dragged = coordinator.source.capture(of: dragWindowID)
            // One ask, one lock: withImage answers nil for a card that holds no picture. (Dec 18)
            if dragged?.withImage({ image -> Void in
                context.saveGState()
                context.clip(to: ghostRect)
                context.translateBy(x: ghostRect.minX, y: ghostRect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.setAlpha(0.7)
                context.interpolationQuality = OverviewAppearance.cardInterpolation(
                    imageWidth: image.width,
                    imageHeight: image.height,
                    rect: ghostRect,
                    backingScale: backingScale
                )
                context.draw(
                    image,
                    in: CGRect(x: 0, y: 0, width: ghostRect.width, height: ghostRect.height)
                )
                context.restoreGState()
            }) == nil {
                context.setFillColor(Self.ghostFillColor)
                context.fill(ghostRect)
            }
            BorderDrawing.drawBorder(
                coordinator.config.border,
                active: true,
                radius: coordinator.source.cornerRadius(for: dragWindowID),
                scale: placement?.scale ?? 1,
                in: context,
                rect: ghostRect
            )
        }
    }

    private func drawDesktopBackground(context: CGContext, progress: Double) {
        let image = window?.screen.flatMap { coordinator?.desktopImage(for: $0) }
        let key = OverviewAppearance.BackdropCache.Key(
            picture: image,
            size: bounds.size,
            scale: window?.backingScaleFactor ?? 1,
            opacity: OverviewAppearance.backdropOpacity(progress: progress)
        )
        if backdrop.key != key {
            if let pending = pendingBackdrop, pending.key == key {
                pending.group.wait()
                backdrop.adopt(key: key, bitmap: pending.bitmap)
                pendingBackdrop = nil
            } else {
                pendingBackdrop = nil
                backdrop.update(to: key)
            }
        }
        backdrop.draw(in: bounds, context: context)
    }

    private func drawSidebarSlice(
        _ slice: OverviewModel.SidebarLayout.Slice,
        context: CGContext
    ) {
        guard let coordinator else { return }
        let frame = CGRect(
            x: slice.frame.x, y: slice.frame.y,
            width: slice.frame.width, height: slice.frame.height
        )
        let path = CGPath(roundedRect: frame, cornerWidth: 10, cornerHeight: 10, transform: nil)
        let fillColor = sidebarBackgroundColor(coordinator.config.overviewSidebarBackground)
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.setFillColor(fillColor)
        context.fill(frame)
        context.restoreGState()
        context.setStrokeColor(Self.sidebarStrokeColor)
        context.setLineWidth(1)
        context.addPath(path)
        context.strokePath()

        let ordinal = (coordinator.host.monitors.firstIndex { $0.id == slice.monitor.id } ?? 0) + 1
        let label = "Display \(ordinal)" as NSString
        let size = label.size(withAttributes: Self.sidebarLabelAttributes)
        label.draw(
            at: NSPoint(
                x: frame.midX - size.width / 2,
                y: slice.frame.y + (20 - size.height) / 2
            ),
            withAttributes: Self.sidebarLabelAttributes
        )

        guard let plan = coordinator.plan(for: slice.monitor.id),
            let current = coordinator.currentPlan(for: slice.monitor.id)
        else { return }
        // One read a slice: it asks for the pointer, and every window box wanted it.
        let activePreviewID = coordinator.activePreviewID(for: slice.monitor.id)
        for (index, card) in current.workspaceCards.enumerated() {
            guard plan.workspaces.indices.contains(index) else { continue }
            let miniCard = OverviewModel.sidebarRectFromLocal(card, slice: slice)
            drawWindows(
                workspace: plan.workspaces[index],
                index: index,
                card: miniCard,
                plan: plan,
                activePreviewID: activePreviewID,
                context: context
            )
        }
        if let centered = coordinator.centeredCardIndex(for: slice.monitor.id, in: plan.workspaces),
            current.workspaceCards.indices.contains(centered)
        {
            let card = OverviewModel.sidebarRectFromLocal(current.workspaceCards[centered], slice: slice)
            let cardRect = CGRect(x: card.x, y: card.y, width: card.width, height: card.height)
            let radius = min(12, card.width * 0.03, card.height * 0.03)
            let highlight = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor)
            context.setLineWidth(1.5)
            context.addPath(highlight)
            context.strokePath()
        }
    }

    private func drawWindows(
        workspace: OverviewWorkspace,
        index: Int,
        card: Box,
        plan: OverviewCoordinator.MonitorPlan,
        activePreviewID active: WindowId?,
        context: CGContext
    ) {
        guard let coordinator else { return }
        let area = coordinator.source.tilingArea(for: plan.monitor)
        let height = area.height
        let borderConfig = coordinator.config.border
        let backingScale = max(window?.backingScaleFactor ?? 1, 1)
        let plannedContentWidth = { (geometry: Geometry) -> Double in
            max(geometry.contentWidth, area.width)
        }

        func drawBox(_ logical: Box, id: WindowId, transform: ContentTransform) {
            let mappedWidth = logical.width * transform.scale
            let rect = OverviewAppearance.pixelAlignedRect(
                CGRect(
                    x: transform.left + logical.x * transform.scale,
                    y: transform.top + logical.y * transform.scale,
                    width: mappedWidth,
                    height: logical.height * transform.scale
                ),
                backingScale: backingScale
            )

            let capture = coordinator.source.capture(of: id)
            // One ask, one lock per card: withImage answers nil for a card that holds no picture. (Dec 18)
            if capture?.withImage({ image -> Void in
                context.saveGState()
                context.clip(to: rect)
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.interpolationQuality = OverviewAppearance.cardInterpolation(
                    imageWidth: image.width,
                    imageHeight: image.height,
                    rect: rect,
                    backingScale: backingScale
                )
                context.draw(
                    image,
                    in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height)
                )
                context.restoreGState()
            }) == nil {
                context.setFillColor(Self.placeholderFillColor)
                context.fill(rect)
            }
            BorderDrawing.drawBorder(
                borderConfig,
                active: active == id,
                radius: coordinator.source.cornerRadius(for: id),
                scale: logical.width > 0 ? mappedWidth / logical.width : 1,
                in: context,
                rect: rect
            )
        }

        func drawPreviewFrame(_ logical: Box, transform: ContentTransform) {
            let rect = CGRect(
                x: transform.left + logical.x * transform.scale,
                y: transform.top + logical.y * transform.scale,
                width: logical.width * transform.scale,
                height: logical.height * transform.scale
            )
            let accent = BorderDrawing.color(borderConfig.activeColor)
                ?? .controlAccentColor
            context.setFillColor(accent.withAlphaComponent(0.16).cgColor)
            context.fill(rect)
            context.setStrokeColor(accent.withAlphaComponent(0.95).cgColor)
            context.setLineWidth(4)
            context.stroke(rect)
        }

        let workspaceTransform = OverviewModel.fitContent(card, height, workspace.contentWidth)

        func drawFloating(excluding excluded: WindowId?) {
            for (id, box) in workspace.floatingBoxes where id != excluded {
                drawBox(box, id: id, transform: workspaceTransform)
            }
        }

        func drawMaximized(excluding excluded: WindowId?) {
            guard let pinned = workspace.pinned,
                pinned != excluded,
                let box = workspace.tiledBoxes[pinned]
            else { return }
            drawBox(box, id: pinned, transform: workspaceTransform)
        }

        func drawPlannedMaximized(
            monitor: MonitorInfo,
            workspaceIndex: Int,
            viewport: Double,
            excluding excluded: WindowId?,
            transform: ContentTransform
        ) {
            guard let pinned = coordinator.source.pinnedFrame(monitor: monitor.id, workspaceIndex: workspaceIndex),
                pinned.pin.window != excluded
            else { return }
            let box = OverviewModel.contentBox(of: pinned.frame, in: area, viewport: viewport)
            drawBox(box, id: pinned.pin.window, transform: transform)
        }

        if let preview = coordinator.placementPreview {
            let isDestination = preview.destinationMonitor == plan.monitor.id
                && preview.destinationWorkspaceIndex == workspace.workspaceIndex
            let isSource = preview.sourceMonitor == plan.monitor.id
                && preview.sourceWorkspaceIndex == workspace.workspaceIndex
            let source = coordinator.source

            if isDestination, preview.tiledDrag {
                let geometry = source.layoutGeometry(preview.destinationState, monitor: plan.monitor)
                let contentWidth = plannedContentWidth(geometry)
                let plannedTransform = OverviewModel.fitContent(card, height, contentWidth)
                let destinationPinned = coordinator.host.layoutPin(
                    monitor: plan.monitor.id,
                    workspaceIndex: workspace.workspaceIndex
                )?.window
                for (id, box) in geometry.boxes
                where id != preview.draggedID && id != destinationPinned {
                    drawBox(box, id: id, transform: plannedTransform)
                }
                drawPlannedMaximized(
                    monitor: plan.monitor,
                    workspaceIndex: workspace.workspaceIndex,
                    viewport: preview.destinationState.viewport,
                    excluding: preview.draggedID,
                    transform: plannedTransform
                )
                drawFloating(excluding: preview.draggedID)
                drawPreviewFrame(preview.previewBox, transform: plannedTransform)
                return
            }
            if isDestination, !preview.tiledDrag {
                for (id, box) in workspace.tiledBoxes where id != workspace.pinned {
                    drawBox(box, id: id, transform: workspaceTransform)
                }
                drawMaximized(excluding: preview.draggedID)
                drawFloating(excluding: preview.draggedID)
                drawPreviewFrame(preview.previewBox, transform: workspaceTransform)
                return
            }
            if isSource, preview.tiledDrag {
                let geometry = source.layoutGeometry(preview.sourceState, monitor: plan.monitor)
                let contentWidth = plannedContentWidth(geometry)
                let plannedTransform = OverviewModel.fitContent(card, height, contentWidth)
                let sourcePinned = coordinator.host.layoutPin(
                    monitor: plan.monitor.id,
                    workspaceIndex: workspace.workspaceIndex
                )?.window
                for (id, box) in geometry.boxes where id != sourcePinned {
                    drawBox(box, id: id, transform: plannedTransform)
                }
                drawPlannedMaximized(
                    monitor: plan.monitor,
                    workspaceIndex: workspace.workspaceIndex,
                    viewport: preview.sourceState.viewport,
                    excluding: preview.draggedID,
                    transform: plannedTransform
                )
                drawFloating(excluding: nil)
                return
            }
        }

        for (id, box) in workspace.tiledBoxes where id != workspace.pinned {
            drawBox(box, id: id, transform: workspaceTransform)
        }
        drawMaximized(excluding: nil)
        drawFloating(excluding: nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard let coordinator else { return }
        window?.makeKey()
        let local = convert(event.locationInWindow, from: nil)
        let point = Point(x: Double(local.x), y: Double(local.y))

        if let id = coordinator.window(at: point, monitorID: monitorID) {
            dragWindowID = id
            dragGesture.begin(at: point)
            Trace.log("overview drag begin id=\(id) point=(\(Int(point.x)),\(Int(point.y)))")
            coordinator.updatePlacementPreview(id: id, at: point, monitorID: monitorID)
        } else {
            Trace.log("overview mousedown miss point=(\(Int(point.x)),\(Int(point.y)))")
            coordinator.clickCard(at: point, monitorID: monitorID)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let coordinator, let dragWindowID else { return }
        let local = convert(event.locationInWindow, from: nil)
        let point = Point(x: Double(local.x), y: Double(local.y))
        dragGesture.move(to: point)
        coordinator.updatePlacementPreview(id: dragWindowID, at: point, monitorID: monitorID)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let coordinator else { return }
        let local = convert(event.locationInWindow, from: nil)
        let point = Point(x: Double(local.x), y: Double(local.y))

        let shouldDrop = dragGesture.shouldDrop(at: point)
        let dragged = dragWindowID
        dragWindowID = nil
        dragGesture.reset()
        coordinator.clearPlacementPreview()

        guard let dragged else { return }
        needsDisplay = true
        guard shouldDrop else {
            Trace.log("overview click-select id=\(dragged)")
            coordinator.select(dragged)
            coordinator.commitSelection()
            return
        }
        Trace.log("overview mouseup drop id=\(dragged) point=(\(Int(point.x)),\(Int(point.y)))")
        coordinator.drop(id: dragged, at: point, monitorID: monitorID)
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator else { return }
        if event.keyCode == 53 {
            coordinator.close()
            return
        }
        switch event.specialKey {
        case .leftArrow:
            coordinator.moveSelection(left: true)
        case .rightArrow:
            coordinator.moveSelection(left: false)
        case .upArrow:
            coordinator.moveSelection(up: true)
        case .downArrow:
            coordinator.moveSelection(up: false)
        case .carriageReturn, .enter, .tab:
            coordinator.commitSelection()
        default:
            super.keyDown(with: event)
        }
    }
}
