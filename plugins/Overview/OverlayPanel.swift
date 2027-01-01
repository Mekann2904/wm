import AppKit
import CoreGraphics
import Foundation
import QuartzCore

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

    private static let disabledLayerActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "contents": NSNull(),
        "contentsScale": NSNull(),
        "hidden": NSNull(),
        "isOpaque": NSNull(),
        "opaque": NSNull(),
        "backgroundColor": NSNull(),
        "opacity": NSNull(),
        "zPosition": NSNull(),
        "magnificationFilter": NSNull(),
        "minificationFilter": NSNull(),
        "borderWidth": NSNull(),
        "borderColor": NSNull(),
        "cornerRadius": NSNull(),
        "path": NSNull(),
        "fillColor": NSNull(),
        "strokeColor": NSNull(),
        "colors": NSNull(),
        "locations": NSNull(),
        "startPoint": NSNull(),
        "endPoint": NSNull(),
        "transform": NSNull(),
    ]

    /// Wraps a pooled card `CALayer` with Swift-side mirrors of its hot properties so live
    /// frame arrivals and layout updates avoid redundant Objective-C property getters,
    /// `CATransaction` begin/commit scopes, and implicit animation lookups.
    private final class CardLayerBox {
        let layer: CALayer
        var frame: CGRect = .null
        var pixelWidth: Int = 0
        var pixelHeight: Int = 0
        var backingScale: CGFloat = -1
        var zPosition: CGFloat = 0
        var borderWidth: CGFloat = 0
        var cornerRadius: CGFloat = 0
        var borderColorHex: String = ""
        var isHidden: Bool = false
        var hasImage: Bool = false
        var isNearest: Bool = false
        var lastImage: CGImage?
        var generation: UInt64 = 0

        init() {
            let layer = CALayer()
            layer.actions = OverlayView.disabledLayerActions
            layer.contentsFormat = .RGBA8Uint
            layer.contentsGravity = .resize
            layer.masksToBounds = true
            self.layer = layer
        }

        @inline(__always)
        func setGeometry(rect: CGRect, backingScale: CGFloat, zPosition: CGFloat) {
            if isHidden {
                layer.isHidden = false
                isHidden = false
            }
            if frame != rect {
                layer.frame = rect
                frame = rect
                pixelWidth = Int((rect.width * backingScale).rounded())
                pixelHeight = Int((rect.height * backingScale).rounded())
            }
            if self.backingScale != backingScale {
                layer.contentsScale = backingScale
                self.backingScale = backingScale
                pixelWidth = Int((rect.width * backingScale).rounded())
                pixelHeight = Int((rect.height * backingScale).rounded())
            }
            if self.zPosition != zPosition {
                layer.zPosition = zPosition
                self.zPosition = zPosition
            }
        }

        @inline(__always)
        func applyImage(_ image: CGImage?) {
            if let image {
                if lastImage !== image {
                    layer.contents = image
                    lastImage = image
                }
                if !hasImage {
                    layer.isOpaque = true
                    layer.backgroundColor = nil
                    hasImage = true
                }
                let nearest = (image.width == pixelWidth && image.height == pixelHeight)
                if isNearest != nearest {
                    let filter: CALayerContentsFilter = nearest ? .nearest : .linear
                    layer.magnificationFilter = filter
                    layer.minificationFilter = filter
                    isNearest = nearest
                }
            } else {
                if lastImage != nil {
                    layer.contents = nil
                    lastImage = nil
                }
                if hasImage || layer.backgroundColor == nil {
                    layer.isOpaque = false
                    layer.backgroundColor = OverlayView.placeholderFillColor
                    hasImage = false
                }
            }
        }

        @inline(__always)
        func setInactiveBorder(
            active: Bool,
            borderConfig: Config.BorderConfig,
            radius: Double,
            scale: Double,
            rect: CGRect,
            inactiveColor: CGColor
        ) {
            if active || borderConfig.size == 0 {
                if borderWidth != 0 {
                    layer.borderWidth = 0
                    borderWidth = 0
                }
                if cornerRadius != 0 {
                    layer.cornerRadius = 0
                    cornerRadius = 0
                }
                return
            }
            let width = BorderDrawing.borderWidth(size: borderConfig.size, scale: scale)
            guard width > 0, rect.width > width * 2, rect.height > width * 2 else {
                if borderWidth != 0 {
                    layer.borderWidth = 0
                    borderWidth = 0
                }
                if cornerRadius != 0 {
                    layer.cornerRadius = 0
                    cornerRadius = 0
                }
                return
            }
            let outerRadius = min(
                BorderDrawing.cornerRadius(radius: radius, scale: scale),
                min(rect.width, rect.height) / 2
            )
            if borderWidth != width {
                layer.borderWidth = width
                borderWidth = width
            }
            if cornerRadius != outerRadius {
                layer.cornerRadius = outerRadius
                cornerRadius = outerRadius
            }
            if borderColorHex != borderConfig.inactiveColor {
                layer.borderColor = inactiveColor
                borderColorHex = borderConfig.inactiveColor
            }
        }

        func park() {
            if lastImage != nil {
                layer.contents = nil
                lastImage = nil
            }
            hasImage = false
            if !isHidden {
                layer.isHidden = true
                isHidden = true
            }
        }
    }

    private final class GradientBorderVisual {
        let gradient = CAGradientLayer()
        let mask = CAShapeLayer()
        private var cachedColorsKey: (String, String)?
        private var cachedRect: CGRect = .null
        private var cachedRadius: Double = -1
        private var cachedScale: Double = -1
        private var cachedSize: Double = -1
        private var cachedAngle: Double = -1
        private var cachedBackingScale: CGFloat = -1

        init() {
            gradient.actions = OverlayView.disabledLayerActions
            gradient.contentsFormat = .RGBA8Uint
            mask.actions = OverlayView.disabledLayerActions
            mask.fillRule = .evenOdd
            mask.fillColor = CGColor(gray: 1, alpha: 1)
            gradient.mask = mask
        }

        func resetCache() {
            cachedRect = .null
            cachedRadius = -1
            cachedScale = -1
            cachedSize = -1
            cachedAngle = -1
            cachedBackingScale = -1
        }

        func configure(
            border: Config.BorderConfig,
            radius: Double,
            scale: Double,
            rect: CGRect,
            backingScale: CGFloat
        ) -> Bool {
            let key = (border.activeColor, border.activeColorSecondary)
            let colorsMatch = cachedColorsKey?.0 == key.0 && cachedColorsKey?.1 == key.1
            if !gradient.isHidden, colorsMatch,
                cachedRect == rect, cachedRadius == radius,
                cachedScale == scale, cachedSize == border.size,
                cachedAngle == border.activeAngle,
                cachedBackingScale == backingScale
            {
                return true
            }
            let localRect = CGRect(origin: .zero, size: rect.size)
            guard let band = BorderDrawing.BorderBand.of(border, radius: radius, scale: scale, rect: localRect) else {
                gradient.isHidden = true
                return false
            }
            if gradient.isHidden { gradient.isHidden = false }
            if gradient.frame != rect { gradient.frame = rect }
            if gradient.contentsScale != backingScale { gradient.contentsScale = backingScale }
            if mask.frame != localRect { mask.frame = localRect }
            if mask.contentsScale != backingScale { mask.contentsScale = backingScale }
            mask.path = band.path()
            if !colorsMatch {
                let first = BorderDrawing.color(border.activeColor) ?? .controlAccentColor
                let second = BorderDrawing.color(border.activeColorSecondary) ?? first
                let stops = BorderDrawing.gradientStops(from: first, to: second, count: 8)
                gradient.colors = stops.map(\.color)
                gradient.locations = stops.map { NSNumber(value: Double($0.location)) }
                cachedColorsKey = key
            }
            let ends = band.gradientEnds(in: localRect)
            gradient.startPoint = ends.start
            gradient.endPoint = ends.end
            cachedRect = rect
            cachedRadius = radius
            cachedScale = scale
            cachedSize = border.size
            cachedAngle = border.activeAngle
            cachedBackingScale = backingScale
            return true
        }
    }

    private final class SidebarSliceVisual {
        let container = CALayer()
        let label = CATextLayer()
        var lastOrdinal: Int = -1
        var lastFrame: CGRect = .null
        var lastBgHex: String = ""
        var lastScale: CGFloat = -1

        init() {
            container.actions = OverlayView.disabledLayerActions
            container.cornerRadius = 10
            container.borderWidth = 1
            container.borderColor = OverlayView.sidebarStrokeColor
            container.masksToBounds = true
            label.actions = OverlayView.disabledLayerActions
            label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            label.fontSize = 12
            label.foregroundColor = NSColor.labelColor.withAlphaComponent(0.85).cgColor
            label.alignmentMode = .center
            container.addSublayer(label)
        }
    }

    private struct CardPlacement {
        let id: WindowId
        let rect: CGRect
        let scale: Double
        let active: Bool
        let cornerRadius: Double
        let zPosition: CGFloat
    }

    private static let backdropQueue = DispatchQueue(
        label: "wm.overview.backdrop",
        qos: .userInteractive
    )
    private var backdrop = OverviewAppearance.BackdropCache()
    private var pendingBackdrop: PendingBackdrop?

    // GPU-composited layer hierarchy (avoids allocating a full-screen software bitmap or
    // redrawing unchanged cards/backdrop when live stream frames arrive).
    private let backdropLayer = CALayer()
    private let sidebarContainerLayer = CALayer()
    private let cardsContainerLayer = CALayer()
    private let activeBordersContainerLayer = CALayer()
    private let centeredOutlinesLayer = CAShapeLayer()
    private let previewLayer = CAShapeLayer()
    private let dragGhostLayer = CALayer()
    private let dragGhostBorder = GradientBorderVisual()
    private var layersInstalled = false

    private var sidebarVisuals: [SidebarSliceVisual] = []
    private var primaryCardLayers: [WindowId: CardLayerBox] = [:]
    private var extraCardLayers: [WindowId: [CardLayerBox]] = [:]
    private var freeCardLayers: [CardLayerBox] = []
    private var cardSyncGeneration: UInt64 = 0
    private var placementsScratch: [CardPlacement] = []
    private var activeBorderPool: [GradientBorderVisual] = []
    private var lastCardPlacements: [CardPlacement] = []
    private var lastActivePreviewByMonitor: [MonitorId: WindowId?] = [:]
    private var lastContainerBounds: CGRect = .null
    private var lastContainerScale: CGFloat = -1
    private var lastCenteredRects: [CGRect] = []
    private var lastCenteredProgress: CGFloat = -1
    private var lastPreviewRect: CGRect?
    private var lastPreviewColor: String = ""
    private var cachedInactiveBorderColor: (hex: String, color: CGColor)?
    private var hoverTrackingArea: NSTrackingArea?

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

    override var wantsUpdateLayer: Bool { true }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    func resetInteraction() {
        dragWindowID = nil
        dragGesture.reset()
    }

    /// CoreAnimation keeps what the view last drew, images included, until the view clears its
    /// layers: clear all sublayers and backdrop images immediately on close so WindowServer
    /// reclaims GPU/IOSurface memory right away.
    func forgetDrawing() {
        pendingBackdrop = nil
        drawingHeld = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropLayer.contents = nil
        backdropLayer.transform = CATransform3DIdentity
        for box in primaryCardLayers.values {
            box.park()
            box.layer.removeFromSuperlayer()
        }
        primaryCardLayers.removeAll()
        for boxes in extraCardLayers.values {
            for box in boxes {
                box.park()
                box.layer.removeFromSuperlayer()
            }
        }
        extraCardLayers.removeAll()
        for box in freeCardLayers {
            box.park()
            box.layer.removeFromSuperlayer()
        }
        freeCardLayers.removeAll()
        placementsScratch.removeAll()
        lastCardPlacements.removeAll()
        lastActivePreviewByMonitor.removeAll()
        lastContainerBounds = .null
        lastContainerScale = -1
        lastCenteredRects.removeAll()
        lastCenteredProgress = -1
        lastPreviewRect = nil
        lastPreviewColor = ""
        for visual in sidebarVisuals {
            visual.container.removeFromSuperlayer()
        }
        sidebarVisuals.removeAll()
        for border in activeBorderPool {
            border.resetCache()
            border.gradient.removeFromSuperlayer()
        }
        activeBorderPool.removeAll()
        centeredOutlinesLayer.path = nil
        previewLayer.isHidden = true
        previewLayer.path = nil
        dragGhostLayer.isHidden = true
        dragGhostLayer.contents = nil
        dragGhostBorder.resetCache()
        dragGhostBorder.gradient.isHidden = true
        CATransaction.commit()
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
    private static let opaqueBlack = CGColor(gray: 0, alpha: 1)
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

    private func ensureLayerHierarchy() {
        guard !layersInstalled, let root = layer else { return }
        layersInstalled = true
        root.contentsFormat = .RGBA8Uint

        backdropLayer.actions = Self.disabledLayerActions
        backdropLayer.contentsFormat = .RGBA8Uint
        backdropLayer.isOpaque = true
        backdropLayer.backgroundColor = Self.opaqueBlack
        backdropLayer.contentsGravity = .resize

        sidebarContainerLayer.actions = Self.disabledLayerActions
        cardsContainerLayer.actions = Self.disabledLayerActions
        activeBordersContainerLayer.actions = Self.disabledLayerActions

        centeredOutlinesLayer.actions = Self.disabledLayerActions
        centeredOutlinesLayer.fillColor = nil
        centeredOutlinesLayer.lineWidth = 2

        previewLayer.actions = Self.disabledLayerActions
        previewLayer.lineWidth = 4
        previewLayer.isHidden = true

        dragGhostLayer.actions = Self.disabledLayerActions
        dragGhostLayer.contentsFormat = .RGBA8Uint
        dragGhostLayer.contentsGravity = .resize
        dragGhostLayer.masksToBounds = true
        dragGhostLayer.opacity = 0.7
        dragGhostLayer.isHidden = true
        dragGhostBorder.gradient.isHidden = true

        root.addSublayer(backdropLayer)
        root.addSublayer(sidebarContainerLayer)
        root.addSublayer(cardsContainerLayer)
        root.addSublayer(activeBordersContainerLayer)
        root.addSublayer(centeredOutlinesLayer)
        root.addSublayer(previewLayer)
        root.addSublayer(dragGhostLayer)
        root.addSublayer(dragGhostBorder.gradient)
    }

    private static func applyCardImage(_ image: CGImage?, to layer: CALayer, backingScale: CGFloat) {
        if let image {
            if (layer.contents as AnyObject?) !== (image as AnyObject) {
                layer.contents = image
            }
            if !layer.isOpaque { layer.isOpaque = true }
            if layer.backgroundColor != nil { layer.backgroundColor = nil }
            let pixelW = Int((layer.bounds.width * backingScale).rounded())
            let pixelH = Int((layer.bounds.height * backingScale).rounded())
            let filter: CALayerContentsFilter =
                (image.width == pixelW && image.height == pixelH) ? .nearest : .linear
            if layer.magnificationFilter != filter { layer.magnificationFilter = filter }
            if layer.minificationFilter != filter { layer.minificationFilter = filter }
        } else {
            if layer.contents != nil { layer.contents = nil }
            if layer.isOpaque { layer.isOpaque = false }
            if layer.backgroundColor != placeholderFillColor {
                layer.backgroundColor = placeholderFillColor
            }
        }
    }

    /// Updates ONLY the live thumbnail texture for `id` directly on its GPU `CALayer` without
    /// triggering `updateLayer()` or touching the backdrop, borders, or sibling cards.
    /// Card layers have implicit animations permanently disabled via `disabledLayerActions`,
    /// avoiding per-frame `CATransaction.begin()/commit()` and Objective-C getter overhead.
    @discardableResult
    func updateCardImage(for id: WindowId) -> Bool {
        guard !drawingHeld, layersInstalled, let coordinator else { return false }
        guard let primary = primaryCardLayers[id] else { return false }
        let image = coordinator.source.capture(of: id)?.image()
        primary.applyImage(image)
        if !extraCardLayers.isEmpty, let extras = extraCardLayers[id] {
            for box in extras {
                box.applyImage(image)
            }
        }
        if dragWindowID == id, !dragGhostLayer.isHidden {
            let backingScale = lastContainerScale > 0 ? lastContainerScale : max(window?.backingScaleFactor ?? 1, 1)
            Self.applyCardImage(image, to: dragGhostLayer, backingScale: backingScale)
            if image == nil {
                dragGhostLayer.backgroundColor = Self.ghostFillColor
            }
        }
        return true
    }

    /// Inspects the currently rendered GPU card layer for `id` (used by benchmarks/tests to
    /// verify that a dropped/resized window settled cleanly at its exact 1:1 pixel dimensions).
    func renderedCardState(for id: WindowId) -> (frame: CGRect, imageWidth: Int, imageHeight: Int, isNearest: Bool)? {
        guard let box = primaryCardLayers[id] else { return nil }
        if let cgImage = box.lastImage {
            return (
                frame: box.frame,
                imageWidth: cgImage.width,
                imageHeight: cgImage.height,
                isNearest: box.isNearest
            )
        }
        return (frame: box.frame, imageWidth: 0, imageHeight: 0, isNearest: false)
    }

    override func updateLayer() {
        ensureLayerHierarchy()
        guard layersInstalled else { return }
        if drawingHeld { return }
        guard let coordinator else { return }

        let backingScale = max(window?.backingScaleFactor ?? 1, 1)
        let viewBounds = bounds

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // 1. Backdrop layer (zero-copy or precomposed bitmap; never redrawn per frame).
        syncBackdropLayer(bounds: viewBounds, backingScale: backingScale, progress: coordinator.progress)

        if viewBounds != lastContainerBounds || backingScale != lastContainerScale {
            sidebarContainerLayer.frame = viewBounds
            cardsContainerLayer.frame = viewBounds
            activeBordersContainerLayer.frame = viewBounds
            centeredOutlinesLayer.frame = viewBounds
            centeredOutlinesLayer.contentsScale = backingScale
            previewLayer.frame = viewBounds
            previewLayer.contentsScale = backingScale
            lastContainerBounds = viewBounds
            lastContainerScale = backingScale
        }

        guard let plan = coordinator.plan(for: monitorID),
            let currentPlan = coordinator.currentPlan(for: monitorID)
        else {
            hideAllCards()
            return
        }

        let borderConfig = coordinator.config.border
        let progress = CGFloat(coordinator.progress)
        let pointer = coordinator.host.pointerLocation()
        var activePreviewByMonitor: [MonitorId: WindowId?] = [:]
        let mainActivePreview = coordinator.activePreviewID(for: monitorID, pointer: pointer)
        activePreviewByMonitor[monitorID] = mainActivePreview

        // 2. Collect ordered card placements, centered outlines, and preview frame.
        var placements: [CardPlacement] = []
        swap(&placements, &placementsScratch)
        placements.removeAll(keepingCapacity: true)
        var centeredRects: [CGRect] = []
        var previewRect: CGRect?

        func collectWorkspace(
            workspace: OverviewWorkspace,
            card: Box,
            monitorPlan: OverviewCoordinator.MonitorPlan,
            activePreviewID: WindowId?
        ) {
            let area = coordinator.source.tilingArea(for: monitorPlan.monitor)
            let height = area.height
            let plannedContentWidth = { (geometry: Geometry) -> Double in
                max(geometry.contentWidth, area.width)
            }

            func addBox(_ logical: Box, id: WindowId, transform: ContentTransform, zPosition: CGFloat = 0) {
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
                placements.append(
                    CardPlacement(
                        id: id,
                        rect: rect,
                        scale: logical.width > 0 ? mappedWidth / logical.width : 1,
                        active: activePreviewID == id,
                        cornerRadius: coordinator.source.cornerRadius(for: id),
                        zPosition: zPosition
                    )
                )
            }

            func setPreview(_ logical: Box, transform: ContentTransform) {
                previewRect = CGRect(
                    x: transform.left + logical.x * transform.scale,
                    y: transform.top + logical.y * transform.scale,
                    width: logical.width * transform.scale,
                    height: logical.height * transform.scale
                )
            }

            let workspaceTransform = OverviewModel.fitContent(card, height, workspace.contentWidth)

            func addFloating(excluding excluded: WindowId?) {
                for (id, box) in workspace.floatingBoxes where id != excluded {
                    addBox(box, id: id, transform: workspaceTransform, zPosition: 2)
                }
            }

            func addMaximized(excluding excluded: WindowId?) {
                guard let pinned = workspace.pinned,
                    pinned != excluded,
                    let box = workspace.tiledBoxes[pinned]
                else { return }
                addBox(box, id: pinned, transform: workspaceTransform, zPosition: 1)
            }

            func addPlannedMaximized(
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
                addBox(box, id: pinned.pin.window, transform: transform, zPosition: 1)
            }

            if let preview = coordinator.placementPreview {
                let isDestination = preview.destinationMonitor == monitorPlan.monitor.id
                    && preview.destinationWorkspaceIndex == workspace.workspaceIndex
                let isSource = preview.sourceMonitor == monitorPlan.monitor.id
                    && preview.sourceWorkspaceIndex == workspace.workspaceIndex
                let source = coordinator.source

                if isDestination, preview.tiledDrag {
                    let geometry = preview.destinationGeometry
                        ?? source.layoutGeometry(preview.destinationState, monitor: monitorPlan.monitor)
                    let contentWidth = plannedContentWidth(geometry)
                    let plannedTransform = OverviewModel.fitContent(card, height, contentWidth)
                    let destinationPinned = coordinator.host.layoutPin(
                        monitor: monitorPlan.monitor.id,
                        workspaceIndex: workspace.workspaceIndex
                    )?.window
                    for (id, box) in geometry.boxes
                    where id != preview.draggedID && id != destinationPinned {
                        addBox(box, id: id, transform: plannedTransform)
                    }
                    addPlannedMaximized(
                        monitor: monitorPlan.monitor,
                        workspaceIndex: workspace.workspaceIndex,
                        viewport: preview.destinationState.viewport,
                        excluding: preview.draggedID,
                        transform: plannedTransform
                    )
                    addFloating(excluding: preview.draggedID)
                    setPreview(preview.previewBox, transform: plannedTransform)
                    return
                }
                if isDestination, !preview.tiledDrag {
                    for (id, box) in workspace.tiledBoxes where id != workspace.pinned {
                        addBox(box, id: id, transform: workspaceTransform)
                    }
                    addMaximized(excluding: preview.draggedID)
                    addFloating(excluding: preview.draggedID)
                    setPreview(preview.previewBox, transform: workspaceTransform)
                    return
                }
                if isSource, preview.tiledDrag {
                    let geometry = preview.sourceGeometry
                        ?? source.layoutGeometry(preview.sourceState, monitor: monitorPlan.monitor)
                    let contentWidth = plannedContentWidth(geometry)
                    let plannedTransform = OverviewModel.fitContent(card, height, contentWidth)
                    let sourcePinned = coordinator.host.layoutPin(
                        monitor: monitorPlan.monitor.id,
                        workspaceIndex: workspace.workspaceIndex
                    )?.window
                    for (id, box) in geometry.boxes where id != sourcePinned {
                        addBox(box, id: id, transform: plannedTransform)
                    }
                    addPlannedMaximized(
                        monitor: monitorPlan.monitor,
                        workspaceIndex: workspace.workspaceIndex,
                        viewport: preview.sourceState.viewport,
                        excluding: preview.draggedID,
                        transform: plannedTransform
                    )
                    addFloating(excluding: nil)
                    return
                }
            }

            for (id, box) in workspace.tiledBoxes where id != workspace.pinned {
                addBox(box, id: id, transform: workspaceTransform)
            }
            addMaximized(excluding: nil)
            addFloating(excluding: nil)
        }

        // Main monitor workspaces
        for (index, workspace) in plan.workspaces.enumerated() {
            guard currentPlan.workspaceCards.indices.contains(index) else { continue }
            collectWorkspace(
                workspace: workspace,
                card: currentPlan.workspaceCards[index],
                monitorPlan: plan,
                activePreviewID: mainActivePreview
            )
        }
        if let centeredIndex = coordinator.centeredCardIndex(for: monitorID, in: plan.workspaces),
            currentPlan.workspaceCards.indices.contains(centeredIndex)
        {
            let card = currentPlan.workspaceCards[centeredIndex]
            centeredRects.append(CGRect(x: card.x, y: card.y, width: card.width, height: card.height))
        }

        // Sidebar slices (foreign monitors)
        let slices = coordinator.sidebarSlices(for: monitorID)
        let sidebarBgHex = coordinator.config.overviewSidebarBackground
        let sidebarBg = sidebarBackgroundColor(sidebarBgHex)
        while sidebarVisuals.count < slices.count {
            let visual = SidebarSliceVisual()
            sidebarContainerLayer.addSublayer(visual.container)
            sidebarVisuals.append(visual)
        }
        while sidebarVisuals.count > slices.count {
            sidebarVisuals.removeLast().container.removeFromSuperlayer()
        }
        for (sliceIdx, slice) in slices.enumerated() {
            let visual = sidebarVisuals[sliceIdx]
            let frame = CGRect(
                x: slice.frame.x, y: slice.frame.y,
                width: slice.frame.width, height: slice.frame.height
            )
            if visual.lastFrame != frame {
                visual.container.frame = frame
                visual.label.frame = CGRect(x: 0, y: 2, width: frame.width, height: 18)
                visual.lastFrame = frame
            }
            if visual.lastBgHex != sidebarBgHex {
                visual.container.backgroundColor = sidebarBg
                visual.lastBgHex = sidebarBgHex
            }
            if visual.lastScale != backingScale {
                visual.container.contentsScale = backingScale
                visual.label.contentsScale = backingScale
                visual.lastScale = backingScale
            }
            let ordinal = (coordinator.host.monitors.firstIndex { $0.id == slice.monitor.id } ?? 0) + 1
            if visual.lastOrdinal != ordinal {
                visual.label.string = "Display \(ordinal)"
                visual.lastOrdinal = ordinal
            }

            guard let slicePlan = coordinator.plan(for: slice.monitor.id),
                let sliceCurrent = coordinator.currentPlan(for: slice.monitor.id)
            else { continue }
            let sliceActive = coordinator.activePreviewID(for: slice.monitor.id, pointer: pointer)
            activePreviewByMonitor[slice.monitor.id] = sliceActive
            for (index, card) in sliceCurrent.workspaceCards.enumerated() {
                guard slicePlan.workspaces.indices.contains(index) else { continue }
                let miniCard = OverviewModel.sidebarRectFromLocal(card, slice: slice)
                collectWorkspace(
                    workspace: slicePlan.workspaces[index],
                    card: miniCard,
                    monitorPlan: slicePlan,
                    activePreviewID: sliceActive
                )
            }
            if let centered = coordinator.centeredCardIndex(for: slice.monitor.id, in: slicePlan.workspaces),
                sliceCurrent.workspaceCards.indices.contains(centered)
            {
                let card = OverviewModel.sidebarRectFromLocal(sliceCurrent.workspaceCards[centered], slice: slice)
                centeredRects.append(CGRect(x: card.x, y: card.y, width: card.width, height: card.height))
            }
        }

        // 3. Sync card layers using generation-stamped per-WindowId CardLayerBoxes so steady-state
        //    layout updates copy zero dictionaries and touch zero CoreAnimation properties on
        //    unchanged cards.
        cardSyncGeneration &+= 1
        let syncGen = cardSyncGeneration
        var primaryTouched = 0

        func acquireBox() -> CardLayerBox {
            if let reused = freeCardLayers.popLast() {
                return reused
            }
            let box = CardLayerBox()
            cardsContainerLayer.addSublayer(box.layer)
            return box
        }

        let inactiveBorderColor = inactiveBorderCGColor(borderConfig.inactiveColor)
        let selectionID = dragWindowID == nil ? coordinator.selection : nil
        for placement in placements {
            let box: CardLayerBox
            if let existing = primaryCardLayers[placement.id] {
                if existing.generation != syncGen {
                    existing.generation = syncGen
                    primaryTouched += 1
                    box = existing
                } else {
                    // Additional occurrence of the same window (e.g., pinned window across workspaces).
                    var list = extraCardLayers[placement.id] ?? []
                    if let freeExtra = list.first(where: { $0.generation != syncGen }) {
                        freeExtra.generation = syncGen
                        box = freeExtra
                    } else {
                        let created = acquireBox()
                        created.generation = syncGen
                        list.append(created)
                        extraCardLayers[placement.id] = list
                        box = created
                    }
                }
            } else {
                let created = acquireBox()
                created.generation = syncGen
                primaryCardLayers[placement.id] = created
                primaryTouched += 1
                box = created
            }
            box.setGeometry(rect: placement.rect, backingScale: backingScale, zPosition: placement.zPosition)
            box.setInactiveBorder(
                active: placement.active || placement.id == selectionID,
                borderConfig: borderConfig,
                radius: placement.cornerRadius,
                scale: placement.scale,
                rect: placement.rect,
                inactiveColor: inactiveBorderColor
            )
            let image = coordinator.source.capture(of: placement.id)?.image()
            box.applyImage(image)
        }
        if primaryTouched < primaryCardLayers.count {
            var staleIDs: [WindowId] = []
            for (id, box) in primaryCardLayers where box.generation != syncGen {
                staleIDs.append(id)
            }
            for id in staleIDs {
                if let stale = primaryCardLayers.removeValue(forKey: id) {
                    stale.park()
                    freeCardLayers.append(stale)
                }
            }
        }
        if !extraCardLayers.isEmpty {
            var emptyExtraIDs: [WindowId] = []
            for (id, list) in extraCardLayers {
                var kept: [CardLayerBox] = []
                for box in list {
                    if box.generation == syncGen {
                        kept.append(box)
                    } else {
                        box.park()
                        freeCardLayers.append(box)
                    }
                }
                if kept.isEmpty {
                    emptyExtraIDs.append(id)
                } else if kept.count != list.count {
                    extraCardLayers[id] = kept
                }
            }
            for id in emptyExtraIDs { extraCardLayers.removeValue(forKey: id) }
        }
        lastCardPlacements = placements
        lastActivePreviewByMonitor = activePreviewByMonitor

        // 4. Sync inactive + active + selection borders.
        syncBorderLayers(
            placements: placements,
            borderConfig: borderConfig,
            backingScale: backingScale,
            coordinator: coordinator
        )
        swap(&placements, &placementsScratch)

        // 5. Centered workspace outline (only rebuild CGPath when rects or progress changed).
        if lastCenteredProgress != progress {
            centeredOutlinesLayer.strokeColor =
                NSColor.controlAccentColor.withAlphaComponent(0.45 * progress).cgColor
            lastCenteredProgress = progress
        }
        if lastCenteredRects != centeredRects {
            if centeredRects.isEmpty {
                centeredOutlinesLayer.path = nil
            } else {
                let centeredPath = CGMutablePath()
                for cardRect in centeredRects {
                    let radius = min(12, cardRect.width * 0.03, cardRect.height * 0.03)
                    centeredPath.addRoundedRect(in: cardRect, cornerWidth: radius, cornerHeight: radius)
                }
                centeredOutlinesLayer.path = centeredPath
            }
            lastCenteredRects = centeredRects
        }

        // 6. Drag placement preview frame.
        if let previewRect {
            if previewLayer.isHidden { previewLayer.isHidden = false }
            if lastPreviewColor != borderConfig.activeColor {
                let accent = BorderDrawing.color(borderConfig.activeColor) ?? .controlAccentColor
                previewLayer.fillColor = accent.withAlphaComponent(0.16).cgColor
                previewLayer.strokeColor = accent.withAlphaComponent(0.95).cgColor
                lastPreviewColor = borderConfig.activeColor
            }
            if lastPreviewRect != previewRect {
                previewLayer.path = CGPath(rect: previewRect, transform: nil)
                lastPreviewRect = previewRect
            }
        } else if !previewLayer.isHidden {
            previewLayer.isHidden = true
            previewLayer.path = nil
            lastPreviewRect = nil
        }

        // 7. Unpreviewed drag ghost card.
        syncDragGhostLayer(borderConfig: borderConfig, backingScale: backingScale, coordinator: coordinator)
    }

    private func hideAllCards() {
        for box in primaryCardLayers.values {
            box.park()
            box.layer.removeFromSuperlayer()
        }
        primaryCardLayers.removeAll()
        for boxes in extraCardLayers.values {
            for box in boxes {
                box.park()
                box.layer.removeFromSuperlayer()
            }
        }
        extraCardLayers.removeAll()
        for box in freeCardLayers {
            box.park()
            box.layer.removeFromSuperlayer()
        }
        freeCardLayers.removeAll()
        placementsScratch.removeAll()
        lastCardPlacements.removeAll()
        lastCenteredRects.removeAll()
        lastPreviewRect = nil
        for visual in sidebarVisuals { visual.container.removeFromSuperlayer() }
        sidebarVisuals.removeAll()
        for border in activeBorderPool {
            border.resetCache()
            border.gradient.isHidden = true
        }
        centeredOutlinesLayer.path = nil
        previewLayer.isHidden = true
        dragGhostLayer.isHidden = true
        dragGhostBorder.resetCache()
        dragGhostBorder.gradient.isHidden = true
    }

    private func syncBackdropLayer(bounds: CGRect, backingScale: CGFloat, progress: Double) {
        let image = window?.screen.flatMap { coordinator?.desktopImage(for: $0) }
        let key = OverviewAppearance.BackdropCache.Key(
            picture: image,
            size: bounds.size,
            scale: backingScale,
            opacity: OverviewAppearance.backdropOpacity(progress: progress)
        )
        let keyChanged = backdrop.key != key
        if keyChanged {
            if let pending = pendingBackdrop, pending.key == key {
                pending.group.wait()
                backdrop.adopt(key: key, bitmap: pending.bitmap)
                pendingBackdrop = nil
            } else {
                pendingBackdrop = nil
                backdrop.update(to: key)
            }
        }
        if backdropLayer.frame != bounds {
            backdropLayer.transform = CATransform3DIdentity
            backdropLayer.frame = bounds
        }
        backdropLayer.contentsScale = backingScale
        if let bitmap = backdrop.cachedBitmap {
            if backdropLayer.contents as AnyObject? !== bitmap as AnyObject {
                backdropLayer.contents = bitmap
            }
            backdropLayer.magnificationFilter = .nearest
            backdropLayer.minificationFilter = .nearest
            backdropLayer.transform = backdrop.isZeroCopy
                ? CATransform3DIdentity
                : CATransform3DMakeScale(1, -1, 1)
        } else {
            backdropLayer.contents = nil
            backdropLayer.transform = CATransform3DIdentity
            let opacity = OverviewAppearance.backdropOpacity(progress: progress)
            backdropLayer.backgroundColor = opacity >= 1
                ? Self.opaqueBlack
                : NSColor.black.withAlphaComponent(CGFloat(opacity)).cgColor
        }
    }

    private func inactiveBorderCGColor(_ hex: String) -> CGColor {
        if let cached = cachedInactiveBorderColor, cached.hex == hex { return cached.color }
        let color = (BorderDrawing.color(hex) ?? .black).cgColor
        cachedInactiveBorderColor = (hex, color)
        return color
    }

    private func syncBorderLayers(
        placements: [CardPlacement],
        borderConfig: Config.BorderConfig,
        backingScale: CGFloat,
        coordinator: OverviewCoordinator,
        refreshCardBorders: Bool = false
    ) {
        var activeSpecs: [(rect: CGRect, radius: Double, scale: Double)] = []
        let selectionID = dragWindowID == nil ? coordinator.selection : nil
        var selectionSpec: (rect: CGRect, radius: Double, scale: Double)?
        let inactiveColor = refreshCardBorders ? inactiveBorderCGColor(borderConfig.inactiveColor) : nil

        for placement in placements {
            let isSelected = selectionID == placement.id
            if placement.active {
                activeSpecs.append((placement.rect, placement.cornerRadius, placement.scale))
            }
            if selectionSpec == nil, isSelected {
                selectionSpec = (placement.rect, placement.cornerRadius, placement.scale)
            }
            if refreshCardBorders, let inactiveColor, let box = primaryCardLayers[placement.id] {
                box.setInactiveBorder(
                    active: placement.active || isSelected,
                    borderConfig: borderConfig,
                    radius: placement.cornerRadius,
                    scale: placement.scale,
                    rect: placement.rect,
                    inactiveColor: inactiveColor
                )
            }
        }

        if let selectionSpec {
            activeSpecs.append(selectionSpec)
        } else if let selectionID,
            let placement = coordinator.overviewPlacement(for: selectionID)
        {
            let frame = placement.frame
            let rect = OverviewAppearance.pixelAlignedRect(
                CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height),
                backingScale: backingScale
            )
            activeSpecs.append((rect, coordinator.source.cornerRadius(for: selectionID), placement.scale))
        }

        while activeBorderPool.count < activeSpecs.count {
            let visual = GradientBorderVisual()
            activeBordersContainerLayer.addSublayer(visual.gradient)
            activeBorderPool.append(visual)
        }
        for i in 0..<activeBorderPool.count {
            if i < activeSpecs.count {
                let spec = activeSpecs[i]
                _ = activeBorderPool[i].configure(
                    border: borderConfig,
                    radius: spec.radius,
                    scale: spec.scale,
                    rect: spec.rect,
                    backingScale: backingScale
                )
            } else if !activeBorderPool[i].gradient.isHidden {
                activeBorderPool[i].gradient.isHidden = true
            }
        }
    }

    private func syncDragGhostLayer(
        borderConfig: Config.BorderConfig,
        backingScale: CGFloat,
        coordinator: OverviewCoordinator
    ) {
        guard let dragWindowID, let dragPoint = dragGesture.currentPoint,
            coordinator.placementPreview == nil
        else {
            dragGhostLayer.isHidden = true
            dragGhostBorder.gradient.isHidden = true
            return
        }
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
        dragGhostLayer.isHidden = false
        dragGhostLayer.frame = ghostRect
        dragGhostLayer.contentsScale = backingScale
        let image = coordinator.source.capture(of: dragWindowID)?.image()
        Self.applyCardImage(image, to: dragGhostLayer, backingScale: backingScale)
        if image == nil {
            dragGhostLayer.backgroundColor = Self.ghostFillColor
        }
        _ = dragGhostBorder.configure(
            border: borderConfig,
            radius: coordinator.source.cornerRadius(for: dragWindowID),
            scale: placement?.scale ?? 1,
            rect: ghostRect,
            backingScale: backingScale
        )
    }

    /// Software drawing path retained for direct `CGContext` callers (e.g. self-test verification).
    /// Live AppKit rendering uses `wantsUpdateLayer = true` + `updateLayer()` GPU compositing.
    override func draw(_ dirtyRect: NSRect) {
        guard !drawingHeld else { return }
        guard let coordinator else { return }
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        drawDesktopBackground(context: context, progress: coordinator.progress)

        guard let plan = coordinator.plan(for: monitorID) else { return }
        guard let currentPlan = coordinator.currentPlan(for: monitorID) else { return }

        let progress = CGFloat(coordinator.progress)
        let centeredIndex = coordinator.centeredCardIndex(for: monitorID, in: plan.workspaces)
        let pointer = coordinator.host.pointerLocation()
        let activePreview = coordinator.activePreviewID(for: monitorID, pointer: pointer)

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
            drawSidebarSlice(slice, pointer: pointer, context: context)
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
        pointer: Point?,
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
        let activePreviewID = coordinator.activePreviewID(for: slice.monitor.id, pointer: pointer)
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
            guard needsToDraw(rect.insetBy(dx: -4, dy: -4)) else { return }

            let capture = coordinator.source.capture(of: id)
            // One ask, one lock per card: withImage answers nil for a card that holds no picture. (Dec 18)
            if capture?.withImage({ image -> Void in
                context.saveGState()
                context.clip(to: rect)
                context.setBlendMode(.copy)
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

    override func mouseMoved(with event: NSEvent) {
        guard !drawingHeld, layersInstalled, dragWindowID == nil, let coordinator,
            let monitor = coordinator.monitor(with: monitorID)
        else { return }
        let local = convert(event.locationInWindow, from: nil)
        let globalPointer = Point(
            x: monitor.frame.x + Double(local.x),
            y: monitor.frame.y + Double(local.y)
        )
        var changed = false
        var updated = lastActivePreviewByMonitor
        let mainActive = coordinator.activePreviewID(for: monitorID, pointer: globalPointer)
        if updated[monitorID] != mainActive {
            updated[monitorID] = mainActive
            changed = true
        }
        for slice in coordinator.sidebarSlices(for: monitorID) {
            let sliceActive = coordinator.activePreviewID(for: slice.monitor.id, pointer: globalPointer)
            if updated[slice.monitor.id] != sliceActive {
                updated[slice.monitor.id] = sliceActive
                changed = true
            }
        }
        guard changed else { return }
        lastActivePreviewByMonitor = updated
        let activeSet = Set(updated.values.compactMap { $0 })
        let updatedPlacements = lastCardPlacements.map { p in
            CardPlacement(
                id: p.id,
                rect: p.rect,
                scale: p.scale,
                active: activeSet.contains(p.id),
                cornerRadius: p.cornerRadius,
                zPosition: p.zPosition
            )
        }
        lastCardPlacements = updatedPlacements
        let backingScale = max(window?.backingScaleFactor ?? 1, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncBorderLayers(
            placements: updatedPlacements,
            borderConfig: coordinator.config.border,
            backingScale: backingScale,
            coordinator: coordinator,
            refreshCardBorders: true
        )
        CATransaction.commit()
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
            needsDisplay = true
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
        let previewChanged = coordinator.updatePlacementPreview(id: dragWindowID, at: point, monitorID: monitorID)
        if previewChanged {
            needsDisplay = true
        } else if coordinator.placementPreview == nil, layersInstalled {
            let backingScale = max(window?.backingScaleFactor ?? 1, 1)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            syncDragGhostLayer(
                borderConfig: coordinator.config.border,
                backingScale: backingScale,
                coordinator: coordinator
            )
            CATransaction.commit()
        }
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
