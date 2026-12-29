import AppKit
import CoreGraphics
import Foundation

import WmCore

/// The numbers the overview draws with: which thumbnails hold its reveal back, how opaque its
/// backdrop is, how its backdrop is blitted.
enum OverviewAppearance {
    /// `ready` holds the pictures the open took; a seed is none of them.
    static func contentReadyToPresent(
        wanted: Set<WindowId>,
        ready: Set<WindowId>,
        timedOut: Bool
    ) -> Bool {
        timedOut || wanted.isSubset(of: ready)
    }

    /// The windows whose first thumbnails hold the overview back: the presented
    /// monitor's active workspace, or every wanted window when there is none.
    /// A card whose image request was refused cannot hold the reveal back: its stream may
    /// still fill it after the reveal, or never come, as for a window on another Space.
    static func revealGateWanted(
        all wanted: Set<WindowId>,
        activeWorkspace: Set<WindowId>?,
        imageRefused: Set<WindowId> = []
    ) -> Set<WindowId> {
        let gate = activeWorkspace.map { wanted.intersection($0) } ?? wanted
        return gate.subtracting(imageRefused)
    }

    /// Two-stage reveal gate: while within the initial sync window (`waitForAll == true`), wait
    /// for every unseeded card so the overview appears populated all at once without stalling on
    /// inactive workspaces that already have a valid seed snapshot; once that soft window elapses,
    /// fall back to the presented monitor's active workspace so a slow background card cannot stall
    /// the reveal.
    static func stagedRevealGateWanted(
        all wanted: Set<WindowId>,
        activeWorkspace: Set<WindowId>?,
        imageRefused: Set<WindowId> = [],
        seededInactive: Set<WindowId> = [],
        waitForAll: Bool
    ) -> Set<WindowId> {
        let gate = revealGateWanted(
            all: wanted,
            activeWorkspace: waitForAll ? nil : activeWorkspace,
            imageRefused: imageRefused
        )
        guard waitForAll, !seededInactive.isEmpty else { return gate }
        return gate.subtracting(seededInactive)
    }

    /// Whether an overlay that asked for a switch may leave. It waits for the switch's cover;
    /// there is nothing to wait for when no switch is live (it landed at once, was refused or
    /// cut short), and the wait runs out, so a cover that never shows cannot hold the overlay.
    static func coverHandoffDone(coverPresented: Bool, transitionLive: Bool, timedOut: Bool) -> Bool {
        coverPresented || !transitionLive || timedOut
    }

    static func backdropOpacity(progress _: Double) -> Double {
        1
    }

    static let drawsWorkspaceChrome = false

    /// Fills the backdrop dark, then centres `image` on the backing grid, aspect-filling `bounds`
    /// (the longer axis is cropped, never letterboxed).
    static func drawBackdrop(
        _ image: CGImage?,
        in bounds: CGRect,
        backingScale: CGFloat,
        progress: Double,
        context: CGContext
    ) {
        drawBackdrop(
            image, in: bounds, backingScale: backingScale,
            opacity: backdropOpacity(progress: progress), context: context)
    }

    private static let opaqueBlack = CGColor(gray: 0, alpha: 1)

    private static func drawBackdrop(
        _ image: CGImage?,
        in bounds: CGRect,
        backingScale: CGFloat,
        opacity: Double,
        context: CGContext
    ) {
        guard let image, image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0 else {
            context.setFillColor(
                opacity >= 1 ? opaqueBlack : NSColor.black.withAlphaComponent(CGFloat(opacity)).cgColor
            )
            context.fill(bounds)
            return
        }
        let source = CGSize(width: image.width, height: image.height)
        let scale = max(bounds.width / source.width, bounds.height / source.height)
        let size = CGSize(width: source.width * scale, height: source.height * scale)
        let backing = max(backingScale, 1)
        let originX = ((bounds.midX - size.width / 2) * backing).rounded() / backing
        let originY = ((bounds.midY - size.height / 2) * backing).rounded() / backing
        let fullyCovered = originX <= bounds.minX && originX + size.width >= bounds.maxX
            && originY <= bounds.minY && originY + size.height >= bounds.maxY
        if !fullyCovered {
            context.setFillColor(
                opacity >= 1 ? opaqueBlack : NSColor.black.withAlphaComponent(CGFloat(opacity)).cgColor
            )
            context.fill(bounds)
        }
        context.saveGState()
        context.translateBy(x: originX, y: originY + size.height)
        context.scaleBy(x: 1, y: -1)
        context.setBlendMode(.copy)
        context.interpolationQuality = backdropInterpolation(scale: scale, backingScale: backing)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.restoreGState()
    }

