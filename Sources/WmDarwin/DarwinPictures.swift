import Accelerate
import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import QuartzCore
import WmCore
import WmKernel
@preconcurrency import ScreenCaptureKit

/// The pixels of one card's thumbnail, in the card's size. A frame is copied into them and the
/// image handed out refers to them, so a frame costs no allocation once the buffer exists. The
/// card holds its lock from the copy to the draw, so a draw never sees two frames at once.
final class ThumbnailPixels {
    let width: Int
    let height: Int
    private let bytes: UnsafeMutableRawPointer
    private let rowBytes: Int
    private var scaleTempBuffer: UnsafeMutableRawPointer?
    private var scaleTempCapacity: Int = 0

    init?(width: Int, height: Int) {
        guard width > 0, height > 0, width <= Int(Int32.max) / 4, height <= Int(Int32.max) / 4 else {
            return nil
        }
        let alignedRowBytes = (width * 4 + 63) & ~63
        let (totalBytes, overflow) = alignedRowBytes.multipliedReportingOverflow(by: height)
        guard !overflow, totalBytes > 0 else { return nil }
        self.width = width
        self.height = height
        self.rowBytes = alignedRowBytes
        bytes = .allocate(byteCount: totalBytes, alignment: 64)
    }

    deinit {
        scaleTempBuffer?.deallocate()
        bytes.deallocate()
    }

    /// Copies BGRA rows in. A frame's rows may be wider than its pixels.
    func copy(rows source: UnsafeRawPointer, rowBytes sourceRowBytes: Int) -> CGImage? {
        let activeRowBytes = width * 4
        guard sourceRowBytes >= activeRowBytes else { return nil }
        if sourceRowBytes == rowBytes {
            bytes.copyMemory(from: source, byteCount: rowBytes * height)
        } else {
            for row in 0..<height {
                bytes.advanced(by: row * rowBytes).copyMemory(
                    from: source.advanced(by: row * sourceRowBytes), byteCount: activeRowBytes
                )
            }
        }
        return image
    }

    /// Scales a locked 32BGRA pixel buffer directly into the thumbnail buffer using Accelerate
    /// SIMD (`vImageScale_ARGB8888`), avoiding per-frame `CGDataProvider`/`CGImage`/`CGContext`
    /// allocation when a stream delivers a transient mismatched frame during resize or move.
    func scale(
        rows source: UnsafeRawPointer,
        width sourceWidth: Int,
        height sourceHeight: Int,
        rowBytes sourceRowBytes: Int
    ) -> CGImage? {
        guard sourceWidth > 0, sourceHeight > 0, sourceRowBytes >= sourceWidth * 4 else { return nil }
        var src = vImage_Buffer(
            data: UnsafeMutableRawPointer(mutating: source),
            height: vImagePixelCount(sourceHeight),
            width: vImagePixelCount(sourceWidth),
            rowBytes: sourceRowBytes
        )
        var dst = vImage_Buffer(
            data: bytes,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: rowBytes
        )
        let flags = vImage_Flags(kvImageDoNotTile)
        let needed = vImageScale_ARGB8888(&src, &dst, nil, flags | vImage_Flags(kvImageGetTempBufferSize))
        var temp: UnsafeMutableRawPointer? = nil
        if needed > 0 {
            if needed > scaleTempCapacity {
                scaleTempBuffer?.deallocate()
                scaleTempBuffer = .allocate(byteCount: needed, alignment: 64)
                scaleTempCapacity = needed
            }
            temp = scaleTempBuffer
        }
        guard vImageScale_ARGB8888(&src, &dst, temp, flags) == kvImageNoError else {
            return nil
        }
        return image
    }

    /// Draws an image of another size into the pixels: fallback if `vImageScale_ARGB8888` declines.
    func draw(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(
            data: bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes,
            space: DarwinPictures.thumbnailColorSpace, bitmapInfo: DarwinPictures.thumbnailLayout.rawValue
        ) else { return nil }
        context.setBlendMode(.copy)
        // Transient mismatched frames arrive only briefly while SCStream.updateConfiguration
        // is in flight; fast bilinear avoids stalling the serial capture queue on Lanczos.
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return self.image
    }

    var image: CGImage? {
        let retained = Unmanaged.passRetained(self)
        guard let provider = CGDataProvider(
            dataInfo: retained.toOpaque(),
            data: UnsafeRawPointer(bytes),
            size: rowBytes * height,
            releaseData: { info, _, _ in
                if let info { Unmanaged<ThumbnailPixels>.fromOpaque(info).release() }
            }
        ) else {
            retained.release()
            return nil
        }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: rowBytes,
            space: DarwinPictures.thumbnailColorSpace,
            bitmapInfo: DarwinPictures.thumbnailLayout,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

/// The machine's answer to the picture port: ScreenCaptureKit streams for the cards, the window
/// server's first image of each, and the decoded desktop pictures. The kernel's want is kept as it
/// came; what the machine does with it is decided here.
package final class DarwinPictures: PicturePort {
    package final class WindowCapture: OverviewCapture {
        let windowID: WindowId
        fileprivate var stream: SCStream?
        fileprivate var streamLifetime: StreamLifetime?
        fileprivate var pixelWidth: Int
        fileprivate var pixelHeight: Int
        fileprivate var streamWidth: Int
        fileprivate var streamHeight: Int
        fileprivate var nativePixelScale: CGFloat = 1
        fileprivate var lastNativeWidth: Int = 0
        fileprivate var lastNativeHeight: Int = 0
        fileprivate var lastAppliedInterval: CMTime = .invalid
        fileprivate var configUpdateInFlight = false
        fileprivate var pendingConfig: (width: Int, height: Int, interval: CMTime)?
        fileprivate var tracedSurfaceSize: (width: Int, height: Int)?
        private let lock = UnfairLock()
        private var latestImage: CGImage?
        private var latestIsStream = false
        private var latestIsSeed = false
        private var pixelBuffers: [ThumbnailPixels] = []
        private var frames = 0
        private var firstFrameAt: CFAbsoluteTime?
        private var lastStreamFrameAt: CFAbsoluteTime?
        private var reconfiguredAt: CFAbsoluteTime = 0

        package init(windowID: WindowId, pixelWidth: Int, pixelHeight: Int, streamWidth: Int, streamHeight: Int) {
            self.windowID = windowID
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.streamWidth = streamWidth
            self.streamHeight = streamHeight
        }

        /// A picture this open took: a first image, as the tests hand one over.
        package func store(_ image: CGImage?) {
            lock.lock()
            latestImage = image
            latestIsStream = false
            latestIsSeed = false
            lock.unlock()
        }

        /// Moves the card to another size while frames may be arriving, and says whether anything
        /// changed. The four sizes move as one under the lock the frame copy takes.
        package func resize(storedWidth: Int, storedHeight: Int, streamWidth: Int, streamHeight: Int) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard pixelWidth != storedWidth || pixelHeight != storedHeight
                || self.streamWidth != streamWidth || self.streamHeight != streamHeight
            else { return false }
            pixelWidth = storedWidth
            pixelHeight = storedHeight
            self.streamWidth = streamWidth
            self.streamHeight = streamHeight
            return true
        }

        package var storedSize: (width: Int, height: Int) {
            lock.lock()
            defer { lock.unlock() }
            return (pixelWidth, pixelHeight)
        }

        /// Acquires a pixel buffer that no live `CGImage` shows: CoreAnimation keeps a handed-out
        /// image after the draw returns, so a buffer still shown is never written over. An idle
        /// one is reused, so steady-state streaming allocates nothing.
        private func acquireWritablePixels() -> ThumbnailPixels? {
            pixelBuffers.removeAll { $0.width != pixelWidth || $0.height != pixelHeight }
            for index in pixelBuffers.indices {
                if isKnownUniquelyReferenced(&pixelBuffers[index]) {
                    return pixelBuffers[index]
                }
            }
            guard let fresh = ThumbnailPixels(width: pixelWidth, height: pixelHeight) else { return nil }
            // A buffer dropped here lives as long as the image showing it; cap the pool to double-buffering.
            if pixelBuffers.count >= 2 { pixelBuffers.removeFirst() }
            pixelBuffers.append(fresh)
            return fresh
        }

        /// Fast 9-point alpha probe detecting completely blank/transparent buffers that
        /// ScreenCaptureKit transiently emits right after `SCStream.updateConfiguration` during
        /// a window resize. Real opaque/dark windows have non-zero alpha (`0xFF`).
        private static func isAllTransparent(
            _ base: UnsafeRawPointer,
            width: Int,
            height: Int,
            rowBytes: Int
        ) -> Bool {
            guard width > 0, height > 0, rowBytes >= width * 4 else { return false }
            let xs = [width / 4, width / 2, max(0, (width * 3) / 4)]
            let ys = [height / 4, height / 2, max(0, (height * 3) / 4)]
            for y in ys {
                let row = base.advanced(by: y * rowBytes)
                for x in xs {
                    let bgra = row.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
                    if (bgra & 0xFF00_0000) != 0 {
                        return false
                    }
                }
            }
            return true
        }

        /// Publishes the image and counts the frame together. Only a successful copy warrants an arrival.
        package func store(
            _ frame: CVPixelBuffer,
            at time: CFAbsoluteTime = CFAbsoluteTimeGetCurrent(),
            rejectBlank: Bool = false
        ) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA,
                CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
            else { return false }
            defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(frame) else {
                return false
            }
            let rowBytes = CVPixelBufferGetBytesPerRow(frame)
            let width = CVPixelBufferGetWidth(frame)
            let height = CVPixelBufferGetHeight(frame)
            // Keep showing the last valid image instead of flashing or sticking on solid black
            // when ScreenCaptureKit delivers an uninitialized transparent buffer mid-reconfigure.
            if rejectBlank, latestImage != nil,
                Self.isAllTransparent(base, width: width, height: height, rowBytes: rowBytes)
            {
                return false
            }
            guard let pixels = acquireWritablePixels() else {
                return false
            }
            let image: CGImage?
            if width == pixels.width, height == pixels.height {
                image = pixels.copy(rows: base, rowBytes: rowBytes)
            } else if let scaled = pixels.scale(rows: base, width: width, height: height, rowBytes: rowBytes) {
                image = scaled
            } else {
                guard let provider = CGDataProvider(
                    dataInfo: nil, data: base, size: rowBytes * height, releaseData: { _, _, _ in }
                ), let source = CGImage(
                    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                    space: DarwinPictures.thumbnailColorSpace, bitmapInfo: DarwinPictures.thumbnailLayout,
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
                ) else { return false }
                image = pixels.draw(source)
            }
            guard let image else { return false }
            latestImage = image
            latestIsStream = true
            latestIsSeed = false
            frames += 1
            if firstFrameAt == nil { firstFrameAt = time }
            lastStreamFrameAt = time
            return true
        }

        func markReconfigured(at time: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
            lock.lock()
            reconfiguredAt = time
            lock.unlock()
        }

        func isRecentlyReconfigured(at time: CFAbsoluteTime) -> Bool {
            lock.lock()
            let t = reconfiguredAt
            lock.unlock()
            return t > 0 && (time - t) <= 0.35
        }

        var lastReconfiguredAt: CFAbsoluteTime {
            lock.lock()
            defer { lock.unlock() }
            return reconfiguredAt
        }

        /// Replaces a stale/pre-resize thumbnail with a post-resize snapshot unless the live
        /// stream has already delivered an even fresher frame since the snapshot started.
        package func storePostResizeImage(_ image: CGImage, capturedAt: CFAbsoluteTime) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if let lastStream = lastStreamFrameAt, lastStream >= capturedAt {
                return false
            }
            latestImage = image
            latestIsStream = false
            latestIsSeed = false
            return true
        }

