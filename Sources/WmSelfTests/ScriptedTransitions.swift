import CoreGraphics
import Foundation
import WmCore
import WmKernel

/// The fixture's transition provider: it records what the kernel asks and ends nothing
/// until the test says so. The fault knobs model a provider that misbehaves.
final class ScriptedTransitions: TransitionExtension {
    struct Motion {
        let ids: Set<WindowId>
        let glide: Bool
        let operation: any TransitionOperation
        let settled: (Bool) -> Void
    }

    var glidesInstant: Bool
    var slidesInstant: Bool
    var refusesCovers = false
    /// Never reports a settle: the kernel's deadline is the only end.
    var neverSettles = false
    /// Reports each settle twice.
    var settlesTwice = false
    /// Ignores a cancel: motions and covers stay, and so do `inFlight` and `coverActive`.
    var ignoresCancel = false
    /// Settles a cancelled motion inside the cancel call, as a provider might, instead of on
    /// the next turn of the main queue.
    var settlesOnCancelSynchronously = false
    /// Settles a glide inside the publish call, before the kernel returns from it.
    var settlesInsidePublish = false
    var snapshots: [WindowId: CGImage] = [:]
    private(set) var published: [TransitionPublication] = []
    private(set) var displayChanges: [(keeping: Set<MonitorId>, prewarm: [MonitorInfo])] = []
    private(set) var slides: [[TransitionEntry]] = []
    private(set) var coverEntries: [[TransitionEntry]] = []
    private(set) var slideSettlements: [Bool] = []
    private(set) var prewarmed: [WindowId] = []
    private(set) var landed: [MonitorId] = []
    private(set) var cancelled: [MonitorId?] = []
    private(set) var exceptions: [(monitor: MonitorId?, windows: Set<WindowId>)] = []
    private var motions: [MonitorId: [Motion]] = [:]
    private var covers: [MonitorId: (reveal: () -> Void, settled: () -> Void)] = [:]
    /// The covers on screen, as a provider's are once it captured the display.
    private var presented: Set<MonitorId> = []
    // The write lanes ask whether a cover holds their writes while main arms and lands covers.
    private let coverLock = NSLock()

    init(glidesInstant: Bool = false, slidesInstant: Bool = false) {
        self.glidesInstant = glidesInstant
        self.slidesInstant = slidesInstant
    }