    /// Nearest-neighbour only when one picture pixel is one backing pixel; anything else resamples.
    static func backdropInterpolation(scale: CGFloat, backingScale: CGFloat) -> CGInterpolationQuality {
        scale == 1 / max(backingScale, 1) ? .none : .high
    }

    /// Snaps a card rect's origin and size onto the panel's backing pixel grid so a 1:1 thumbnail
    /// blits without subpixel shift and its border sits on the same pixel edge.
    static func pixelAlignedRect(_ rect: CGRect, backingScale: CGFloat) -> CGRect {
        let scale = max(backingScale, 1)
        let x = (rect.origin.x * scale).rounded() / scale
        let y = (rect.origin.y * scale).rounded() / scale
        let width = max((rect.size.width * scale).rounded(), 1) / scale
        let height = max((rect.size.height * scale).rounded(), 1) / scale
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Nearest-neighbour when the thumbnail matches the card's backing pixels 1:1; high quality
    /// whenever the draw has to resample (e.g. during a drag or before a stream resize lands).
    static func cardInterpolation(
        imageWidth: Int,
        imageHeight: Int,
        rect: CGRect,
        backingScale: CGFloat
    ) -> CGInterpolationQuality {
        let scale = max(backingScale, 1)
        let pixelW = Int((rect.width * scale).rounded())
        let pixelH = Int((rect.height * scale).rounded())
        return (imageWidth == pixelW && imageHeight == pixelH) ? .none : .high
    }

    /// The backdrop of one picture, size, scale and opacity, composed once into a bitmap of the
    /// backing's pixels and copied from there at every draw. Resampling the picture costs 14 ms
    /// at 2560x1664 where the copy costs 0.3 ms, and an open overview redraws for every frame of
    /// its transition and every pointer event of a drag.
    struct BackdropCache {
        /// Two keys match when they hold the same picture: a decode of the same file is a new picture.
        struct Key: Equatable {
            let picture: CGImage?
            let size: CGSize
            let scale: CGFloat
            let opacity: Double

            static func == (left: Key, right: Key) -> Bool {
                left.picture === right.picture && left.size == right.size
                    && left.scale == right.scale && left.opacity == right.opacity
            }
        }

        private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)
        private let compose: (Key) -> CGImage?
        private(set) var key: Key?
        private var bitmap: CGImage?

        init(compose: @escaping (Key) -> CGImage? = OverviewAppearance.BackdropCache.composeBackdrop) {
            self.compose = compose
        }

        /// Composes when `key` is not the one held; a draw with an unchanged key copies.
        mutating func update(to key: Key) {
            guard self.key != key else { return }
            self.key = key
            bitmap = compose(key)
        }

        /// Installs a bitmap composed off the main thread for `key` without composing again.
        mutating func adopt(key: Key, bitmap: CGImage?) {
            self.key = key
            self.bitmap = bitmap
        }

        /// Lets the composed bitmap go: a closed overview holds none until it opens again.
        mutating func release() {
            key = nil
            bitmap = nil
        }

        /// A picture's bitmap is copied as it is; with no picture the bounds fill black.
        func draw(in bounds: CGRect, context: CGContext) {
            guard let key else { return }
            if let bitmap {
                context.saveGState()
                context.setBlendMode(.copy)
                context.draw(bitmap, in: bounds)
                context.restoreGState()
            } else {
                OverviewAppearance.drawBackdrop(
                    nil, in: bounds, backingScale: key.scale, opacity: key.opacity, context: context)
            }
        }

        static func composeBackdrop(_ key: Key) -> CGImage? {
            guard let picture = key.picture, picture.width > 0, picture.height > 0,
                key.size.width > 0, key.size.height > 0
            else { return nil }
            let scale = max(key.scale, 1)
            let width = Int((key.size.width * scale).rounded())
            let height = Int((key.size.height * scale).rounded())
            // The panel's backing format: an sRGB layer holding BGRA. Composed in any other
            // format, every copy into the panel was a colour conversion of the whole canvas.
            // (Dec 18)
            guard width > 0, height > 0, let sRGB,
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: sRGB,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                        | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            context.scaleBy(x: scale, y: scale)
            OverviewAppearance.drawBackdrop(
                picture, in: CGRect(origin: .zero, size: key.size), backingScale: key.scale,
                opacity: key.opacity, context: context)
            return context.makeImage()
        }
    }
}
