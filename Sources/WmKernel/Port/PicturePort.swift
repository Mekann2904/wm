import AppKit
import CoreGraphics
import Foundation
import WmCore

/// The pixels of a card or of a window, width by height.
package struct PictureSize: Hashable {
    package var width: Int
    package var height: Int

    package init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// One window's picture as the kernel has decided it: the card the overview draws it in, and the
/// window's own size. Either is nil where the kernel has not laid the card out or holds no record
/// of the window.
package struct PictureCard: Equatable {
    package var slot: PictureSize?
    package var native: PictureSize?

    package init(slot: PictureSize? = nil, native: PictureSize? = nil) {
        self.slot = slot
        self.native = native
    }
}

/// A non-overlapping set of visible on-screen windows on the presented monitor that can be
/// captured in a single `CGWindowListCreateImage` IPC and cropped zero-copy per window instead
/// of issuing N separate window-capture IPCs.
package struct PictureBatchCapture: Equatable {
    package var captureRect: Box
    package var windows: [WindowId: Box]

    package init(captureRect: Box, windows: [WindowId: Box]) {
        self.captureRect = captureRect
        self.windows = windows
    }
}

/// What the kernel wants of the pictures, said in one value: every window it wants a picture of,
/// with the two sizes it decided for it; the order the cards start in; how often a stream delivers
/// a frame; and whether the overview opens or closes. A want without a stage changes what is open
/// and never opens or closes it.
package struct PictureWant {
    /// Every window the kernel wants a picture of. The keys are the want: a card without a slot
    /// still wants its picture.
    package var cards: [WindowId: PictureCard]
    /// The cards that start first, first first: the presented workspace's windows. A wanted window
    /// missing here starts after them, largest card first.
    package var order: [WindowId]
    package var frameIntervalMs: Double
    package var stage: PictureStage?
    /// Optional single-IPC batch capture region for non-overlapping visible tiled windows on the
    /// presented monitor during an open.
    package var batchCapture: PictureBatchCapture?

    package init(
        cards: [WindowId: PictureCard], order: [WindowId], frameIntervalMs: Double,
        stage: PictureStage? = nil, batchCapture: PictureBatchCapture? = nil
    ) {
        self.cards = cards
        self.order = order
        self.frameIntervalMs = frameIntervalMs
        self.stage = stage
        self.batchCapture = batchCapture
    }
}

/// Whether an ask opens the pictures or stops them.
package enum PictureStage {
    /// The overview opened. The cards start from `seeds`, the pictures the kernel already holds of
    /// them, until their streams deliver a frame.
    case open(seeds: [WindowId: CGImage])
    /// The overview closed: every stream stops and the pictures it held are let go.
    case closed
}

/// What `wm status` says of one card: how many frames it delivered and when its first one arrived,
/// in milliseconds since the open.
public struct PictureStatus: Codable {
    public var id: WindowId
    public var frames: Int
    public var firstFrameMs: Double?

    package init(id: WindowId, frames: Int, firstFrameMs: Double? = nil) {
        self.id = id
        self.frames = frames
        self.firstFrameMs = firstFrameMs
    }
}

/// What the machine tells the kernel about the pictures, each said on the main queue. The machine
/// says a result only in the open it was made for, and the kernel keeps it only while it still wants
/// a picture of that window.
package protocol PictureArrivals: AnyObject {
    /// A picture of `id` arrived: a seed, a first image or a stream's frame.
    func pictureArrived(_ id: WindowId)
    /// The machine did not give `id` its first image and holds no picture of it.
    func pictureRefused(_ id: WindowId)
}

/// What the kernel asks of the machine for pictures: the cards the overview shows, whether it may
/// take them, and the picture a screen shows. The kernel decides which windows, at which sizes, in
/// which order and how often; the port answers from the machine, and holds the streams, the
/// enumeration and the decoded pictures. `DarwinPictures` is the machine's answer and the kit's
/// `ScriptedPictures` answers from tables. Asked on the main thread.
package protocol PicturePort: AnyObject {
    /// Where what the machine delivers is said.
    var arrivals: (any PictureArrivals)? { get set }

    /// The kernel's whole want. A stage the pictures are already in does nothing beyond applying
    /// the cards, the order and the cadence; the same want twice changes nothing.
    func want(_ want: PictureWant)

    /// The windows whose picture the port holds at this read.
    func ready() -> Set<WindowId>

    /// The windows whose picture this open took, a first image or a frame of the stream. A seed
    /// is a snapshot of an earlier time and is not one of them.
    func fresh() -> Set<WindowId>

    /// The picture of `id` for the overview to draw; nil when the port holds none.
    func picture(_ id: WindowId) -> (any OverviewCapture)?

    /// How each card of this open has gone, by window, smallest window id first; none while closed.
    func status() -> [PictureStatus]

    /// Whether this process may take pictures, from a preflight a status reply may trust for a
    /// moment: a plain one is a privacy-daemon round trip.
    func authorization() -> Bool

    /// The picture `screen` shows, at the pixels the screen draws it; nil when the screen has none
    /// or none could be decoded.
    func wallpaper(for screen: NSScreen) -> CGImage?

    /// Stops every stream and answers true once the machine acknowledged each stop, false when the
    /// wait passed its deadline. The caller exits either way.
    func drain(_ completed: @escaping (Bool) -> Void)

    /// The streams the port holds at this read: one per card whose stream is running. The count
    /// rises with an open and reads zero after a close or a drain.
    var liveStreams: Int { get }
}
