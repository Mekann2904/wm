import CoreGraphics
import Foundation
import WmCore

final class WorkspaceSlideProxy {
    typealias Entry = WorkspaceSlide.Entry
    private let desktopImage: (MonitorInfo) -> CGImage?
    private var slides: [MonitorId: WorkspaceSlide] = [:]
    private let lock = NSLock()

    init(desktopImage: @escaping (MonitorInfo) -> CGImage?) { self.desktopImage = desktopImage }

    private func slide(on monitor: MonitorId) -> WorkspaceSlide {
        lock.lock()
        defer { lock.unlock() }
        if let existing = slides[monitor] { return existing }
        let slide = WorkspaceSlide(desktopImage: desktopImage)
        slides[monitor] = slide
        return slide
    }

    func isActive(on monitor: MonitorId?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return monitor.map { slides[$0]?.isActive ?? false } ?? slides.values.contains { $0.isActive }
    }

    func isPresenting(on monitor: MonitorId) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return slides[monitor]?.isPresenting(on: monitor) ?? false
    }

    @discardableResult
    func animate(monitor: MonitorInfo, viewport: Box, entries: [Entry], duration: Double, overlayOpen: Bool,
                 applyRealFrames: @escaping () -> Void, completion: @escaping () -> Void) -> Bool {
        slide(on: monitor.id).animate(monitor: monitor, viewport: viewport, entries: entries,
            duration: duration, overlayOpen: overlayOpen, applyRealFrames: applyRealFrames,
            completion: completion)
    }

    private func slides(on monitor: MonitorId?) -> [(id: MonitorId, slide: WorkspaceSlide)] {
        lock.lock()
        defer { lock.unlock() }
        return slides.filter { monitor == nil || monitor == $0.key }.map { (id: $0.key, slide: $0.value) }
    }

    func finishNow(on monitor: MonitorId? = nil) {
        for (_, slide) in slides(on: monitor) { slide.finishNow() }
    }

    func cancel(on monitor: MonitorId? = nil) {
        for (_, slide) in slides(on: monitor) { slide.cancel() }
    }

    func prewarm(monitors: [MonitorInfo]) {
        for monitor in monitors { slide(on: monitor.id).prewarm(monitors: [monitor]) }
    }

    func prune(keeping monitors: Set<MonitorId>) {
        let gone = slides(on: nil).filter { !monitors.contains($0.id) }
        lock.lock()
        for (id, _) in gone { slides[id] = nil }
        lock.unlock()
        for (_, slide) in gone {
            slide.cancel()
            slide.prune(keeping: [])
        }
    }
}
