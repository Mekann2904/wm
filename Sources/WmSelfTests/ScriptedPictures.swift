import AppKit
import CoreGraphics
import Foundation
import WmCore
import WmKernel

/// The pictures as a suite writes them: every ask `PicturePort` takes is a table or a record here.
/// The defaults reach no machine: no preflight, no ScreenCaptureKit, no window server, no
/// NSWorkspace, no file. A suite drives the kernel with `frameArrives` and `pictureWasRefused`, and
/// reads what the kernel asked through `want`. Main thread only, as the port is.
package final class ScriptedPictures: PicturePort {
    /// The last want the kernel sent, as it sent it.
    package private(set) var want: PictureWant?
    /// How many wants the kernel sent: a kernel that never opens the overview sends none.
    package private(set) var wants = 0
    /// Every want, as sent.
    package private(set) var asked: [PictureWant] = []
    /// The seeds of each open, in order.
    package private(set) var opens: [[WindowId: CGImage]] = []
    package private(set) var closes = 0
    package private(set) var drains = 0
    /// What a drain answers; a suite writes false to script a timeout.
    package var drained = true
    /// The preflight a status reply reads.
    package var authorized = false
    /// How the status reply reads the open's cards.
    package var reported: [PictureStatus] = []
    /// The picture a screen shows: none, until a suite says otherwise.
    package var wallpaper: (NSScreen) -> CGImage? = { _ in nil }
    package weak var arrivals: (any PictureArrivals)?

    private var cards: [WindowId: ScriptedPicture] = [:]
    private var refused: Set<WindowId> = []
    private var isOpen = false

    package init() {}

    package func want(_ want: PictureWant) {
        wants += 1
        self.want = want
        asked.append(want)
        switch want.stage {
        case .open(let seeds):
            guard !isOpen else { return }
            isOpen = true
            opens.append(seeds)
            refused.removeAll()
            for (id, image) in seeds where cards[id] == nil {
                cards[id] = ScriptedPicture(image, seeded: true)
                // The machine fits a seed off the main thread and tells the kernel on the main queue.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isOpen, self.cards[id] != nil else { return }
                    self.arrivals?.pictureArrived(id)
                }
            }
        case .closed:
            guard isOpen else { return }
            isOpen = false
            closes += 1
            cards.removeAll()
        case .none:
            break
        }
    }

    /// A frame of `id` arrived, carrying `image` when one is given; the kernel hears it at once.
    package func frameArrives(_ id: WindowId, _ image: CGImage? = nil) {
        if let image { cards[id] = ScriptedPicture(image) }
        refused.remove(id)
        arrivals?.pictureArrived(id)
    }

    /// The machine did not give `id` its first image. Once for a card, as the machine reports it.
    package func pictureWasRefused(_ id: WindowId) {
        guard cards[id] == nil, refused.insert(id).inserted else { return }
        arrivals?.pictureRefused(id)
    }

    package func ready() -> Set<WindowId> {
        Set(cards.filter { $0.value.stored != nil }.keys)
    }

    package func fresh() -> Set<WindowId> {
        Set(cards.filter { $0.value.stored != nil && !$0.value.seeded }.keys)
    }

    package func picture(_ id: WindowId) -> (any OverviewCapture)? {
        isOpen ? cards[id] : nil
    }

    package func status() -> [PictureStatus] {
        isOpen ? reported : []
    }

    /// While open: one stream per card the kernel wants.
    package var liveStreams: Int { isOpen ? (want?.cards.count ?? 0) : 0 }

    package func authorization() -> Bool {
        authorized
    }

    package func wallpaper(for screen: NSScreen) -> CGImage? {
        wallpaper(screen)
    }

    package func drain(_ completed: @escaping (Bool) -> Void) {
        drains += 1
        if isOpen {
            isOpen = false
            closes += 1
            cards.removeAll()
        }
        completed(drained)
    }
}

/// One card as a suite fills it: an `OverviewCapture` over a stored image.
package final class ScriptedPicture: OverviewCapture {
    package private(set) var stored: CGImage?
    /// The card starts from a seed, a snapshot of an earlier time.
    package let seeded: Bool
    /// How many times the card's picture was asked for (by `image` or `withImage`); a suite reads it.
    package private(set) var asks = 0

    package func resetAsks() { asks = 0 }

    package init(_ image: CGImage?, seeded: Bool = false) {
        stored = image
        self.seeded = seeded
    }

    package func store(_ image: CGImage?) {
        stored = image
    }

    package func image() -> CGImage? {
        asks += 1
        return stored
    }

    package func withImage<T>(_ body: (CGImage) -> T) -> T? {
        asks += 1
        return stored.map(body)
    }
}

extension SelfTest {
    /// The pictures a kit-built engine asks, as the suite wrote them. Every engine the kit builds
    /// asks a `ScriptedPictures`; asking for those of the real machine's engine is a trap.
    package static func scriptedPictures(of engine: Engine) -> ScriptedPictures {
        guard let pictures = engine.pictures as? ScriptedPictures else {
            preconditionFailure("only a kit-built engine's pictures answer from tables")
        }
        return pictures
    }
}
