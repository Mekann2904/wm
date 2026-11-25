import CoreGraphics
import Foundation

private let displayExposureInterval = 1.0 / 120.0

struct ExposureTimeline {
    private struct State {
        var frame: String
        var firstObservedAt: CFAbsoluteTime
        var countsAsIntermediate: Bool
    }

    private var states: [Int: State] = [:]
    private(set) var intermediateCounts: [Int: Int] = [:]

    mutating func reset(
        id: Int,
        frame: String,
        at now: CFAbsoluteTime,
        countsAsIntermediate: Bool = false
    ) {
        states[id] = State(
            frame: frame,
            firstObservedAt: now,
            countsAsIntermediate: countsAsIntermediate
        )
    }

    mutating func observe(
        id: Int,
        frame: String,
        at now: CFAbsoluteTime,
        initialFrameIsCandidate: Bool
    ) {
        guard let previous = states[id] else {
            states[id] = State(
                frame: frame,
                firstObservedAt: now,
                countsAsIntermediate: initialFrameIsCandidate
            )
            return
        }
        guard previous.frame != frame else { return }
        if previous.countsAsIntermediate,
            now - previous.firstObservedAt >= displayExposureInterval
        {
            intermediateCounts[id, default: 0] += 1
        }
        states[id] = State(
            frame: frame,
            firstObservedAt: now,
            countsAsIntermediate: true
        )
    }

    var worst: Int { intermediateCounts.values.max() ?? 0 }
}

private func runSelfTests() -> Bool {
    var exposedInitial = ExposureTimeline()
    exposedInitial.observe(id: 1, frame: "A", at: 0, initialFrameIsCandidate: true)
    exposedInitial.observe(id: 1, frame: "B", at: 0.010, initialFrameIsCandidate: true)

    var fastTransitions = ExposureTimeline()
    fastTransitions.observe(id: 1, frame: "A", at: 0, initialFrameIsCandidate: true)
    fastTransitions.observe(id: 1, frame: "B", at: 0.003, initialFrameIsCandidate: true)
    fastTransitions.observe(id: 1, frame: "C", at: 0.006, initialFrameIsCandidate: true)
    fastTransitions.observe(id: 1, frame: "D", at: 0.009, initialFrameIsCandidate: true)

    var directFinal = ExposureTimeline()
    directFinal.reset(id: 1, frame: "A", at: 0)
    directFinal.observe(id: 1, frame: "B", at: 0.010, initialFrameIsCandidate: false)

    var layoutIntermediate = ExposureTimeline()
    layoutIntermediate.reset(id: 1, frame: "A", at: 0)
    layoutIntermediate.observe(id: 1, frame: "B", at: 0.010, initialFrameIsCandidate: false)
    layoutIntermediate.observe(id: 1, frame: "C", at: 0.020, initialFrameIsCandidate: false)

    var changedAtClose = ExposureTimeline()
    changedAtClose.reset(id: 1, frame: "B", at: 0, countsAsIntermediate: true)
    changedAtClose.observe(id: 1, frame: "C", at: 0.010, initialFrameIsCandidate: false)

    return exposedInitial.worst == 1
        && fastTransitions.worst == 0
        && directFinal.worst == 0
        && layoutIntermediate.worst == 1
        && changedAtClose.worst == 1
}

if CommandLine.arguments.contains("--self-test") {
    guard runSelfTests() else {
        FileHandle.standardError.write(Data("exposure timeline self-test failed\n".utf8))
        exit(1)
    }
    print("runtime latency monitor tests passed")
    exit(0)
}

enum Mode: String {
    case open
    case close
    case layout
}

struct WindowSample {
    let id: Int
    let owner: String
    let frame: String
}

func samples() -> [WindowSample] {
    guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID),
        let infos = raw as? [[String: Any]]
    else { return [] }
    return infos.compactMap { info in
        guard (info[kCGWindowLayer as String] as? Int) == 0,
            let id = info[kCGWindowNumber as String] as? Int,
            let bounds = info[kCGWindowBounds as String] as? [String: Any]
        else { return nil }
        let frame = String(
            format: "%.0f/%.0f/%.0f/%.0f",
            bounds["X"] as? Double ?? -1,
            bounds["Y"] as? Double ?? -1,
            bounds["Width"] as? Double ?? -1,
            bounds["Height"] as? Double ?? -1
        )
        return WindowSample(
            id: id,
            owner: info[kCGWindowOwnerName as String] as? String ?? "",
            frame: frame
        )
    }
}

let args = CommandLine.arguments
guard args.count >= 4, let mode = Mode(rawValue: args[1]) else {
    FileHandle.standardError.write(
        Data("usage: monitor <open|close|layout> <seconds> <executable> [arguments...]\n".utf8)
    )
    exit(2)
}
let duration = Double(args[2]) ?? 3.0
let executable = args[3]
let triggerArguments = Array(args.dropFirst(4))
let environment = ProcessInfo.processInfo.environment
let closeWindowID = environment["CLOSE_WINDOW_ID"].flatMap(Int.init)
let monitoredIds = Set(
    (environment["MONITORED_WINDOW_IDS"] ?? "").split(separator: ",").compactMap { Int($0) }
)
let expectVisualChange = environment["EXPECT_VISUAL_CHANGE"] != "0"
let triggerOutputPath = environment["TRIGGER_STDOUT_FILE"]

