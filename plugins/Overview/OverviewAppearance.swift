import AppKit
import CoreGraphics
import Foundation

import WmCore

/// The numbers the overview draws with: which thumbnails hold its reveal back, how opaque its
/// backdrop is, how its backdrop is blitted.
enum OverviewAppearance {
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
        context.setFillColor(
            NSColor.black.withAlphaComponent(
                CGFloat(backdropOpacity(progress: progress))
            ).cgColor
        )
        context.fill(bounds)
        guard let image, image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0
        else { return }
        let source = CGSize(width: image.width, height: image.height)
        let scale = max(bounds.width / source.width, bounds.height / source.height)
        let size = CGSize(width: source.width * scale, height: source.height * scale)
        let backing = max(backingScale, 1)
        let originX = ((bounds.midX - size.width / 2) * backing).rounded() / backing
        let originY = ((bounds.midY - size.height / 2) * backing).rounded() / backing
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
}
