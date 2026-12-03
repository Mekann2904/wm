import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit

/// What `wm status` says about one window capture: how many frames it has
/// delivered and when its first one arrived, in milliseconds since the open.
public struct CaptureStatus: Codable {
    public var id: WindowId
    public var frames: Int
    public var firstFrameMs: Double?
}

public final class CaptureManager {
    public final class WindowCapture {
        let windowID: WindowId
        fileprivate var stream: SCStream?
        fileprivate var streamLifetime: StreamLifetime?
        fileprivate var pixelWidth: Int
        fileprivate var pixelHeight: Int
        fileprivate var streamWidth: Int
        fileprivate var streamHeight: Int
        fileprivate var tracedSurfaceSize: (width: Int, height: Int)?
        private let lock = NSLock()
        private var latestImage: CGImage?
        private var frames = 0
        private var firstFrameAt: CFAbsoluteTime?

        init(windowID: WindowId, pixelWidth: Int, pixelHeight: Int, streamWidth: Int, streamHeight: Int) {
            self.windowID = windowID
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.streamWidth = streamWidth
            self.streamHeight = streamHeight
        }

        func store(_ image: CGImage?) {
            lock.lock()
            latestImage = image
            lock.unlock()
        }

        /// A streamed frame is fresher than the image the open requested, so the stream wins.
        func storeIfEmpty(_ image: CGImage) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard latestImage == nil else { return false }
            latestImage = image
            return true
        }

        public func image() -> CGImage? {
            lock.lock()
            defer { lock.unlock() }
            return latestImage
        }

        func noteFrame(at time: CFAbsoluteTime) {
            lock.lock()
            frames += 1
            if firstFrameAt == nil { firstFrameAt = time }
            lock.unlock()
        }

        var hasFirstFrame: Bool {
            lock.lock()
            defer { lock.unlock() }
            return firstFrameAt != nil
        }