        func hasStreamFrame(since time: CFAbsoluteTime) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return (lastStreamFrameAt ?? 0) >= time
        }

        /// Runs `body` with the current image while the next frame waits to be copied in.
        @discardableResult
        public func withImage<T>(_ body: (CGImage) -> T) -> T? {
            lock.lock()
            defer { lock.unlock() }
            return latestImage.map(body)
        }

        /// A seed is a snapshot from an earlier slide, the oldest of the card's pictures: it fills
        /// an empty card only.
        func storeSeed(_ image: CGImage) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard latestImage == nil else { return false }
            latestImage = image
            latestIsStream = false
            latestIsSeed = true
            return true
        }

        /// The image the open requested is fresher than a seed and older than a streamed frame,
        /// which wins.
        func storeFirstImage(_ image: CGImage) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !latestIsStream else { return false }
            latestImage = image
            latestIsStream = false
            latestIsSeed = false
            return true
        }

        public func image() -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            return latestImage
        }

        /// A picture of this open: an image that is neither a seed nor missing. The card an open
        /// registers before its image lands is not fresh, or the reveal would pass on an empty board.
        fileprivate var isFresh: Bool {
            lock.lock()
            defer { lock.unlock() }
            return latestImage != nil && !latestIsSeed
        }

        func status(since open: CFAbsoluteTime) -> PictureStatus {
            lock.lock()
            defer { lock.unlock() }
            return PictureStatus(
                id: windowID,
                frames: frames,
                firstFrameMs: firstFrameAt.map { ($0 - open) * 1000.0 }
            )
        }
    }

    public static var authorized: Bool {
        CGPreflightScreenCaptureAccess()
    }

    private static let authorizationLock = UnfairLock()
    private static var authorization: (at: CFAbsoluteTime, allowed: Bool)?
    /// How long a denied preflight is cached; granted permission cannot be revoked without
    /// restarting the process under TCC, so a positive answer stays valid longer.
    static var authorizationMemory: CFAbsoluteTime = 2
    private static let grantedAuthorizationMemory: CFAbsoluteTime = 60

    private static var cachedAuthorization: Bool? {
        authorizationLock.lock()
        defer { authorizationLock.unlock() }
        guard let authorization else { return nil }
        let ttl = authorization.allowed ? grantedAuthorizationMemory : authorizationMemory
        return CFAbsoluteTimeGetCurrent() - authorization.at < ttl ? authorization.allowed : nil
    }

    /// `authorized` is a privacy-daemon round trip, 5.7 ms inside the daemon;
    /// a status reply asks at most this often.
    static var authorizedRecently: Bool {
        if let cached = cachedAuthorization { return cached }
        let allowed = CGPreflightScreenCaptureAccess()
        let now = CFAbsoluteTimeGetCurrent()
        authorizationLock.lock()
        authorization = (now, allowed)
        authorizationLock.unlock()
        return allowed
    }

    static func requestAuthorization() -> Bool {
        authorizedRecently || CGRequestScreenCaptureAccess()
    }

    package final class StreamLifetime {
        private enum State { case starting, running, retiring, finished }

        private let lock = UnfairLock()
        private var state: State = .starting
        private let activity: DispatchGroup
        private let stop: (@escaping () -> Void) -> Void

        package init(activity: DispatchGroup, stop: @escaping (@escaping () -> Void) -> Void) {
            self.activity = activity
            self.stop = stop
            activity.enter()
        }

        package func didStart(successfully: Bool) {
            enum Action { case none, leave, stop }
            let action: Action = lock.withLock {
                if !successfully {
                    guard state != .finished else { return .none }
                    state = .finished
                    return .leave
                }
                if state == .retiring {
                    state = .finished
                    return .stop
                }
                if state == .starting {
                    state = .running
                }
                return .none
            }
            switch action {
            case .none: break
            case .leave: activity.leave()
            case .stop: stop { [activity] in activity.leave() }
            }
        }

        package func retire() {
            let shouldStop: Bool = lock.withLock {
                switch state {
                case .starting:
                    state = .retiring
                    return false
                case .running:
                    state = .finished
                    return true
                case .retiring, .finished:
                    return false
                }
            }
            if shouldStop {
                stop { [activity] in activity.leave() }
            }
        }
    }

    private let streamActivity = DispatchGroup()
    private var captures: [WindowId: WindowCapture] = [:]
    private var outputs: [WindowId: StreamOutputBox] = [:]
    /// Bounded LRU cache of already-downscaled slot-sized thumbnails kept briefly across
    /// close/reopen so inactive workspace cards are seeded immediately on quick reopen, then
    /// purged when the overview stays idle.
    private var retainedThumbnails: [WindowId: (slot: PictureSize, image: CGImage, bytes: Int, touchedAt: CFAbsoluteTime)] = [:]
    private var retainedThumbnailBytes = 0
    private static let maxRetainedThumbnails = 16
    private static let maxRetainedThumbnailBytes = 8 * 1024 * 1024
    private var idlePurgeWork: DispatchWorkItem?
    package var idlePurgeDelay: TimeInterval = 30
    private let queue = DispatchQueue(label: "wm.capture", qos: .userInteractive)
    /// First images run up to four at a time so concurrent native-resolution WindowServer captures
    /// before downscaling do not spike peak physical footprint on Retina displays.
    package static let firstImageConcurrency = 4

    private let imageQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "wm.windowImage"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = firstImageConcurrency
        return queue
    }()
    private var requestedImages: Set<WindowId> = []
    private var pendingFirstImages: Set<WindowId> = []
    private var deferredStreamSync: DispatchWorkItem?
    private var pendingStreamSync: (windows: [PreparedStream], interval: CMTime, generation: UInt64)?
    private var pendingPostResizeIDs: Set<WindowId> = []
    private var postResizeWork: DispatchWorkItem?
    private var postResizeFollowUpWork: DispatchWorkItem?
    /// Coalesced stream frame arrivals waiting for one main-queue flush.
    private let arrivalLock = UnfairLock()
    private var pendingArrivals: [WindowId] = []
    private var pendingArrivalGeneration: UInt64 = 0
    private var arrivalFlushScheduled = false
    /// The cards of this open whose first image was refused and that no seed or stream frame has
    /// filled since. The kernel hears each once; the capture image trace names it.
    private var refusedImages: Set<WindowId> = []
    private let wallpapers: WallpaperCache
    /// The kernel's last want, as it came.
    private var demand: PictureWant?
    /// The demand's tables, read with it once: what is wanted and the size of each card's slot and
    /// window. They were built again at every read, three times in a refresh alone. (Dec 18)
    private var wanted: Set<WindowId> = []
    private var slotSizes: [WindowId: PictureSize] = [:]
    private var nativeSizes: [WindowId: PictureSize] = [:]
    private var isOpen = false
    private(set) var openedAt: CFAbsoluteTime?
    /// Counts the opens from closed. Everything the machine answers for an open carries the count it
    /// was asked under, and an answer of an earlier open lands nowhere.
    package private(set) var openGeneration: UInt64 = 0
    private var enumerationInFlight = false
    private var enumerationPending = false
    package static let fallbackMaximumPixelDimension = 1600

    private var enumeratedWanted: Set<WindowId> = []
    private var enumeratedSlots: [WindowId: PictureSize] = [:]
    private var enumeratedNatives: [WindowId: PictureSize] = [:]
    private var enumerationSatisfied = false
    /// When an unsatisfied enumeration may run again, and how long its last failure waits. A
    /// wanted window ScreenCaptureKit does not know, or refuses to stream, fails the same way at
    /// once, and `refresh` runs on every relayout while the overview presents: without a pause
    /// the enumeration, which asks replayd for every window, would run back to back for as long
    /// as the overview shows that window.
    private var enumerationRetryAt: CFAbsoluteTime = 0
    private var enumerationRetryDelay: CFTimeInterval = 0

    package static let maximumStreamDimension = 4096

    /// Where what the machine delivers is said; the kernel, weakly.
    package weak var arrivals: (any PictureArrivals)?

    package init(wallpaper: WallpaperCache = WallpaperCache()) {
        wallpapers = wallpaper
        // Prewarm the Screen Recording TCC preflight off the main thread so the first overview
        // open does not stall on cold tccd IPC.
        if Self.cachedAuthorization == nil {
            DispatchQueue.global(qos: .utility).async {
                _ = Self.authorizedRecently
            }
        }
    }

    package func ready() -> Set<WindowId> {
        Set(captures.compactMap { id, capture in
            capture.image() == nil ? nil : id
        })
    }

    package func fresh() -> Set<WindowId> {
        Set(captures.compactMap { id, capture in
            capture.isFresh ? id : nil
        })
    }

    package func picture(_ id: WindowId) -> (any OverviewCapture)? {
        captures[id]
    }

    /// The memoized preflight; a status reply asks at most this often.
    package func authorization() -> Bool {
        Self.authorizedRecently
    }

    package func wallpaper(for screen: NSScreen) -> CGImage? {
        wallpaper(forKey: WallpaperCache.ScreenKey(screen), resolving: { wallpapers.request(for: screen) })
    }

    /// The wallpaper of a screen when it is decoded; nil, and a decode started, when it is not
    /// (Dec 18). The slide that shows a cover decodes nothing on the main thread: its cover
    /// falls back to the captured display, and the next slide finds the picture.
    package func wallpaper(forKey key: WallpaperCache.ScreenKey, resolving request: () -> WallpaperCache.Request?) -> CGImage? {
        guard let request = wallpapers.request(key: key, resolving: request) else { return nil }
        if Thread.isMainThread {
            if !isOpen { scheduleIdlePurge() }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isOpen else { return }
                self.scheduleIdlePurge()
            }
        }
        if let image = wallpapers.cachedImage(for: request) { return image }
        wallpapers.prewarm(for: request)
        return nil
    }

    /// Enumerating asks replayd for every window on the system and decodes each one; it is only
    /// worth that when at least one wanted window has no live stream yet. Resizes of already
    /// streaming windows are applied directly via `SCStream.updateConfiguration` without asking
    /// replayd again.
    private var hasUnstreamedWanted: Bool {
        wanted.contains { captures[$0]?.stream == nil }
    }

    private var needsEnumeration: Bool {
        guard hasUnstreamedWanted else { return false }
        if wanted != enumeratedWanted {
            return true
        }
        return !enumerationSatisfied && CFAbsoluteTimeGetCurrent() >= enumerationRetryAt
    }

    /// Marks the enumeration unsatisfied and holds the next one back twice as long as the last
    /// one waited, from a tenth of a second to two: a window that fails every time is asked at a
    /// pace, one that failed once is asked again soon. The retry is scheduled here because
    /// nothing else asks while the demand stands still.
    private func deferEnumeration() {
        enumerationSatisfied = false
        enumerationRetryDelay = min(max(enumerationRetryDelay, 0.05) * 2, 2)
        enumerationRetryAt = CFAbsoluteTimeGetCurrent() + enumerationRetryDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + enumerationRetryDelay) { [weak self] in
            self?.refresh()
        }
    }

    /// The interval as a time to the microsecond. The config takes any count of milliseconds
    /// from 8 up: one that does not divide a thousand was cut to the scale below it, and one
    /// past a second had no scale at all.
    package static func interval(milliseconds: Double) -> CMTime {
        CMTime(value: Int64((milliseconds * 1_000).rounded()), timescale: 1_000_000)
    }

    package static func outputDimensions(
        nativeWidth: Int,
        nativeHeight: Int,
        maximumDimension: Int = fallbackMaximumPixelDimension
    ) -> (width: Int, height: Int) {
        let width = max(nativeWidth, 1)
        let height = max(nativeHeight, 1)
        let longest = max(width, height)
        guard maximumDimension > 0, longest > maximumDimension else {
            return (width: width, height: height)
        }
        let scale = Double(maximumDimension) / Double(longest)
        return (
            width: max(Int((Double(width) * scale).rounded()), 1),
            height: max(Int((Double(height) * scale).rounded()), 1)
        )
    }

    package static func outputDimensions(
        nativeWidth: Int,
        nativeHeight: Int,
        slotWidth: Int?,
        slotHeight: Int?
    ) -> (width: Int, height: Int) {
        if let slotWidth, let slotHeight, slotWidth > 0, slotHeight > 0 {
            let nativeLongest = max(max(nativeWidth, 1), max(nativeHeight, 1))
            let slotLongest = max(slotWidth, slotHeight)
            if slotLongest > nativeLongest {
                let scale = Double(nativeLongest) / Double(slotLongest)
                return (
                    width: max(Int((Double(slotWidth) * scale).rounded()), 1),
                    height: max(Int((Double(slotHeight) * scale).rounded()), 1)
                )
            }
            return (width: slotWidth, height: slotHeight)
        }
        return outputDimensions(nativeWidth: nativeWidth, nativeHeight: nativeHeight)
    }

    /// A stream is configured at its card's size, and never larger than its window: the window
    /// server scales the frame, so a frame arrives at the size it is stored at. The daemon
    /// scales only what the window server could not, which is nothing while the stream keeps
    /// its configuration.
    package static func streamDimensions(
        nativeWidth: Int,
        nativeHeight: Int,
        slotWidth: Int?,
        slotHeight: Int?,
        maximumDimension: Int = maximumStreamDimension
    ) -> (width: Int, height: Int) {
        let target: (width: Int, height: Int)
        if let slotWidth, let slotHeight, slotWidth > 0, slotHeight > 0 {
            target = outputDimensions(
                nativeWidth: nativeWidth, nativeHeight: nativeHeight,
                slotWidth: slotWidth, slotHeight: slotHeight
            )
        } else {
            target = outputDimensions(
                nativeWidth: nativeWidth, nativeHeight: nativeHeight, maximumDimension: maximumDimension
            )
        }
        guard max(target.width, target.height) > maximumDimension else { return target }
        return outputDimensions(
            nativeWidth: target.width, nativeHeight: target.height, maximumDimension: maximumDimension
        )
    }

    package func want(_ want: PictureWant) {
        demand = want
        wanted.removeAll(keepingCapacity: true)
        slotSizes.removeAll(keepingCapacity: true)
        nativeSizes.removeAll(keepingCapacity: true)
        for (id, card) in want.cards {
            wanted.insert(id)
            if let slot = card.slot { slotSizes[id] = slot }
            if let native = card.native { nativeSizes[id] = native }
        }
        switch want.stage {
        case .open(let seeds):
            if !isOpen {
                open(seeds: seeds)
                return
            }
        case .closed:
            if isOpen { close() }
            return
        case .none:
            break
        }
        guard isOpen else { return }
        // Request immediate first snapshots for newly appeared windows while overview is already open.
        if wanted.contains(where: { !requestedImages.contains($0) }) {
            requestFirstImages()
        }
        refresh()
    }

    private func open(seeds: [WindowId: CGImage]) {
        isOpen = true
        idlePurgeWork?.cancel()
        idlePurgeWork = nil
        openGeneration &+= 1
        openedAt = CFAbsoluteTimeGetCurrent()
        requestedImages.removeAll()
        refusedImages.removeAll()
        pendingFirstImages.removeAll()
        pendingStreamSync = nil
        deferredStreamSync?.cancel()
        deferredStreamSync = nil
        pendingPostResizeIDs.removeAll()
        postResizeWork?.cancel()
        postResizeWork = nil
        postResizeFollowUpWork?.cancel()
        postResizeFollowUpWork = nil
        pruneRetainedThumbnails(keeping: wanted)
        seedFromRetainedThumbnails(excluding: Set(seeds.keys))
        seedFromSnapshots(seeds)
        requestFirstImages()
        enumerationSatisfied = false
        enumerationRetryAt = 0
        enumerationRetryDelay = 0
        if Self.windowImageFunction != nil, !requestedImages.isEmpty {
            // Let every card's CGWindowListCreateImage finish before SCStream.startCapture()
            // hits WindowServer (starting streams early stalls remaining snapshots by ~300 ms).
            // SCShareableContent metadata enumeration still runs in parallel via refresh() below
            // and stashes its prepared filters until the first images land or the cap elapses.
            pendingFirstImages = requestedImages
            let generation = openGeneration
            let work = DispatchWorkItem { [weak self] in
                self?.triggerDeferredStreamSync(generation: generation)
            }
            deferredStreamSync = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
        refresh()
    }

    private func triggerDeferredStreamSync(generation: UInt64) {
        guard isOpen, openGeneration == generation else { return }
        deferredStreamSync?.cancel()
        deferredStreamSync = nil
        pendingFirstImages.removeAll()
        if let stashed = pendingStreamSync, stashed.generation == generation {
            pendingStreamSync = nil
            syncStreams(with: stashed.windows, interval: stashed.interval)
        }
    }

    private func close() {
        isOpen = false
        deferredStreamSync?.cancel()
        deferredStreamSync = nil
        pendingFirstImages.removeAll()
        pendingStreamSync = nil
        pendingPostResizeIDs.removeAll()
        postResizeWork?.cancel()
        postResizeWork = nil
        postResizeFollowUpWork?.cancel()
        postResizeFollowUpWork = nil
        arrivalLock.lock()
        pendingArrivals.removeAll(keepingCapacity: true)
        arrivalFlushScheduled = false
        arrivalLock.unlock()
        imageQueue.cancelAllOperations()
        retainCurrentThumbnails()
        stopAllStreams()
        scheduleIdlePurge()
    }

    private func scheduleIdlePurge() {
        idlePurgeWork?.cancel()
        guard idlePurgeDelay > 0 else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isOpen else { return }
            self.purgeIdleCaches()
        }
        idlePurgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + idlePurgeDelay, execute: work)
    }

    package func purgeIdleCaches() {
        idlePurgeWork?.cancel()
        idlePurgeWork = nil
        guard !isOpen else { return }
        retainedThumbnails.removeAll()
        retainedThumbnailBytes = 0
        wallpapers.evictAll()
        malloc_zone_pressure_relief(nil, 0)
    }

    package var retainedThumbnailCount: Int {
        retainedThumbnails.count
    }

    private func pruneRetainedThumbnails(keeping alive: Set<WindowId>) {
        guard !retainedThumbnails.isEmpty else { return }
        for (id, entry) in retainedThumbnails where !alive.contains(id) {
            retainedThumbnails[id] = nil
            retainedThumbnailBytes -= entry.bytes
        }
    }

    private func retainCurrentThumbnails() {
        let now = CFAbsoluteTimeGetCurrent()
        for (id, capture) in captures {
            guard let image = capture.image() else { continue }
            let slot = PictureSize(width: image.width, height: image.height)
            let bytes = image.bytesPerRow * image.height
            if let existing = retainedThumbnails[id] {
                retainedThumbnailBytes -= existing.bytes
            }
            retainedThumbnails[id] = (slot: slot, image: image, bytes: bytes, touchedAt: now)
            retainedThumbnailBytes += bytes
        }
        while retainedThumbnails.count > Self.maxRetainedThumbnails
            || retainedThumbnailBytes > Self.maxRetainedThumbnailBytes,
            let oldest = retainedThumbnails.min(by: { $0.value.touchedAt < $1.value.touchedAt })
        {
            retainedThumbnails[oldest.key] = nil
            retainedThumbnailBytes -= oldest.value.bytes
        }
    }

    private func seedFromRetainedThumbnails(excluding explicitSeeds: Set<WindowId>) {
        guard !retainedThumbnails.isEmpty else { return }
        var readySeeds: [(WindowId, CGImage)] = []
        for id in wanted where !explicitSeeds.contains(id) && captures[id] == nil {
            guard let cached = retainedThumbnails[id] else { continue }
            // Reuse any retained thumbnail as an immediate seed even if the card slot size
            // shifted since the last open: the overview reveals immediately while fresh
            // slot-sized captures/streams replace the seed in the background.
            readySeeds.append((id, cached.image))
        }
        if !readySeeds.isEmpty {
            installSeededSnapshots(readySeeds)
        }
    }

    /// The seeds are fitted to their cards in parallel off the main thread and installed on the
    /// main queue, in the open they were fitted for; a close and an open in between leaves them out.
    private func seedFromSnapshots(_ seeds: [WindowId: CGImage]) {
        let candidates = seeds.filter { wanted.contains($0.key) && captures[$0.key] == nil }
        guard !candidates.isEmpty else { return }
        let list = Array(candidates)
        let slots = slotSizes
        let generation = openGeneration
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let seeded: [(WindowId, CGImage)]
            if list.count == 1 {
                let (id, image) = list[0]
                let fitted = Self.outputDimensions(nativeWidth: image.width, nativeHeight: image.height)
                let slot = slots[id] ?? PictureSize(width: fitted.width, height: fitted.height)
                seeded = [(id, Self.downscale(image, toWidth: slot.width, height: slot.height))]
            } else {
                let storage = UnsafeMutablePointer<(WindowId, CGImage)?>.allocate(capacity: list.count)
                storage.initialize(repeating: nil, count: list.count)
                defer {
                    storage.deinitialize(count: list.count)
                    storage.deallocate()
                }
                DispatchQueue.concurrentPerform(iterations: list.count) { index in
                    autoreleasepool {
                        let (id, image) = list[index]
                        let fitted = Self.outputDimensions(nativeWidth: image.width, nativeHeight: image.height)
                        let slot = slots[id] ?? PictureSize(width: fitted.width, height: fitted.height)
                        storage[index] = (id, Self.downscale(image, toWidth: slot.width, height: slot.height))
                    }
                }
                var out: [(WindowId, CGImage)] = []
                out.reserveCapacity(list.count)
                for index in 0..<list.count {
                    if let item = storage[index] { out.append(item) }
                }
                seeded = out
            }
            DispatchQueue.main.async { [weak self] in
                self?.seedsLanded(seeded, generation: generation)
            }
        }
    }

    package func seedsLanded(_ seeded: [(WindowId, CGImage)], generation: UInt64) {
        guard isOpen, openGeneration == generation else { return }
        installSeededSnapshots(seeded)
    }

    package func installSeededSnapshots(_ seeded: [(WindowId, CGImage)]) {
        for (id, image) in seeded where wanted.contains(id) {
            if let capture = captures[id] {
                if capture.storeSeed(image) { imageArrived(id) }
                continue
            }
            let created = WindowCapture(
                windowID: id,
                pixelWidth: image.width,
                pixelHeight: image.height,
                streamWidth: 0,
                streamHeight: 0
            )
            _ = created.storeSeed(image)
            captures[id] = created
            imageArrived(id)
        }
    }

    /// ScreenCaptureKit starts the streams one after another, so the card that waits for one shows
    /// nothing until then. Ask for every card's image before the first stream of this open. When the
    /// presented monitor's active workspace has non-overlapping visible tiled windows, capture them
    /// in a single WindowServer IPC and crop zero-copy per card.
    package func requestFirstImages() {
        let open = openedAt
        let generation = openGeneration
        let slots = slotSizes
        let natives = nativeSizes
        let priorityIDs = Set(demand?.order ?? [])
        var batchTargets: [(id: WindowId, frame: Box, slot: PictureSize, native: PictureSize?)] = []
        var batchCaptureRect: Box?
        var batchIDs: Set<WindowId> = []
        let canUseBatch: Bool = {
            #if DEBUG
            if imageTaker != nil { return false }
            #endif
            return Self.windowImageFunction != nil
        }()
        if canUseBatch, let batch = demand?.batchCapture, batch.windows.count >= 2 {
            var candidates: [(id: WindowId, frame: Box, slot: PictureSize, native: PictureSize?)] = []
            for id in orderedWantedIDs {
                guard let frame = batch.windows[id], !requestedImages.contains(id) else { continue }
                let size = Self.imageRequestSize(slot: slots[id])
                candidates.append((id: id, frame: frame, slot: size, native: natives[id]))
            }
            if candidates.count >= 2 {
                batchTargets = candidates
                batchCaptureRect = batch.captureRect
                batchIDs = Set(candidates.map(\.id))
            }
        }

        if let captureRect = batchCaptureRect, !batchTargets.isEmpty {
            for target in batchTargets {
                if captures[target.id] == nil {
                    captures[target.id] = WindowCapture(
                        windowID: target.id,
                        pixelWidth: target.slot.width,
                        pixelHeight: target.slot.height,
                        streamWidth: target.slot.width,
                        streamHeight: target.slot.height
                    )
                }
                requestedImages.insert(target.id)
            }
            let targets = batchTargets
            let op = BlockOperation()
            op.queuePriority = .veryHigh
            op.addExecutionBlock { [weak self, weak op] in
                guard let op, !op.isCancelled, let self else { return }
                let results = self.batchWindowImages(
                    captureRect: captureRect,
                    targets: targets,
                    isCancelled: { op.isCancelled }
                )
                guard !op.isCancelled else { return }
                DispatchQueue.main.async {
                    for (id, image) in results {
                        self.firstImageLanded(id, image: image, open: open, generation: generation)
                    }
                }
            }
            imageQueue.addOperation(op)
        }

        for id in orderedWantedIDs where !batchIDs.contains(id) {
            let size = Self.imageRequestSize(slot: slots[id])
            let native = natives[id]
            if captures[id] == nil {
                captures[id] = WindowCapture(
                    windowID: id,
                    pixelWidth: size.width,
                    pixelHeight: size.height,
                    streamWidth: size.width,
                    streamHeight: size.height
                )
            }
            guard requestedImages.insert(id).inserted else { continue }
            let op = BlockOperation()
            if priorityIDs.contains(id) {
                op.queuePriority = .veryHigh
            }
            op.addExecutionBlock { [weak self, weak op] in
                guard let op, !op.isCancelled, let self else { return }
                let image = self.windowImage(
                    for: id, width: size.width, height: size.height, native: native
                )
                guard !op.isCancelled else { return }
                DispatchQueue.main.async {
                    self.firstImageLanded(id, image: image, open: open, generation: generation)
                }
            }
            imageQueue.addOperation(op)
        }
    }

    package func firstImageLanded(
        _ id: WindowId, image: CGImage?, open: CFAbsoluteTime?, generation: UInt64
    ) {
        if isOpen, openGeneration == generation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let updated = noteFirstImage(id, image)
            CATransaction.commit()
            if updated {
                CATransaction.flush()
            }
            if pendingFirstImages.remove(id) != nil, pendingFirstImages.isEmpty, deferredStreamSync != nil {
                // Schedule stream startup on the next turn so the overview reveal + CATransaction.flush
                // triggered by noteFirstImage lands on screen before SCStream creation runs on main.
                DispatchQueue.main.async { [weak self] in
                    self?.triggerDeferredStreamSync(generation: generation)
                }
            }
        }
        let after = open.map { Trace.ms($0) } ?? "-"
        Trace.log(
            "capture image id=\(id) ok=\(image != nil) refused=\(refusedImages.contains(id)) "
                + "w=\(image?.width ?? 0) h=\(image?.height ?? 0) after_ms=\(after)"
        )
    }

    @discardableResult
    package func noteFirstImage(_ id: WindowId, _ image: CGImage?) -> Bool {
        guard wanted.contains(id) else { return false }
        if let image {
            if let capture = captures[id], capture.storeFirstImage(image) {
                imageArrived(id)
                return true
            }
        } else if captures[id]?.isFresh != true, refusedImages.insert(id).inserted {
            arrivals?.pictureRefused(id)
        }
        return false
    }

    /// A stream's frame reached the main queue: news only in the open the stream was started in.
    package func frameLanded(_ id: WindowId, generation: UInt64) {
        guard isOpen, openGeneration == generation, wanted.contains(id) else { return }
        imageArrived(id)
    }

    package func imageArrived(_ id: WindowId) {
        refusedImages.remove(id)
        arrivals?.pictureArrived(id)
    }

    /// The stored size of a card's first image: the card's slot, or a plain default before the
    /// engine has laid the card out.
    package static func imageRequestSize(slot: PictureSize?) -> PictureSize {
        slot ?? PictureSize(width: 160, height: 200)
    }

    /// The pixel layout of every bitmap a card shows: the stream frames, the first images and the
    /// seeds. It is the layout of the card's layer backing store. A card that draws an image in
    /// another layout makes CoreGraphics keep a converted copy of that image: with RGBA first
    /// images the daemon held 150 MB eight seconds after the seventh close and was still growing,
    /// in this layout 128 MB and flat.
    static let thumbnailLayout = CGBitmapInfo(
        rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    )
    /// sRGB, the colour space of the overlay panel (Dec 18): a picture in another one is matched
    /// on every draw into the panel.
    static let thumbnailColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Whether a picture already is what a card shows: eight-bit BGRA, premultiplied, in sRGB.
    /// Alpha is an enumeration in the low five bits of the bitmap info, not a flag (Dec 19): read
    /// as one, `raw & alpha == alpha` took noneSkipFirst (the BGRX of an opaque capture), last and
    /// alphaOnly for premultipliedFirst, and a slot-sized capture came back as it was.
    static func isInThumbnailFormat(_ image: CGImage) -> Bool {
        let raw = image.bitmapInfo.rawValue
        return image.bitsPerComponent == 8 && image.bitsPerPixel == 32
            && raw & CGBitmapInfo.alphaInfoMask.rawValue == CGImageAlphaInfo.premultipliedFirst.rawValue
            && raw & CGBitmapInfo.byteOrderMask.rawValue == CGBitmapInfo.byteOrder32Little.rawValue
            && !image.bitmapInfo.contains(.floatComponents) && image.colorSpace == thumbnailColorSpace
    }

    package static func downscale(
        _ image: CGImage, toWidth width: Int, height: Int, forceCopy: Bool = false
    ) -> CGImage {
        guard width > 0, height > 0 else { return image }
        // A picture the size of its slot in another layout is redrawn too (Dec 18): passed through,
        // it made CoreGraphics keep a converted copy of it for every card that drew it.
        // Cropped sub-images from a display capture pass `forceCopy: true` so the returned image
        // never retains the full-display CGDataProvider (~23 MiB on Retina).
        if !forceCopy, image.width == width, image.height == height, isInThumbnailFormat(image) {
            return image
        }
        guard
            let bitmap = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: thumbnailColorSpace,
                bitmapInfo: thumbnailLayout.rawValue
            )
        else { return image }
        bitmap.setBlendMode(.copy)
        bitmap.interpolationQuality = (image.width == width && image.height == height) ? .none : .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bitmap.makeImage() ?? image
    }

    /// Chooses whether a first-frame `CGWindowListCreateImage` snapshot can safely use
    /// `.nominalResolution` (1x) without introducing a second fractional resample: exact 1x matches
    /// need only a format copy, and cards at or below half of nominal (4+ workspaces or sidebar
    /// previews) pre-decimate cleanly at 2:1 while transferring 4x fewer pixels. Intermediate and
    /// larger cards use `.bestResolution` so the card is downsampled once at high quality.
    package static func captureResolutionOption(
        slotWidth: Int,
        slotHeight: Int,
        native: PictureSize?
    ) -> CGWindowImageOption {
        guard let native, native.width > 0, native.height > 0,
            slotWidth > 0, slotHeight > 0
        else {
            return .bestResolution
        }
        let exactNominal = slotWidth == native.width && slotHeight == native.height
        let halfNominalOrSmaller = slotWidth <= native.width / 2 && slotHeight <= native.height / 2
        return (exactNominal || halfNominalOrSmaller) ? .nominalResolution : .bestResolution
    }

    /// `CGWindowListCreateImage` is obsoleted in the SDK, so it is resolved by name at run time. A
    /// system that drops the symbol keeps today's path: the cards wait for their streams.
    private typealias WindowImageFunction =
        @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    private static let windowImageFunction: WindowImageFunction? = {
        // `RTLD_DEFAULT` is `(void *) -2`; the SDK's macro does not import into Swift.
        let searchAllImages = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(searchAllImages, "CGWindowListCreateImage") else {
            FileHandle.standardError.write(
                Data(
                    "[wm] CGWindowListCreateImage is not available; the cards wait for their streams\n"
                        .utf8
                )
            )
            return nil
        }
        return unsafeBitCast(symbol, to: WindowImageFunction.self)
    }()

    /// The call captures the window at its native resolution. The card only shows the stored size,
    /// and keeping the full one alive past the downscale costs tens of MB per window.
    #if DEBUG
    /// A test image source replaces window snapshots and disables live stream enumeration.
    package var imageTaker: ((WindowId, Int, Int) -> CGImage?)?
    #endif

    package static func cropRect(
        windowFrame: Box,
        captureRect: Box,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGRect? {
        guard captureRect.width > 0, captureRect.height > 0, imageWidth > 0, imageHeight > 0 else { return nil }
        let scaleX = Double(imageWidth) / captureRect.width
        let scaleY = Double(imageHeight) / captureRect.height
        let rect = CGRect(
            x: (windowFrame.x - captureRect.x) * scaleX,
            y: (windowFrame.y - captureRect.y) * scaleY,
            width: windowFrame.width * scaleX,
            height: windowFrame.height * scaleY
        ).integral
        let bounds = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
        let clipped = rect.intersection(bounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        return clipped
    }

    /// Returns target window IDs that have a non-batch window positioned in front of them in
    /// WindowServer's front-to-back order with overlapping bounds (such as a floating window,
    /// Notification Center banner, or unmanaged popup). Occluded cards fall back to per-window
    /// capture so foreign windows never bleed into a cropped overview card.
    package static func occludedBatchWindowIDs(
        targets: [(id: WindowId, frame: Box)],
        onScreenWindows: [CGWindowSnapshot],
        ownPID: pid_t
    ) -> Set<WindowId> {
        guard !targets.isEmpty else { return [] }
        var remaining: [WindowId: Box] = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.frame) })
        var occluded: Set<WindowId> = []
        for window in onScreenWindows {
            if remaining.isEmpty { break }
            if window.layer < 0 || window.pid == ownPID { continue }
            if remaining.removeValue(forKey: window.id) != nil { continue }
            guard let bounds = window.bounds, bounds.width >= 1, bounds.height >= 1 else { continue }
            for (targetID, targetFrame) in remaining where bounds.overlaps(targetFrame) {
                occluded.insert(targetID)
            }
            for id in occluded { remaining.removeValue(forKey: id) }
        }
        return occluded
    }

    private func batchWindowImages(
        captureRect: Box,
        targets: [(id: WindowId, frame: Box, slot: PictureSize, native: PictureSize?)],
        isCancelled: () -> Bool = { false }
    ) -> [(WindowId, CGImage?)] {
        guard !isCancelled() else { return [] }
        guard let windowImageFunction = Self.windowImageFunction else {
            return targets.map { ($0.id, nil) }
        }
        let occludedIDs: Set<WindowId>
        if let onScreen = AXKernel.cachedOnScreenWindowList(caller: "batchWindowImages") {
            occludedIDs = Self.occludedBatchWindowIDs(
                targets: targets.map { ($0.id, $0.frame) },
                onScreenWindows: onScreen,
                ownPID: getpid()
            )
        } else {
            occludedIDs = Set(targets.map(\.id))
        }
        guard !isCancelled() else { return [] }

        let unoccluded = targets.filter { !occludedIDs.contains($0.id) }
        let captured: CGImage?
        if unoccluded.count >= 2 {
            let allNominal = unoccluded.allSatisfy { target in
                Self.captureResolutionOption(
                    slotWidth: target.slot.width,
                    slotHeight: target.slot.height,
                    native: target.native
                ) == .nominalResolution
            }
            let resolutionOption: CGWindowImageOption = allNominal ? .nominalResolution : .bestResolution
            let cgRect = CGRect(
                x: captureRect.x, y: captureRect.y, width: captureRect.width, height: captureRect.height
            )
            captured = autoreleasepool {
                Trace.Metrics.record(.wsDisplayCapture)
                return windowImageFunction(
                    cgRect,
                    CGWindowListOption.optionOnScreenOnly.rawValue,
                    kCGNullWindowID,
                    CGWindowImageOption.boundsIgnoreFraming.rawValue | resolutionOption.rawValue
                )?.takeRetainedValue()
            }
        } else {
            captured = nil
        }
        guard !isCancelled() else { return [] }

        guard let captured else {
            var results: [(WindowId, CGImage?)] = []
            results.reserveCapacity(targets.count)
            for target in targets {
                if isCancelled() { return [] }
                results.append((
                    target.id,
                    self.windowImage(
                        for: target.id, width: target.slot.width, height: target.slot.height, native: target.native
                    )
                ))
            }
            return results
        }
        let count = targets.count
        let storage = UnsafeMutablePointer<(WindowId, CGImage?)?>.allocate(capacity: count)
        storage.initialize(repeating: nil, count: count)
        defer {
            storage.deinitialize(count: count)
            storage.deallocate()
        }
        DispatchQueue.concurrentPerform(iterations: count) { index in
            if isCancelled() { return }
            autoreleasepool {
                let target = targets[index]
                if !occludedIDs.contains(target.id),
                    let rect = Self.cropRect(
                        windowFrame: target.frame,
                        captureRect: captureRect,
                        imageWidth: captured.width,
                        imageHeight: captured.height
                    ),
                    let cropped = captured.cropping(to: rect)
                {
                    if isCancelled() { return }
                    storage[index] = (
                        target.id,
                        Self.downscale(
                            cropped, toWidth: target.slot.width, height: target.slot.height,
                            forceCopy: true
                        )
                    )
                } else {
                    if isCancelled() { return }
                    storage[index] = (
                        target.id,
                        self.windowImage(
                            for: target.id, width: target.slot.width, height: target.slot.height, native: target.native
                        )
                    )
                }
            }
        }
        if isCancelled() { return [] }
        var results: [(WindowId, CGImage?)] = []
        results.reserveCapacity(count)
        for index in 0..<count {
            if let entry = storage[index] { results.append(entry) }
        }
        return results
    }

    private func windowImage(
        for id: WindowId, width: Int, height: Int, native: PictureSize? = nil
    ) -> CGImage? {
        #if DEBUG
        if let imageTaker { return imageTaker(id, width, height) }
        #endif
        guard let windowImageFunction = Self.windowImageFunction else { return nil }
        let resolutionOption = Self.captureResolutionOption(
            slotWidth: width,
            slotHeight: height,
            native: native
        )
        return autoreleasepool {
            Trace.Metrics.record(.wsWindowImage)
            guard
                let raw = windowImageFunction(
                    .null,
                    CGWindowListOption.optionIncludingWindow.rawValue,
                    CGWindowID(truncatingIfNeeded: id),
                    CGWindowImageOption.boundsIgnoreFraming.rawValue | resolutionOption.rawValue
                )
            else { return nil }
            return Self.downscale(raw.takeRetainedValue(), toWidth: width, height: height)
        }
    }

    package var liveStreams: Int {
        captures.values.lazy.filter { $0.stream != nil }.count
    }

    private func stopAllStreams() {
        let existing = Array(captures.values)
        captures.removeAll()
        outputs.removeAll()
        for capture in existing { retireStream(in: capture) }
    }

    package func status() -> [PictureStatus] {
        guard let openedAt else { return [] }
        return captures.values
            .sorted { $0.windowID < $1.windowID }
            .map { $0.status(since: openedAt) }
    }

    private func retireStream(in capture: WindowCapture) {
        capture.streamLifetime?.retire()
        capture.streamLifetime = nil
        capture.stream = nil
    }

    package func drain(_ completed: @escaping (Bool) -> Void) {
        if isOpen { close() }
        idlePurgeWork?.cancel()
        idlePurgeWork = nil
        retainedThumbnails.removeAll()
        retainedThumbnailBytes = 0
        wallpapers.evictAll()
        let timeout = DispatchWorkItem { completed(false) }
        streamActivity.notify(queue: .main) {
            guard !timeout.isCancelled else { return }
            timeout.cancel()
            completed(true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard !timeout.isCancelled else { return }
            timeout.perform()
            timeout.cancel()
        }
    }

    private func streamConfiguration(
        interval: CMTime,
        pixelWidth: Int,
        pixelHeight: Int
    ) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = pixelWidth
        configuration.height = pixelHeight
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = interval
        configuration.showsCursor = false
        // A queue of one buffer gets a stream no frame after its first (measured on macOS 26: a window
        // redrawing at 30 Hz left its thumbnail at its first frame). Two let it follow the window.
        configuration.queueDepth = 2
        configuration.scalesToFit = true
        // Steady-state card slots match window aspect ratios 1:1; during transient resizes
        // after an overview drop, filling the card avoids ScreenCaptureKit's black pillarbox/letterbox bars.
        configuration.preservesAspectRatio = false
        configuration.captureResolution = .best
        return configuration
    }

    private func applyConfiguration(to capture: WindowCapture, interval: CMTime) {
        guard let stream = capture.stream else { return }
        let width = capture.streamWidth
        let height = capture.streamHeight
        if capture.configUpdateInFlight {
            capture.pendingConfig = (width: width, height: height, interval: interval)
            return
        }
        capture.configUpdateInFlight = true
        capture.lastAppliedInterval = interval
        let configuration = streamConfiguration(
            interval: interval,
            pixelWidth: width,
            pixelHeight: height
        )
        stream.updateConfiguration(configuration) { [weak self, weak capture] error in
            if let error {
                FileHandle.standardError.write(
                    Data("[wm] stream update failed: \(error)\n".utf8)
                )
            }
            DispatchQueue.main.async {
                guard let capture, capture.stream === stream else { return }
                capture.configUpdateInFlight = false
                if let next = capture.pendingConfig {
                    capture.pendingConfig = nil
                    if let self, self.isOpen {
                        self.applyConfiguration(to: capture, interval: next.interval)
                    }
                }
            }
        }
    }

    /// Applies size/interval updates to already-streaming windows immediately and retires streams
    /// for removed windows without waiting for a full `SCShareableContent` enumeration.
    private func syncExistingStreams(interval: CMTime) {
        var stale: [WindowId] = []
        for id in captures.keys where !wanted.contains(id) {
            stale.append(id)
        }
        for id in stale {
            outputs.removeValue(forKey: id)
            requestedImages.remove(id)
            refusedImages.remove(id)
            if let capture = captures.removeValue(forKey: id) { retireStream(in: capture) }
        }
        var resizedIDs: [WindowId] = []
        for id in wanted {
            guard let capture = captures[id] else { continue }
            let target: (width: Int, height: Int)
            let streamSize: (width: Int, height: Int)
            if capture.stream == nil, let slot = slotSizes[id], slot.width > 0, slot.height > 0 {
                // Before SCContentFilter reports pointPixelScale, slotSizes already carries
                // the card's exact backing-pixel dimensions (bounded by overviewMaximumScale <= 1).
                // Comparing 2x backing-pixel slots against 1x point natives would wrongly halve Retina cards.
                target = (width: slot.width, height: slot.height)
                streamSize = Self.outputDimensions(
                    nativeWidth: slot.width,
                    nativeHeight: slot.height,
                    maximumDimension: Self.maximumStreamDimension
                )
            } else {
                let nativeW: Int
                let nativeH: Int
                if let native = nativeSizes[id], native.width > 0, native.height > 0 {
                    let scale = max(capture.nativePixelScale, 1)
                    nativeW = max(Int((Double(native.width) * scale).rounded()), 1)
                    nativeH = max(Int((Double(native.height) * scale).rounded()), 1)
                    capture.lastNativeWidth = nativeW
                    capture.lastNativeHeight = nativeH
                } else if capture.lastNativeWidth > 0, capture.lastNativeHeight > 0 {
                    nativeW = capture.lastNativeWidth
                    nativeH = capture.lastNativeHeight
                } else if let slot = slotSizes[id], slot.width > 0, slot.height > 0 {
                    nativeW = slot.width
                    nativeH = slot.height
                } else {
                    continue
                }
                target = Self.outputDimensions(
                    nativeWidth: nativeW,
                    nativeHeight: nativeH,
                    slotWidth: slotSizes[id]?.width,
                    slotHeight: slotSizes[id]?.height
                )
                streamSize = Self.streamDimensions(
                    nativeWidth: nativeW,
                    nativeHeight: nativeH,
                    slotWidth: slotSizes[id]?.width,
                    slotHeight: slotSizes[id]?.height
                )
            }
            let resized = capture.resize(
                storedWidth: target.width,
                storedHeight: target.height,
                streamWidth: streamSize.width,
                streamHeight: streamSize.height
            )
            if capture.stream != nil {
                let intervalChanged = capture.lastAppliedInterval != interval
                if resized {
                    capture.markReconfigured()
                    resizedIDs.append(id)
                }
                if resized || intervalChanged {
                    applyConfiguration(to: capture, interval: interval)
                }
            }
        }
        if !resizedIDs.isEmpty {
            schedulePostResizeRefresh(for: resizedIDs, interval: interval)
        }
    }

    /// After an overview drop or column resize, AX writes complete ~15-60ms after
    /// `syncExistingStreams` reconfigured the streams. Refreshing each resized window's
    /// `SCContentFilter` and taking a fallback snapshot once AX settles ensures static and
    /// off-screen parked windows (whose streams go `SCFrameStatus.idle`) always render their
    /// new post-resize contents cleanly.
    private func schedulePostResizeRefresh(for ids: [WindowId], interval: CMTime) {
        pendingPostResizeIDs.formUnion(ids)
        postResizeWork?.cancel()
        postResizeFollowUpWork?.cancel()
        let generation = openGeneration
        let primary = DispatchWorkItem { [weak self] in
            self?.runPostResizeRefresh(interval: interval, generation: generation, refreshFilters: true)
        }
        postResizeWork = primary
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: primary)

        let followUp = DispatchWorkItem { [weak self] in
            self?.runPostResizeRefresh(interval: interval, generation: generation, refreshFilters: false)
        }
        postResizeFollowUpWork = followUp
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: followUp)
    }

    private func runPostResizeRefresh(interval: CMTime, generation: UInt64, refreshFilters: Bool) {
        guard isOpen, openGeneration == generation else { return }
        let targetIDs = pendingPostResizeIDs.intersection(wanted)
        if !refreshFilters {
            pendingPostResizeIDs.removeAll()
        }
        guard !targetIDs.isEmpty else { return }

        if refreshFilters {
            Task(priority: .utility) { @MainActor [weak self] in
                guard let prepared = await Self.enumerateStreams(for: targetIDs) else { return }
                guard let self, self.isOpen, self.openGeneration == generation else { return }
                for item in prepared {
                    guard let capture = self.captures[item.windowID], let stream = capture.stream else { continue }
                    capture.nativePixelScale = item.pixelScale
                    capture.lastNativeWidth = item.nativeWidth
                    capture.lastNativeHeight = item.nativeHeight
                    capture.markReconfigured()
                    do {
                        try await stream.updateContentFilter(item.filter)
                    } catch {
                        FileHandle.standardError.write(
                            Data("[wm] stream filter update failed for \(item.windowID): \(error)\n".utf8)
                        )
                        continue
                    }
                    guard self.isOpen, self.openGeneration == generation, capture.stream === stream else { continue }
                    self.applyConfiguration(to: capture, interval: interval)
                }
            }
        }

        // Snapshot fallback for static / parked windows that did not emit a fresh post-resize stream frame.
        for id in targetIDs {
            guard let capture = captures[id] else { continue }
            if !refreshFilters, capture.hasStreamFrame(since: capture.lastReconfiguredAt + 0.12) {
                continue
            }
            let size = Self.imageRequestSize(slot: slotSizes[id])
            let native = nativeSizes[id]
            let op = BlockOperation()
            op.addExecutionBlock { [weak self, weak op] in
                guard let op, !op.isCancelled, let self else { return }
                let capturedAt = CFAbsoluteTimeGetCurrent()
                guard let image = self.windowImage(
                    for: id, width: size.width, height: size.height, native: native
                ) else { return }
                guard !op.isCancelled else { return }
                DispatchQueue.main.async {
                    self.postResizeImageLanded(id, image: image, capturedAt: capturedAt, generation: generation)
                }
            }
            imageQueue.addOperation(op)
        }
    }

    private func postResizeImageLanded(
        _ id: WindowId,
        image: CGImage,
        capturedAt: CFAbsoluteTime,
        generation: UInt64
    ) {
        guard isOpen, openGeneration == generation, wanted.contains(id) else { return }
        guard let capture = captures[id], capture.storePostResizeImage(image, capturedAt: capturedAt) else {
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageArrived(id)
        CATransaction.commit()
        CATransaction.flush()
    }

    private struct PreparedStream {
        let windowID: WindowId
        let filter: SCContentFilter
        let nativeWidth: Int
        let nativeHeight: Int
        let pixelScale: CGFloat
    }

    /// Builds `SCContentFilter` and reads window pixel dimensions in parallel off the main thread
    /// so `syncStreams` performs zero SkyLight queries on main.
    private static func prepareStreams(for windows: [SCWindow]) -> [PreparedStream] {
        guard !windows.isEmpty else { return [] }
        if windows.count == 1 {
            let scWindow = windows[0]
            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let scale = max(CGFloat(filter.pointPixelScale), 1)
            let nativeWidth = max(Int((filter.contentRect.width * scale).rounded()), 1)
            let nativeHeight = max(Int((filter.contentRect.height * scale).rounded()), 1)
            return [PreparedStream(
                windowID: WindowId(scWindow.windowID),
                filter: filter,
                nativeWidth: nativeWidth,
                nativeHeight: nativeHeight,
                pixelScale: scale
            )]
        }
        let storage = UnsafeMutablePointer<PreparedStream?>.allocate(capacity: windows.count)
        storage.initialize(repeating: nil, count: windows.count)
        defer {
            storage.deinitialize(count: windows.count)
            storage.deallocate()
        }
        DispatchQueue.concurrentPerform(iterations: windows.count) { index in
            let scWindow = windows[index]
            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let scale = max(CGFloat(filter.pointPixelScale), 1)
            let nativeWidth = max(Int((filter.contentRect.width * scale).rounded()), 1)
            let nativeHeight = max(Int((filter.contentRect.height * scale).rounded()), 1)
            storage[index] = PreparedStream(
                windowID: WindowId(scWindow.windowID),
                filter: filter,
                nativeWidth: nativeWidth,
                nativeHeight: nativeHeight,
                pixelScale: scale
            )
        }
        var result: [PreparedStream] = []
        result.reserveCapacity(windows.count)
        for index in 0..<windows.count {
            if let item = storage[index] { result.append(item) }
        }
        return result
    }

    private func refresh() {
        // Never block the main thread on the 5.7 ms TCC preflight: a cached denial returns
        // immediately, and an uncached/expired check runs inside the background enumeration task.
        guard isOpen, let demand else { return }
        #if DEBUG
        guard imageTaker == nil else { return }
        #endif
        let interval = Self.interval(milliseconds: demand.frameIntervalMs)
        // Reconfigure already-live streams and retire closed ones immediately without waiting
        // for a full SCShareableContent round-trip.
        syncExistingStreams(interval: interval)
        if let allowed = Self.cachedAuthorization, !allowed { return }
        if enumerationInFlight {
            enumerationPending = true
            return
        }
        guard needsEnumeration else {
            enumeratedSlots = slotSizes
            enumeratedNatives = nativeSizes
            return
        }
        enumeratedWanted = wanted
        enumeratedSlots = slotSizes
        enumeratedNatives = nativeSizes
        enumerationInFlight = true
        let wanted = self.wanted
        let generation = openGeneration
        Task(priority: .utility) { @MainActor [weak self] in
            guard let prepared = await Self.enumerateStreams(for: wanted) else {
                self?.cancelEnumerationUnauthorized()
                return
            }
            self?.finishEnumeration(with: prepared, interval: interval, generation: generation)
        }
    }

    private static func enumerateStreams(for wanted: Set<WindowId>) async -> [PreparedStream]? {
        guard authorizedRecently else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let windows = content.windows.filter { wanted.contains(WindowId($0.windowID)) }
            return prepareStreams(for: windows)
        } catch {
            FileHandle.standardError.write(Data("[wm] SCShareableContent failed: \(error)\n".utf8))
            return []
        }
    }

    private func cancelEnumerationUnauthorized() {
        enumerationInFlight = false
        enumeratedWanted.removeAll()
        enumeratedSlots.removeAll()
        enumeratedNatives.removeAll()
        let pending = enumerationPending
        enumerationPending = false
        if pending { refresh() }
    }

    /// The answer of an enumeration started in `generation`. A close and an open in between
    /// leave the windows the earlier open asked for: they start nothing, and the open's own
    /// refresh, held back while this one was in flight, runs from the deferred tail.
    private func finishEnumeration(with windows: [PreparedStream], interval: CMTime, generation: UInt64) {
        enumerationInFlight = false
        let pending = enumerationPending
        enumerationPending = false
        defer {
            if pending { refresh() }
        }
        guard isOpen else {
            stopAllStreams()
            return
        }
        guard generation == openGeneration else { return }
        enumerationSatisfied = wanted.isSubset(of: windows.map(\.windowID))
        if enumerationSatisfied {
            enumerationRetryDelay = 0
        } else {
            deferEnumeration()
        }
        if !pendingFirstImages.isEmpty, deferredStreamSync != nil {
            pendingStreamSync = (windows: windows, interval: interval, generation: generation)
            return
        }
        syncStreams(with: windows, interval: interval)
    }

    private final class StreamOutputBox: NSObject, SCStreamOutput {
        weak var owner: DarwinPictures?
        weak var capture: WindowCapture?
        let generation: UInt64

        init(owner: DarwinPictures, capture: WindowCapture, generation: UInt64) {
            self.owner = owner
            self.capture = capture
            self.generation = generation
        }

        func stream(
            _ stream: SCStream,
            didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
            of type: SCStreamOutputType
        ) {
            guard type == .screen, sampleBuffer.isValid else { return }
            guard frameIsComplete(sampleBuffer) else { return }
            guard
                let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
                let owner,
                let capture = capture
            else { return }

            let arrived = CFAbsoluteTimeGetCurrent()
            let rejectBlank = capture.isRecentlyReconfigured(at: arrived)
            guard capture.store(pixelBuffer, at: arrived, rejectBlank: rejectBlank) else { return }
            let surfaceWidth = CVPixelBufferGetWidth(pixelBuffer)
            let surfaceHeight = CVPixelBufferGetHeight(pixelBuffer)
            if capture.tracedSurfaceSize?.width != surfaceWidth
                || capture.tracedSurfaceSize?.height != surfaceHeight
            {
                capture.tracedSurfaceSize = (width: surfaceWidth, height: surfaceHeight)
                Trace.log(
                    "capture frame id=\(capture.windowID) "
                        + "surface=\(surfaceWidth)x\(surfaceHeight) "
                        + "stored=\(capture.storedSize.width)x\(capture.storedSize.height) convert=\(Trace.ms(arrived))"
                )
            }
            owner.enqueueFrameArrival(capture.windowID, generation: self.generation)
        }

        private static let statusKeyString: CFString = SCStreamFrameInfo.status.rawValue as CFString
        private static let dictTypeID = CFDictionaryGetTypeID()
        private static let numberTypeID = CFNumberGetTypeID()

        private func frameIsComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
            guard
                let attachments = CMSampleBufferGetSampleAttachmentsArray(
                    sampleBuffer,
                    createIfNecessary: false
                ),
                CFArrayGetCount(attachments) > 0,
                let firstPtr = CFArrayGetValueAtIndex(attachments, 0)
            else { return false }
            let firstRef = Unmanaged<CFTypeRef>.fromOpaque(firstPtr).takeUnretainedValue()
            guard CFGetTypeID(firstRef) == Self.dictTypeID else { return false }
            let dict = unsafeBitCast(firstRef, to: CFDictionary.self)
            let keyPtr = Unmanaged.passUnretained(Self.statusKeyString).toOpaque()
            guard let statusPtr = CFDictionaryGetValue(dict, keyPtr) else { return false }
            let statusRef = Unmanaged<CFTypeRef>.fromOpaque(statusPtr).takeUnretainedValue()
            guard CFGetTypeID(statusRef) == Self.numberTypeID else { return false }
            var statusValue: Int64 = -1
            guard CFNumberGetValue(unsafeBitCast(statusRef, to: CFNumber.self), .sInt64Type, &statusValue) else {
                return false
            }
            return Int(statusValue) == SCFrameStatus.complete.rawValue
        }
    }

    private func enqueueFrameArrival(_ id: WindowId, generation: UInt64) {
        arrivalLock.lock()
        if pendingArrivalGeneration != generation {
            pendingArrivals.removeAll(keepingCapacity: true)
            pendingArrivalGeneration = generation
        }
        if !pendingArrivals.contains(id) {
            pendingArrivals.append(id)
        }
        let shouldSchedule = !arrivalFlushScheduled
        if shouldSchedule { arrivalFlushScheduled = true }
        arrivalLock.unlock()
        if shouldSchedule {
            DispatchQueue.main.async { [weak self] in
                self?.flushFrameArrivals()
            }
        }
    }

    private func flushFrameArrivals() {
        var ids: [WindowId] = []
        let generation: UInt64
        arrivalLock.lock()
        swap(&ids, &pendingArrivals)
        generation = pendingArrivalGeneration
        arrivalFlushScheduled = false
        arrivalLock.unlock()
        guard isOpen, openGeneration == generation else { return }
        var delivered = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for id in ids where outputs[id]?.generation == generation {
            frameLanded(id, generation: generation)
            delivered += 1
        }
        CATransaction.commit()
        if delivered > 0 {
            CATransaction.flush()
        }
    }

    private func syncStreams(with windows: [PreparedStream], interval: CMTime) {
        guard isOpen else {
            stopAllStreams()
            return
        }
        let available = Dictionary(
            windows.map { ($0.windowID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let slots = slotSizes

        for id in orderedWantedIDs {
            guard let prepared = available[id] else { continue }
            let filter = prepared.filter
            let nativeWidth = prepared.nativeWidth
            let nativeHeight = prepared.nativeHeight
            let target = Self.outputDimensions(
                nativeWidth: nativeWidth,
                nativeHeight: nativeHeight,
                slotWidth: slots[id]?.width,
                slotHeight: slots[id]?.height
            )
            let streamSize = Self.streamDimensions(
                nativeWidth: nativeWidth,
                nativeHeight: nativeHeight,
                slotWidth: slots[id]?.width,
                slotHeight: slots[id]?.height
            )

            if let capture = captures[id], capture.stream != nil {
                capture.nativePixelScale = prepared.pixelScale
                capture.lastNativeWidth = nativeWidth
                capture.lastNativeHeight = nativeHeight
                if capture.resize(
                    storedWidth: target.width,
                    storedHeight: target.height,
                    streamWidth: streamSize.width,
                    streamHeight: streamSize.height
                ) || capture.lastAppliedInterval != interval {
                    applyConfiguration(
                        to: capture,
                        interval: interval
                    )
                }
                continue
            }

            let configuration = streamConfiguration(
                interval: interval,
                pixelWidth: streamSize.width,
                pixelHeight: streamSize.height
            )

            let capture: WindowCapture
            if let seeded = captures[id] {
                _ = seeded.resize(
                    storedWidth: target.width,
                    storedHeight: target.height,
                    streamWidth: streamSize.width,
                    streamHeight: streamSize.height
                )
                capture = seeded
            } else {
                capture = WindowCapture(
                    windowID: id,
                    pixelWidth: target.width,
                    pixelHeight: target.height,
                    streamWidth: streamSize.width,
                    streamHeight: streamSize.height
                )
            }
            capture.nativePixelScale = prepared.pixelScale
            capture.lastNativeWidth = nativeWidth
            capture.lastNativeHeight = nativeHeight
            capture.lastAppliedInterval = interval
            let box = StreamOutputBox(owner: self, capture: capture, generation: openGeneration)
            let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
            do {
                try stream.addStreamOutput(box, type: .screen, sampleHandlerQueue: queue)
            } catch {
                deferEnumeration()
                FileHandle.standardError.write(
                    Data("[wm] stream output failed for \(id): \(error)\n".utf8)
                )
                continue
            }

            Trace.log(
                "capture stream id=\(id) native=\(nativeWidth)x\(nativeHeight) "
                    + "stream=\(streamSize.width)x\(streamSize.height) stored=\(target.width)x\(target.height)"
            )
            captures[id] = capture
            outputs[id] = box
            capture.stream = stream
            let lifetime = StreamLifetime(activity: streamActivity) { stopped in
                stream.stopCapture { error in
                    try? stream.removeStreamOutput(box, type: .screen)
                    if let error {
                        FileHandle.standardError.write(Data("[wm] stream stop failed for \(id): \(error)\n".utf8))
                    }
                    stopped()
                }
            }
            capture.streamLifetime = lifetime
            stream.startCapture { [weak self, weak capture] error in
                if let error {
                    FileHandle.standardError.write(Data("[wm] stream start failed for \(id): \(error)\n".utf8))
                }
                DispatchQueue.main.async {
                    lifetime.didStart(successfully: error == nil)
                    // A stream that never started is no stream: left in place it counted as live,
                    // so no later sync started one and the card kept its first picture alone.
                    if error != nil, let self, let capture, capture.stream === stream {
                        capture.stream = nil
                        capture.streamLifetime = nil
                        self.outputs.removeValue(forKey: id)
                        self.deferEnumeration()
                    }
                }
            }
        }

        let stale = Set(captures.keys).subtracting(wanted)
        for id in stale {
            outputs.removeValue(forKey: id)
            if let capture = captures.removeValue(forKey: id) { retireStream(in: capture) }
        }
    }

    private var orderedWantedIDs: [WindowId] {
        Self.streamOrder(
            startOrder: demand?.order ?? [],
            wanted: wanted,
            areas: slotSizes.mapValues { $0.width * $0.height }
        )
    }

    package static func streamOrder(
        startOrder: [WindowId],
        wanted: Set<WindowId>,
        areas: [WindowId: Int]
    ) -> [WindowId] {
        var seen: Set<WindowId> = []
        var ordered: [WindowId] = []
        for id in startOrder where wanted.contains(id) && seen.insert(id).inserted {
            ordered.append(id)
        }
        let remaining = wanted.subtracting(seen)
        let byArea = remaining.sorted { left, right in
            switch (areas[left], areas[right]) {
            case let (leftArea?, rightArea?):
                return leftArea == rightArea ? left < right : leftArea > rightArea
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return left < right
            }
        }
        return ordered + byArea
    }
}
