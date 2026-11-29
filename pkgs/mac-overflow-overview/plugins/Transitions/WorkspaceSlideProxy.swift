import CoreGraphics
import Foundation
import OverflowKit

final class WorkspaceSlideProxy {
    typealias Entry = WorkspaceSlide.Entry
    private let desktopImage: (MonitorInfo) -> CGImage?
    private var slides: [MonitorId: WorkspaceSlide] = [:]

    init(desktopImage: @escaping (MonitorInfo) -> CGImage?) { self.desktopImage = desktopImage }

    private func slide(on monitor: MonitorId) -> WorkspaceSlide {
        if let existing = slides[monitor] { return existing }
        let slide = WorkspaceSlide(desktopImage: desktopImage)
        slides[monitor] = slide
        return slide
    }

    func isActive(on monitor: MonitorId?) -> Bool {
        monitor.map { slides[$0]?.isActive ?? false } ?? slides.values.contains { $0.isActive }
    }

    @discardableResult
    func animate(monitor: MonitorInfo, viewport: Box, entries: [Entry], duration: Double,
                 applyRealFrames: @escaping () -> Void, completion: @escaping () -> Void) -> Bool {
        slide(on: monitor.id).animate(monitor: monitor, viewport: viewport, entries: entries,
            duration: duration, applyRealFrames: applyRealFrames, completion: completion)
    }

    func finishNow(on monitor: MonitorId? = nil) {
        for (id, slide) in Array(slides) where monitor == nil || monitor == id { slide.finishNow() }
    }

    func cancel(on monitor: MonitorId? = nil) {
        for (id, slide) in Array(slides) where monitor == nil || monitor == id { slide.cancel() }
    }

    func prewarm(monitors: [MonitorInfo]) {
        for monitor in monitors { slide(on: monitor.id).prewarm(monitors: [monitor]) }
    }

    func prune(keeping monitors: Set<MonitorId>) {
        for (id, slide) in Array(slides) where !monitors.contains(id) {
            slide.cancel()
            slide.prune(keeping: [])
            slides[id] = nil
        }
    }
}
