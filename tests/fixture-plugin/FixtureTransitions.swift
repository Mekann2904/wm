import CoreGraphics
import Foundation
import WmCore

/// A second implementation of the transition port, outside `plugins/Transitions`, on the
/// public API alone. It moves nothing: a relayout lands every frame at once through the
/// operation the kernel handed over and settles; a switch's cover reveals and settles one
/// turn of the main queue later, or never when `neverSettles` is set, or is not offered at
/// all when `coversNothing` is set. The fixture plugin claims it, so a build with that
/// plugin runs the kernel on a provider that is not the shipped one.
public final class FixtureTransitions: TransitionExtension {
    public private(set) var publications: [[WindowId: Box]] = []
    public private(set) var operations: [any TransitionOperation] = []
    public private(set) var slides = 0
    public private(set) var covers = 0
    public private(set) var cancellations = 0
    /// Set it before a switch: the cover then never settles, and only the kernel ends it.
    public var neverSettles = false
    /// Set it before a switch: the provider then offers no cover, and the kernel slides.
    public var coversNothing = false
    /// The motion frames the kernel refused, as "dispatch <window>", newest last.
    public private(set) var refused: [String] = []

    public init() {}

    /// The operation the kernel handed over last.
    public var liveOperation: (any TransitionOperation)? { operations.last }

    public var glidesInstant: Bool { false }
    public var slidesInstant: Bool { false }

    /// Always false: whether a transition is live is the kernel's answer, not this one's.
    public func inFlight(on monitor: MonitorId?) -> Bool { false }
    public func coverActive(on monitor: MonitorId?) -> Bool { false }

    public func publish(_ publication: TransitionPublication) {
        publications.append(publication.targets)
        let operation = publication.operation
        operations.append(operation)
        let ordered = publication.targets.sorted { $0.key < $1.key }
        for (index, entry) in ordered.enumerated() {
            if index == 0 {
                if !operation.dispatchFrame(entry.key, entry.value) {
                    refused.append("dispatch \(entry.key)")
                }
            } else {
                operation.applyFrame(entry.key, entry.value)
            }
        }
        operation.raise(ordered.map(\.key))
        publication.settled(false)
    }

    public func slide(
        _ entries: [TransitionEntry], operation: any TransitionOperation, settled: @escaping (Bool) -> Void
    ) {
        slides += 1
        operations.append(operation)
        for entry in entries { operation.applyFrame(entry.id, entry.to) }
        settled(false)
    }

    public func cover(
        monitor: MonitorInfo,
        viewport: Box,
        entries: [TransitionEntry],
        operation: any TransitionOperation,
        reveal: @escaping () -> Void,
        settled: @escaping () -> Void
    ) -> Bool {
        guard !coversNothing else { return false }
        covers += 1
        operations.append(operation)
        guard !neverSettles else { return true }
        DispatchQueue.main.async {
            reveal()
            settled()
        }
        return true
    }

    public func finishGlides(on monitor: MonitorId) {}
    public func landCover(on monitor: MonitorId) {}
    public func cancel(on monitor: MonitorId?, except windows: Set<WindowId>) { cancellations += 1 }
    public func displaysChanged(keeping monitors: Set<MonitorId>, prewarm changed: [MonitorInfo]) {}
    public func prewarmSnapshots(of windows: [WindowId]) {}
    public func snapshot(of window: WindowId, size: (width: Double, height: Double)) -> CGImage? { nil }
}