        func status(since open: CFAbsoluteTime) -> CaptureStatus {
            lock.lock()
            defer { lock.unlock() }
            return CaptureStatus(
                id: windowID,
                frames: frames,
                firstFrameMs: firstFrameAt.map { ($0 - open) * 1000.0 }
            )
        }
    }

    public static var authorized: Bool {
        CGPreflightScreenCaptureAccess()
    }

    public static func requestAuthorization() -> Bool {
        authorized || CGRequestScreenCaptureAccess()
    }

    final class StreamLifetime {
        private enum State { case starting, running, retiring, finished }

        private var state: State = .starting
        private let activity: DispatchGroup
        private let onFailedStart: () -> Void
        private let stop: (@escaping () -> Void) -> Void

        init(
            activity: DispatchGroup,
            onFailedStart: @escaping () -> Void = {},
            stop: @escaping (@escaping () -> Void) -> Void
        ) {
            self.activity = activity
            self.onFailedStart = onFailedStart
            self.stop = stop
            activity.enter()
        }

        func didStart(successfully: Bool) {
            if !successfully {
                state = .finished
                activity.leave()
                onFailedStart()
            } else if state == .retiring {
                stopRunningStream()
            } else {
                state = .running
            }
        }

        func retire() {
            switch state {
            case .starting: state = .retiring
            case .running: stopRunningStream()
            case .retiring, .finished: break
            }
        }

        private func stopRunningStream() {
            state = .finished
            stop { [activity] in activity.leave() }
        }
    }

    private let streamActivity = DispatchGroup()
    private var captures: [WindowId: WindowCapture] = [:]
    private var outputs: [WindowId: StreamOutputBox] = [:]
    private let queue = DispatchQueue(label: "wm.capture", qos: .userInitiated)
    private let imageQueue = DispatchQueue(
        label: "wm.windowImage",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private var requestedImages: Set<WindowId> = []
    private let ciContext = CIContext()
    private var activeInterval: CMTime
    private var idleInterval: CMTime
    private var fillPending = false
    private var fillTimeout: DispatchWorkItem?
    private var overviewOpen = false
    private(set) var openedAt: CFAbsoluteTime?
    public var onFrameArrival: ((WindowId) -> Void)?
    var seedSnapshot: ((WindowId) -> CGImage?)?
    private var seededIDs: Set<WindowId> = []
    private var enumerationInFlight = false
    private var enumerationPending = false
    static let fallbackMaximumPixelDimension = 1600

    struct Size: Hashable {
        var width: Int
        var height: Int
    }

    var slotPixelSizes: [WindowId: Size] = [:]
    /// Native sizes of the wanted windows as the engine last saw them. A stream's configuration
    /// follows its window's native size, and only an enumeration can apply a new one.
    var nativeSizes: [WindowId: Size] = [:]
    private var enumeratedWanted: Set<WindowId> = []
    private var enumeratedSlots: [WindowId: Size] = [:]
    private var enumeratedNatives: [WindowId: Size] = [:]
    private var enumerationSatisfied = false
    private var lastEnumerated: [SCWindow] = []

    static let maximumStreamDimension = 4096

    var wanted: Set<WindowId> = []
    var startOrder: [WindowId] = []

    /// Enumerating asks replayd for every window on the system and decodes each one; it is only
    /// worth that when something an enumeration could change has changed since the last one.
    private var needsEnumeration: Bool {
        !enumerationSatisfied || wanted != enumeratedWanted
            || slotPixelSizes != enumeratedSlots || nativeSizes != enumeratedNatives
    }

    public init(activeIntervalMs: Double, idleIntervalMs: Double) {
        activeInterval = CMTime(value: 1, timescale: CMTimeScale(1000.0 / activeIntervalMs))
        idleInterval = CMTime(value: 1, timescale: CMTimeScale(1000.0 / idleIntervalMs))
    }

    public func capture(for id: WindowId) -> WindowCapture? {
        captures[id]
    }

    func thumbnail(from image: CIImage, for capture: WindowCapture) -> CGImage? {
        let targetWidth = max(capture.pixelWidth, 1)
        let targetHeight = max(capture.pixelHeight, 1)
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        if abs(extent.width - CGFloat(targetWidth)) <= 1,
            abs(extent.height - CGFloat(targetHeight)) <= 1 {
            return ciContext.createCGImage(image, from: extent)
        }
        let translate = CGAffineTransform(
            translationX: -extent.minX, y: -extent.minY
        )
        let scaleX = CGFloat(targetWidth) / extent.width
        let scaleY = CGFloat(targetHeight) / extent.height
        let scaled = image
            .transformed(by: translate)
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        let target = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
        var buffer = [UInt8](repeating: 0, count: targetWidth * targetHeight * 4)
        let colorSpace = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        ciContext.render(
            scaled,
            toBitmap: &buffer,
            rowBytes: targetWidth * 4,
            bounds: target,
            format: .BGRA8,
            colorSpace: colorSpace
        )
        guard let provider = CGDataProvider(data: Data(buffer) as CFData) else { return nil }
        return CGImage(
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: targetWidth * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    func firstFrameWindowIDs() -> Set<WindowId> {
        Set(captures.compactMap { id, capture in
            capture.image() == nil ? nil : id
        })
    }

    public func updateIntervals(activeMs: Double, idleMs: Double) {
        activeInterval = Self.interval(milliseconds: activeMs)
        idleInterval = Self.interval(milliseconds: idleMs)
        guard overviewOpen else { return }
        for capture in captures.values {
            applyConfiguration(to: capture, interval: currentInterval)
        }
    }

    private var currentInterval: CMTime {
        fillPending ? idleInterval : activeInterval
    }

    static func fillIsComplete(streamedFirstFrames: [Bool]) -> Bool {
        !streamedFirstFrames.isEmpty && streamedFirstFrames.allSatisfy { $0 }
    }

    private static func interval(milliseconds: Double) -> CMTime {
        CMTime(value: 1, timescale: CMTimeScale(1000.0 / milliseconds))
    }

    static func outputDimensions(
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

    static func outputDimensions(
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

    static func streamDimensions(
        nativeWidth: Int,
        nativeHeight: Int,
        maximumDimension: Int = maximumStreamDimension
    ) -> (width: Int, height: Int) {
        outputDimensions(
            nativeWidth: nativeWidth,
            nativeHeight: nativeHeight,
            maximumDimension: maximumDimension
        )
    }

    public func setOverview(open: Bool) {
        guard open != overviewOpen else { return }
        overviewOpen = open
        if open {
            openedAt = CFAbsoluteTimeGetCurrent()
            requestedImages.removeAll()
            seedFromSnapshotCache()
            requestFirstImages()
            enumerationSatisfied = false
            beginFill()
            if !lastEnumerated.isEmpty { syncStreams(with: lastEnumerated) }
            refresh()
        } else {
            fillTimeout?.cancel()
            fillTimeout = nil
            fillPending = false
            stopAllStreams()
        }
    }

    private func beginFill() {
        fillPending = true
        fillTimeout?.cancel()
        let open = openedAt
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.overviewOpen, self.openedAt == open else { return }
            self.completeFill()
        }
        fillTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: timeout)
    }

    func fillDidAdvance() {
        guard fillPending else { return }
        let streamed = captures.values.filter { $0.stream != nil }
        if Self.fillIsComplete(streamedFirstFrames: streamed.map(\.hasFirstFrame)) {
            completeFill()
        }
    }

    private func completeFill() {
        guard fillPending, let open = openedAt else { return }
        fillPending = false
        fillTimeout?.cancel()
        fillTimeout = nil
        let streamed = captures.values.filter { $0.stream != nil }
        for capture in streamed {
            applyConfiguration(to: capture, interval: activeInterval)
        }
        let ready = streamed.filter(\.hasFirstFrame).count
        Trace.log(
            "capture fill done streamed=\(streamed.count) ready=\(ready) after_ms=\(Trace.ms(open))"
        )
    }

    private func seedFromSnapshotCache() {
        guard let seedSnapshot else { return }
        var candidates: [(WindowId, CGImage)] = []
        for id in wanted where captures[id] == nil {
            if let image = seedSnapshot(id) {
                candidates.append((id, image))
            }
        }
        guard !candidates.isEmpty else { return }
        let slots = slotPixelSizes
        queue.async { [weak self] in
            let seeded = candidates.map { id, image -> (WindowId, CGImage) in
                let fitted = Self.outputDimensions(nativeWidth: image.width, nativeHeight: image.height)
                let slot = slots[id] ?? Size(width: fitted.width, height: fitted.height)
                return (id, Self.downscale(image, toWidth: slot.width, height: slot.height))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.overviewOpen else { return }
                self.installSeededSnapshots(seeded)
            }
        }
    }

    func installSeededSnapshots(_ seeded: [(WindowId, CGImage)]) {
        for (id, image) in seeded {
            if let capture = captures[id] {
                if capture.storeIfEmpty(image) { onFrameArrival?(id) }
                continue
            }
            let created = WindowCapture(
                windowID: id,
                pixelWidth: image.width,
                pixelHeight: image.height,
                streamWidth: 0,
                streamHeight: 0
            )
            created.store(image)
            captures[id] = created
            onFrameArrival?(id)
        }
        seededIDs.formUnion(seeded.map(\.0))
    }

    /// ScreenCaptureKit starts the streams one after another, so the card that waits for one shows
    /// nothing until then. Ask for every card's image before the first stream of this open, and let
    /// a window that cannot be imaged keep today's path: its card waits for its stream.
    private func requestFirstImages() {
        let open = openedAt
        for id in orderedWantedIDs {
            let size = Self.imageRequestSize(slot: slotPixelSizes[id])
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
            imageQueue.async { [weak self] in
                let image = Self.windowImage(for: id, width: size.width, height: size.height)
                DispatchQueue.main.async {
                    self?.firstImageLanded(id, image: image, open: open)
                }
            }
        }
    }

    private func firstImageLanded(_ id: WindowId, image: CGImage?, open: CFAbsoluteTime?) {
        if overviewOpen, openedAt == open, let image, let capture = captures[id],
            capture.storeIfEmpty(image)
        {
            onFrameArrival?(id)
        }
        let after = open.map { Trace.ms($0) } ?? "-"
        Trace.log(
            "capture image id=\(id) ok=\(image != nil) "
                + "w=\(image?.width ?? 0) h=\(image?.height ?? 0) after_ms=\(after)"
        )
    }

    /// The stored size of a card's first image: the card's slot, or a plain default before the
    /// engine has laid the card out.
    static func imageRequestSize(slot: Size?) -> Size {
        slot ?? Size(width: 160, height: 200)
    }

    static func downscale(_ image: CGImage, toWidth width: Int, height: Int) -> CGImage {
        guard width > 0, height > 0, width != image.width || height != image.height else { return image }
        guard
            let bitmap = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return image }
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bitmap.makeImage() ?? image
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
    static func windowImage(for id: WindowId, width: Int, height: Int) -> CGImage? {
        guard let windowImageFunction else { return nil }
        guard
            let raw = windowImageFunction(
                .null,
                CGWindowListOption.optionIncludingWindow.rawValue,
                CGWindowID(truncatingIfNeeded: id),
                CGWindowImageOption.boundsIgnoreFraming.rawValue
                    | CGWindowImageOption.bestResolution.rawValue
            )
        else { return nil }
        return downscale(raw.takeRetainedValue(), toWidth: width, height: height)
    }

    private func stopAllStreams() {
        let existing = Array(captures.values)
        captures.removeAll()
        outputs.removeAll()
        seededIDs.removeAll()
        for capture in existing { retireStream(in: capture) }
    }

    func overviewCaptures() -> [CaptureStatus] {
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

    func drainForShutdown(_ completed: @escaping (_ drained: Bool) -> Void) {
        setOverview(open: false)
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
        configuration.queueDepth = 1
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.captureResolution = .best
        return configuration
    }

    private func applyConfiguration(to capture: WindowCapture, interval: CMTime) {
        guard let stream = capture.stream else { return }
        let configuration = streamConfiguration(
            interval: interval,
            pixelWidth: capture.streamWidth,
            pixelHeight: capture.streamHeight
        )
        stream.updateConfiguration(configuration) { error in
            if let error {
                FileHandle.standardError.write(
                    Data("[wm] stream update failed: \(error)\n".utf8)
                )
            }
        }
    }

    public func refresh() {
        guard overviewOpen, Self.authorized else { return }
        if enumerationInFlight {
            enumerationPending = true
            return
        }
        guard needsEnumeration else { return }
        enumeratedWanted = wanted
        enumeratedSlots = slotPixelSizes
        enumeratedNatives = nativeSizes
        enumerationInFlight = true
        let wanted = self.wanted
        Task(priority: .userInitiated) { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(
                    false,
                    onScreenWindowsOnly: false
                )
                let windows = content.windows.filter { window in
                    wanted.contains(WindowId(window.windowID))
                }
                DispatchQueue.main.async { [weak self] in
                    self?.finishEnumeration(with: windows)
                }
            } catch {
                FileHandle.standardError.write(
                    Data("[wm] SCShareableContent failed: \(error)\n".utf8)
                )
                DispatchQueue.main.async { [weak self] in
                    self?.finishEnumeration(with: [])
                }
            }
        }
    }

    private func finishEnumeration(with windows: [SCWindow]) {
        enumerationInFlight = false
        lastEnumerated = windows
        enumerationSatisfied = wanted.isSubset(of: windows.map { WindowId($0.windowID) })
        let pending = enumerationPending
        enumerationPending = false
        defer {
            if pending { refresh() }
        }
        guard overviewOpen else {
            stopAllStreams()
            return
        }
        syncStreams(with: windows)
    }

    private final class StreamOutputBox: NSObject, SCStreamOutput {
        weak var owner: CaptureManager?
        weak var capture: WindowCapture?

        init(owner: CaptureManager, capture: WindowCapture) {
            self.owner = owner
            self.capture = capture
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
            let image = CIImage(cvPixelBuffer: pixelBuffer)
            guard let cgImage = owner.thumbnail(from: image, for: capture) else { return }
            capture.noteFrame(at: arrived)
            let surfaceWidth = Int(image.extent.width)
            let surfaceHeight = Int(image.extent.height)
            if capture.tracedSurfaceSize?.width != surfaceWidth
                || capture.tracedSurfaceSize?.height != surfaceHeight
            {
                capture.tracedSurfaceSize = (width: surfaceWidth, height: surfaceHeight)
                Trace.log(
                    "capture frame id=\(capture.windowID) "
                        + "surface=\(surfaceWidth)x\(surfaceHeight) "
                        + "stored=\(cgImage.width)x\(cgImage.height) convert=\(Trace.ms(arrived))"
                )
            }
            capture.store(cgImage)
            DispatchQueue.main.async {
                owner.onFrameArrival?(capture.windowID)
                owner.fillDidAdvance()
            }
        }

        private func frameIsComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
            guard
                let attachments = CMSampleBufferGetSampleAttachmentsArray(
                    sampleBuffer,
                    createIfNecessary: false
                ) as? [[SCStreamFrameInfo: Any]],
                let status = attachments.first?[.status] as? NSNumber
            else { return false }
            return status.intValue == SCFrameStatus.complete.rawValue
        }
    }

    private func syncStreams(with windows: [SCWindow]) {
        guard overviewOpen else {
            stopAllStreams()
            return
        }
        let available = Dictionary(
            windows.map { (WindowId($0.windowID), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        for id in orderedWantedIDs {
            guard let scWindow = available[id] else { continue }
            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let scale = max(CGFloat(filter.pointPixelScale), 1)
            let nativeWidth = max(Int((filter.contentRect.width * scale).rounded()), 1)
            let nativeHeight = max(Int((filter.contentRect.height * scale).rounded()), 1)
            let target = Self.outputDimensions(
                nativeWidth: nativeWidth,
                nativeHeight: nativeHeight,
                slotWidth: slotPixelSizes[id]?.width,
                slotHeight: slotPixelSizes[id]?.height
            )
            let streamSize = Self.streamDimensions(nativeWidth: nativeWidth, nativeHeight: nativeHeight)

            if let capture = captures[id], capture.stream != nil {
                if capture.pixelWidth != target.width || capture.pixelHeight != target.height
                    || capture.streamWidth != streamSize.width || capture.streamHeight != streamSize.height
                {
                    capture.pixelWidth = target.width
                    capture.pixelHeight = target.height
                    capture.streamWidth = streamSize.width
                    capture.streamHeight = streamSize.height
                    applyConfiguration(
                        to: capture,
                        interval: currentInterval
                    )
                }
                continue
            }

            let configuration = streamConfiguration(
                interval: currentInterval,
                pixelWidth: streamSize.width,
                pixelHeight: streamSize.height
            )

            let capture: WindowCapture
            if let seeded = captures[id] {
                seeded.pixelWidth = target.width
                seeded.pixelHeight = target.height
                seeded.streamWidth = streamSize.width
                seeded.streamHeight = streamSize.height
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
            let box = StreamOutputBox(owner: self, capture: capture)
            let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
            do {
                try stream.addStreamOutput(box, type: .screen, sampleHandlerQueue: queue)
            } catch {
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
            let lifetime = StreamLifetime(
                activity: streamActivity,
                onFailedStart: { [weak self, weak capture] in
                    guard let self, let capture else { return }
                    self.outputs.removeValue(forKey: id)
                    self.retireStream(in: capture)
                }
            ) { stopped in
                stream.stopCapture { error in
                    if let error {
                        FileHandle.standardError.write(Data("[wm] stream stop failed for \(id): \(error)\n".utf8))
                    }
                    stopped()
                }
            }
            capture.streamLifetime = lifetime
            stream.startCapture { error in
                if let error {
                    FileHandle.standardError.write(Data("[wm] stream start failed for \(id): \(error)\n".utf8))
                }
                DispatchQueue.main.async { lifetime.didStart(successfully: error == nil) }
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
            startOrder: startOrder,
            wanted: wanted,
            areas: slotPixelSizes.mapValues { $0.width * $0.height }
        )
    }

    static func streamOrder(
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