let baseline = samples()
let baselineIds = Set(baseline.map(\.id))
var ownerById = Dictionary(uniqueKeysWithValues: baseline.map { ($0.id, $0.owner) })
var lastFrame = Dictionary(uniqueKeysWithValues: baseline.map { ($0.id, $0.frame) })
var firstSeen: [Int: CFAbsoluteTime] = [:]
var finalChange: [Int: CFAbsoluteTime] = [:]
var exposure = ExposureTimeline()
let start = CFAbsoluteTimeGetCurrent()
var triggeredAt: CFAbsoluteTime?
var disappearedAt: CFAbsoluteTime?
var triggerFailure: Error?

while CFAbsoluteTimeGetCurrent() - start < duration {
    let now = CFAbsoluteTimeGetCurrent()
    if triggeredAt == nil, now - start >= 0.3 {
        triggeredAt = now
        for (id, frame) in lastFrame where monitoredIds.contains(id) {
            exposure.reset(id: id, frame: frame, at: now)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = triggerArguments
        process.standardError = FileHandle.nullDevice
        if let triggerOutputPath {
            FileManager.default.createFile(atPath: triggerOutputPath, contents: nil)
            process.standardOutput = FileHandle(forWritingAtPath: triggerOutputPath)
        } else {
            process.standardOutput = FileHandle.nullDevice
        }
        do {
            try process.run()
        } catch {
            triggerFailure = error
            break
        }
    }

    let current = samples()
    let currentIds = Set(current.map(\.id))
    if mode == .close, triggeredAt != nil, disappearedAt == nil,
        let closeWindowID, baselineIds.contains(closeWindowID), !currentIds.contains(closeWindowID)
    {
        disappearedAt = now
        exposure = ExposureTimeline()
        for sample in current where monitoredIds.contains(sample.id) {
            exposure.reset(
                id: sample.id,
                frame: sample.frame,
                at: now,
                countsAsIntermediate: lastFrame[sample.id] != sample.frame
            )
        }
    }

    for sample in current {
        ownerById[sample.id] = sample.owner
        if lastFrame[sample.id] == nil { firstSeen[sample.id] = now }
        let changed = lastFrame[sample.id] != sample.frame

        switch mode {
        case .open where !baselineIds.contains(sample.id):
            exposure.observe(
                id: sample.id,
                frame: sample.frame,
                at: now,
                initialFrameIsCandidate: true
            )
        case .layout where triggeredAt != nil && monitoredIds.contains(sample.id):
            exposure.observe(
                id: sample.id,
                frame: sample.frame,
                at: now,
                initialFrameIsCandidate: false
            )
        case .close where disappearedAt != nil && monitoredIds.contains(sample.id):
            exposure.observe(
                id: sample.id,
                frame: sample.frame,
                at: now,
                initialFrameIsCandidate: false
            )
        default:
            break
        }

        if changed { finalChange[sample.id] = now }
        lastFrame[sample.id] = sample.frame
    }
    usleep(3000)
}

if let triggerFailure {
    FileHandle.standardError.write(Data("trigger failed: \(triggerFailure)\n".utf8))
    exit(2)
}

switch mode {
case .open:
    let newIds = lastFrame.keys.filter { !baselineIds.contains($0) && ownerById[$0] == "kitty" }
    guard let id = newIds.max() else { print("PLACE no-window"); exit(1) }
    guard let triggeredAt else { print("PLACE no-trigger"); exit(1) }
    let last = finalChange[id] ?? firstSeen[id] ?? triggeredAt
    print(String(format: "PLACE %.0f %d %d", (last - triggeredAt) * 1000, exposure.intermediateCounts[id, default: 0], id))
case .close:
    guard let disappearedAt else { print("CLOSE no-disappearance"); exit(1) }
    let changes = monitoredIds.compactMap { id -> Double? in
        guard let change = finalChange[id], change >= disappearedAt else { return nil }
        return change - disappearedAt
    }
    if expectVisualChange, changes.isEmpty { print("CLOSE no-change"); exit(1) }
    guard let triggeredAt else { print("CLOSE no-trigger"); exit(1) }
    let finalLatency = changes.map { $0 + disappearedAt - triggeredAt }.max() ?? (disappearedAt - triggeredAt)
    print(String(format: "CLOSE %.0f %d", finalLatency * 1000, exposure.worst))
case .layout:
    guard let triggeredAt else { print("LAYOUT no-trigger"); exit(1) }
    let changes = monitoredIds.compactMap { id -> Double? in
        guard let change = finalChange[id], change >= triggeredAt else { return nil }
        return change - triggeredAt
    }
    if expectVisualChange, changes.isEmpty { print("LAYOUT no-change"); exit(1) }
    print(String(format: "LAYOUT %.0f %d", (changes.max() ?? 0) * 1000, exposure.worst))
}
