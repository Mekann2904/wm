@testable import WmCore
import CoreGraphics
import Foundation

final class ScriptedTransitions: TransitionExtension {
    struct Motion {
        let ids: Set<WindowId>
        let glide: Bool
        let settled: (Bool) -> Void
    }

    var glidesInstant: Bool
    var slidesInstant: Bool
    var refusesCovers = false
    var snapshots: [WindowId: CGImage] = [:]
    private(set) var published: [TransitionPublication] = []
    private(set) var displayChanges: [(keeping: Set<MonitorId>, prewarm: [MonitorInfo])] = []
    private(set) var slides: [[TransitionEntry]] = []
    private(set) var slideSettlements: [Bool] = []
    private(set) var prewarmed: [WindowId] = []
    private(set) var landed: [MonitorId] = []
    private(set) var cancelled: [MonitorId?] = []
    private(set) var exceptions: [(monitor: MonitorId?, windows: Set<WindowId>)] = []
    private var motions: [MonitorId: [Motion]] = [:]
    private var covers: [MonitorId: (reveal: () -> Void, settled: () -> Void)] = [:]
    // The write lanes ask whether a cover holds their writes while main arms and lands covers.
    private let coverLock = NSLock()

    init(glidesInstant: Bool = false, slidesInstant: Bool = false) {
        self.glidesInstant = glidesInstant
        self.slidesInstant = slidesInstant
    }

    func hold(_ ids: [WindowId], on monitor: MonitorId) {
        motions[monitor, default: []].append(Motion(ids: Set(ids), glide: true, settled: { _ in }))
    }

    func armCover(on monitor: MonitorId, reveal: @escaping () -> Void = {}, settled: @escaping () -> Void = {}) {
        coverLock.lock()
        covers[monitor] = (reveal, settled)
        coverLock.unlock()
    }

    func motionIDs(on monitor: MonitorId) -> Set<WindowId> {
        (motions[monitor] ?? []).reduce(into: []) { $0.formUnion($1.ids) }
    }

    func inFlight(on monitor: MonitorId?) -> Bool {
        monitor.map { motions[$0]?.isEmpty == false } ?? motions.values.contains { !$0.isEmpty }
    }

    func coverActive(on monitor: MonitorId?) -> Bool {
        coverLock.lock()
        defer { coverLock.unlock() }
        return monitor.map { covers[$0] != nil } ?? !covers.isEmpty
    }

    func publish(_ publication: TransitionPublication) {
        published.append(publication)
        motions[publication.monitor.id, default: []].append(
            Motion(ids: Set(publication.targets.keys), glide: true, settled: publication.settled)
        )
    }

    func slide(_ entries: [TransitionEntry], on monitor: MonitorId, settled: @escaping (Bool) -> Void) {
        slides.append(entries)
        if entries.isEmpty {
            DispatchQueue.main.async { [weak self] in
                self?.slideSettlements.append(false)
                settled(false)
            }
        } else {
            motions[monitor, default: []].append(
                Motion(ids: Set(entries.map(\.id)), glide: false, settled: { [weak self] cancelled in
                    self?.slideSettlements.append(cancelled)
                    settled(cancelled)
                })
            )
        }
    }

    func cover(
        monitor: MonitorInfo,
        viewport: Box,
        entries: [TransitionEntry],
        reveal: @escaping () -> Void,
        settled: @escaping () -> Void
    ) -> Bool {
        guard !slidesInstant, !refusesCovers, !entries.isEmpty else { return false }
        coverLock.lock()
        defer { coverLock.unlock() }
        guard covers[monitor.id] == nil else { return false }
        covers[monitor.id] = (reveal, settled)
        return true
    }

    func finishGlides(on monitor: MonitorId) {
        finish(on: monitor, where: { $0.glide })
    }

    func commitGlides(on monitor: MonitorId) {
        for id in Array(motions.keys) where monitor == id {
            let (ended, kept) = (motions[id] ?? []).partitioned(by: { $0.glide })
            motions[id] = kept.isEmpty ? nil : kept
            for motion in ended { motion.settled(false) }
        }
    }

    func landCover(on monitor: MonitorId) {
        coverLock.lock()
        let cover = covers.removeValue(forKey: monitor)
        coverLock.unlock()
        guard let cover else { return }
        landed.append(monitor)
        cover.reveal()
        cover.settled()
    }

    func cancellations(on monitor: MonitorId) -> [Set<WindowId>] {
        exceptions.filter { $0.monitor == monitor }.map(\.windows)
    }

    func cancel(on monitor: MonitorId?, except windows: Set<WindowId>) {
        cancelled.append(monitor)
        exceptions.append((monitor, windows))
        coverLock.lock()
        for id in monitor.map({ [$0] }) ?? Array(covers.keys) {
            covers.removeValue(forKey: id)
        }
        coverLock.unlock()
        finish(on: monitor, where: { _ in true })
    }

    private func finish(on monitor: MonitorId?, where ending: (Motion) -> Bool) {
        for id in Array(motions.keys) where monitor == nil || monitor == id {
            let (ended, kept) = (motions[id] ?? []).partitioned(by: ending)
            motions[id] = kept.isEmpty ? nil : kept
            for motion in ended {
                DispatchQueue.main.async { motion.settled(true) }
            }
        }
    }

    func displaysChanged(keeping monitors: Set<MonitorId>, prewarm changed: [MonitorInfo]) {
        displayChanges.append((monitors, changed))
    }

    func prewarmSnapshots(of windows: [WindowId]) {
        prewarmed += windows
    }

    func snapshot(of window: WindowId) -> CGImage? {
        snapshots[window]
    }
}

extension Array {
    func partitioned(by predicate: (Element) -> Bool) -> (matching: [Element], rest: [Element]) {
        var matching: [Element] = []
        var rest: [Element] = []
        for element in self {
            if predicate(element) { matching.append(element) } else { rest.append(element) }
        }
        return (matching, rest)
    }
}

extension SelfTest {
    static func transitions(of engine: Engine) -> ScriptedTransitions {
        guard let scripted = engine.transitionExtension as? ScriptedTransitions else {
            fatalError("the fixture engine carries no scripted transitions")
        }
        return scripted
    }
}