    func hold(_ ids: [WindowId], on monitor: MonitorId) {
        motions[monitor, default: []].append(Motion(ids: Set(ids), glide: true, operation: Placeholder(), settled: { _ in }))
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

    /// The cover on `monitor` is on screen from now, until it lands or is cancelled.
    func presentCover(on monitor: MonitorId) {
        coverLock.lock()
        presented.insert(monitor)
        coverLock.unlock()
    }

    func coverPresented(on monitor: MonitorId) -> Bool {
        coverLock.lock()
        defer { coverLock.unlock() }
        return presented.contains(monitor)
    }

    func publish(_ publication: TransitionPublication) {
        published.append(publication)
        guard !neverSettles else { return }
        motions[publication.monitor.id, default: []].append(
            Motion(ids: Set(publication.targets.keys), glide: true, operation: publication.operation, settled: publication.settled)
        )
        if settlesInsidePublish { publication.settled(false) }
    }

    func slide(
        _ entries: [TransitionEntry], operation: any TransitionOperation, settled: @escaping (Bool) -> Void
    ) {
        slides.append(entries)
        if entries.isEmpty {
            DispatchQueue.main.async { [weak self] in
                self?.slideSettlements.append(false)
                settled(false)
            }
        } else if neverSettles {
            motions[operation.monitor, default: []].append(
                Motion(ids: Set(entries.map(\.id)), glide: false, operation: operation, settled: settled))
        } else {
            motions[operation.monitor, default: []].append(
                Motion(ids: Set(entries.map(\.id)), glide: false, operation: operation, settled: { [weak self] cancelled in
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
        operation: any TransitionOperation,
        reveal: @escaping () -> Void,
        settled: @escaping () -> Void
    ) -> Bool {
        guard !slidesInstant, !refusesCovers, !entries.isEmpty else { return false }
        coverLock.lock()
        defer { coverLock.unlock() }
        guard covers[monitor.id] == nil else { return false }
        covers[monitor.id] = (reveal, settled)
        coverEntries.append(entries)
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
        presented.remove(monitor)
        cover.reveal()
        cover.settled()
    }

    func cancellations(on monitor: MonitorId) -> [Set<WindowId>] {
        exceptions.filter { $0.monitor == monitor }.map(\.windows)
    }

    func cancel(on monitor: MonitorId?, except windows: Set<WindowId>) {
        cancelled.append(monitor)
        exceptions.append((monitor, windows))
        guard !ignoresCancel else { return }
        coverLock.lock()
        for id in monitor.map({ [$0] }) ?? Array(covers.keys) {
            covers.removeValue(forKey: id)
        }
        presented = presented.subtracting(monitor.map { [$0] } ?? [])
        coverLock.unlock()
        finish(on: monitor, where: { _ in true })
    }

    private func finish(on monitor: MonitorId?, where ending: (Motion) -> Bool) {
        for id in Array(motions.keys) where monitor == nil || monitor == id {
            let (ended, kept) = (motions[id] ?? []).partitioned(by: ending)
            motions[id] = kept.isEmpty ? nil : kept
            for motion in ended {
                if settlesOnCancelSynchronously {
                    motion.settled(true)
                } else {
                    DispatchQueue.main.async { motion.settled(true) }
                }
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

    /// As the slide's cache holds a snapshot: for the size the window had, within two points.
    func snapshot(of window: WindowId, size: (width: Double, height: Double)) -> CGImage? {
        guard let image = snapshots[window],
            abs(Double(image.width) - size.width) < 2, abs(Double(image.height) - size.height) < 2
        else { return nil }
        return image
    }
}

/// The monotonic clock of a fixture engine, moved by hand.
final class Uptime {
    var now: TimeInterval = 0
}

/// A deadline scheduler for the tests: it records what the kernel arms, fires nothing by
/// itself, and hands a test the fire closure of each timer.
public final class RecordingDeadlines {
    public init() {}

    private(set) var armed: [(delay: TimeInterval, token: AnyObject, fire: () -> Void)] = []
    private(set) var cancelled: [ObjectIdentifier] = []
    private var fired: Set<ObjectIdentifier> = []

    /// The delays of every deadline armed so far, oldest first.
    public var armedDelays: [TimeInterval] {
        armed.map(\.delay)
    }

    /// The positions in `armed` of the deadlines fired so far, in the order they fired.
    public private(set) var firedOrder: [Int] = []

    /// How many armed deadlines were cancelled.
    public var cancelledCount: Int {
        cancelled.count
    }

    /// Whether `entry` can still fire.
    private func isLive(_ entry: (delay: TimeInterval, token: AnyObject, fire: () -> Void)) -> Bool {
        !cancelled.contains(ObjectIdentifier(entry.token)) && !fired.contains(ObjectIdentifier(entry.token))
    }

    /// Fires the oldest armed deadline that was neither cancelled nor fired, as the run loop
    /// would have fired it first. Answers whether one fired.
    @discardableResult
    public func fireOldest() -> Bool {
        guard let index = armed.firstIndex(where: { isLive($0) }) else { return false }
        fire(index)
        return true
    }

    /// Fires every armed deadline that was neither cancelled nor fired, oldest first: the
    /// kernel's and the region owner's timers alike. A deadline a handler arms stays armed for
    /// the next call, as a later tick of the run loop would fire it.
    public func fireAll() {
        for index in armed.indices where isLive(armed[index]) {
            fire(index)
        }
    }

    private func fire(_ index: Int) {
        fired.insert(ObjectIdentifier(armed[index].token))
        firedOrder.append(index)
        armed[index].fire()
    }

    public var scheduler: DeadlineScheduler {
        DeadlineScheduler(
            schedule: { delay, fire in
                let token = NSObject()
                self.armed.append((delay, token, fire))
                return token
            },
            cancel: { token in self.cancelled.append(ObjectIdentifier(token)) }
        )
    }
}

/// The operation of a motion the fixture holds without a kernel transition.
private final class Placeholder: TransitionOperation {
    let id: UInt64 = 0
    let monitor: MonitorId = 0
    var isLive: Bool { true }
    func applyFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) {}
    func dispatchFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) -> Bool { false }
    func raise(_ windows: [WindowId]) {}
}

/// A transition operation of the fixture that no kernel holds: it stands in where a test
/// arms the fixture provider by hand.
final class FixtureTransitionOperation: TransitionOperation {
    let id: UInt64
    let monitor: MonitorId

    init(id: UInt64 = 0, monitor: MonitorId = 0) {
        self.id = id
        self.monitor = monitor
    }

    var isLive: Bool { true }

    func applyFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) {}
    func dispatchFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) -> Bool { false }
    func raise(_ windows: [WindowId]) {}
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
    /// A transition the kernel holds open on `monitor` while the fake provider reports motion
    /// of `ids`. `onEnd` is the kernel's handling of its end.
    @discardableResult
    static func holdTransition(
        _ ids: [WindowId], on monitor: MonitorId, in engine: Engine, kind: TransitionKind = .glide,
        onEnd: @escaping (TransitionTermination) -> Void = { _ in }
    ) -> TransitionOperation {
        transitions(of: engine).hold(ids, on: monitor)
        return engine.beginTransition(kind: kind, on: monitor, onEnd: onEnd)
    }

    static func transitions(of engine: Engine) -> ScriptedTransitions {
        guard let scripted = engine.transitionExtension as? ScriptedTransitions else {
            fatalError("the fixture engine carries no scripted transitions")
        }
        return scripted
    }
}
