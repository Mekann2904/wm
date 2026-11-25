import Foundation

final class WorkspaceSlideProxy {
    typealias Entry = WorkspaceSlide.Entry
    private let wallpaperCache: WallpaperCache
    private var slides: [MonitorId: WorkspaceSlide] = [:]

    init(wallpaperCache: WallpaperCache) { self.wallpaperCache = wallpaperCache }

    private func slide(on monitor: MonitorId) -> WorkspaceSlide {
        if let existing = slides[monitor] { return existing }
        let slide = WorkspaceSlide(wallpaperCache: wallpaperCache)
        slides[monitor] = slide
        return slide
    }

    var isActive: Bool { slides.values.contains { $0.isActive } }
    func isActive(on monitor: MonitorId) -> Bool { slides[monitor]?.isActive ?? false }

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

    static func prewarmSnapshots(_ entries: [Entry]) {
        WorkspaceSlide.prewarmSnapshots(entries)
    }

    func prune(keeping monitors: Set<MonitorId>) {
        for (id, slide) in Array(slides) where !monitors.contains(id) {
            slide.cancel()
            slide.prune(keeping: [])
            slides[id] = nil
        }
    }
}
