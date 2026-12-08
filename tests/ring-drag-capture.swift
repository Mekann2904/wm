import ApplicationServices
import CoreGraphics
import Foundation

// Measures the active-border ring during one drag, from the window server's
// committed geometry. Sample with `tests/runtime-ring-drag.sh`.
//
// Three failures look alike on screen and need different fixes, so the report
// separates them:
//   - wrong target: the ring sits around a window other than the dragged one
//   - late: the ring is on the right window and trails it in time
//   - starved: the ring steps instead of sliding, so no shift explains the offset
// A ring that leaves the dragged window and comes back is the first kind, and no
// amount of drawing or polling speed fixes it.

struct Rect {
    let id: Int
    let pid: Int
    let layer: Int
    let origin: CGPoint
    let size: CGSize

    var maxX: Double { Double(origin.x) + Double(size.width) }
    var maxY: Double { Double(origin.y) + Double(size.height) }
}

struct Frame {
    let t: Double
    let windows: [Rect]
}

struct Options {
    var seconds = 6.0
    var ringPid: Int = 0
    var dragged = 0
    var out = ""
    var postDrag = false
    var speed = 700.0
    var direction = 1.0
    var frontmost = false
    var dump = ""
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func parse() -> Options {
    var options = Options()
    var arguments = Array(CommandLine.arguments.dropFirst())
    while !arguments.isEmpty {
        let flag = arguments.removeFirst()
        func value() -> String {
            guard !arguments.isEmpty else { fail("\(flag) needs a value") }
            return arguments.removeFirst()
        }
        switch flag {
        case "--seconds": options.seconds = Double(value()) ?? options.seconds
        case "--ring-pid": options.ringPid = Int(value()) ?? 0
        case "--window": options.dragged = Int(value()) ?? 0
        case "--out": options.out = value()
        case "--post-drag": options.postDrag = true
        case "--speed": options.speed = Double(value()) ?? options.speed
        case "--direction": options.direction = value() == "left" ? -1 : 1
        case "--frontmost": options.frontmost = true
        case "--dump": options.dump = value()
        default: fail("unknown flag \(flag)")
        }
    }
    return options
}

func onScreen() -> [Rect] {
    guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
        return []
    }
    return raw.compactMap { info in
        guard let id = info[kCGWindowNumber as String] as? Int,
            let pid = info[kCGWindowOwnerPID as String] as? Int,
            let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
        else { return nil }
        return Rect(id: id, pid: pid, layer: info[kCGWindowLayer as String] as? Int ?? 0,
                    origin: rect.origin, size: rect.size)
    }
}

func postDrag(from origin: CGPoint, speed: Double, seconds: Double, direction: Double) {
    let steps = max(Int(seconds * 60), 2)
    let step = speed / 60.0
    guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                             mouseCursorPosition: origin, mouseButton: .left) else { return }
    down.post(tap: .cghidEventTap)
    var point = origin
    for _ in 0..<steps {
        point.x += step * direction
        guard let move = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged,
                                 mouseCursorPosition: point, mouseButton: .left) else { return }
        move.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 1.0 / 60.0)
    }
    guard let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp,
                           mouseCursorPosition: point, mouseButton: .left) else { return }
    up.post(tap: .cghidEventTap)
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    return values.sorted()[values.count / 2]
}

func percentile(_ values: [Double], _ share: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let ordered = values.sorted()
    return ordered[min(ordered.count - 1, Int(Double(ordered.count) * share))]
}

// A ring is a daemon panel that wraps a window by at most the border and glow,
// which defaults to 3 pt and stays under 40.
func insets(panel: Rect, window: Rect) -> (left: Double, top: Double, right: Double, bottom: Double) {
    (Double(window.origin.x - panel.origin.x), Double(window.origin.y - panel.origin.y),
     panel.maxX - window.maxX, panel.maxY - window.maxY)
}

// The ring wraps a still window with the border on every side. A lagging ring is
// displaced by at most the distance the window travels in the lag, in any
// direction, so the test is a band on each inset rather than a sign.
func wrapping(panel: Rect, window: Rect) -> Bool {
    let i = insets(panel: panel, window: window)
    let slack: Double = 40
    return abs(i.left) <= slack && abs(i.top) <= slack
        && abs(i.right) <= slack && abs(i.bottom) <= slack
}

func displayFrames() -> [CGRect] {
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success else { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
    return ids.map { CGDisplayBounds($0) }
}

// A drag starts on a title bar that is on a display. A window pushed against the
// top edge keeps part of its bar over no display at all, and a click there hits
// nothing, so the point is the middle of the largest bar-and-display overlap.
func dragPoint(in window: Rect) -> CGPoint {
    let bar = CGRect(x: window.origin.x, y: window.origin.y,
                     width: window.size.width, height: min(30, window.size.height))
    var best: (area: Double, rect: CGRect)?
    for display in displayFrames() {
        let overlap = bar.intersection(display)
        guard !overlap.isNull, overlap.width > 20, overlap.height > 4 else { continue }
        let area = Double(overlap.width * overlap.height)
        if best == nil || area > best!.area { best = (area, overlap) }
    }
    guard let rect = best?.rect else {
        fail("window \(window.id) has no title bar on a display; move it into view first")
    }
    return CGPoint(x: rect.midX, y: rect.midY)
}

let options = parse()

if options.postDrag {
    guard AXIsProcessTrusted() else {
        fail("--post-drag needs Accessibility for this process; drag by hand instead")
    }
    let windows = onScreen()
    // A window the pointer cannot reach is not a window that moves. The list runs
    // front to back, so the first normal window is the one a click at its own
    // title bar lands on.
    let normal = windows.filter {
        $0.layer == 0 && $0.pid != options.ringPid && $0.size.width > 200 && $0.size.height > 150
    }
    let target: Rect
    if options.frontmost {
        guard let first = normal.first else { fail("no normal window on screen") }
        target = first
    } else {
        guard options.dragged != 0,
            let named = windows.first(where: { $0.id == options.dragged })
        else { fail("--post-drag needs --window ID of a window that is on screen") }
        target = named
    }
    let point = dragPoint(in: target)
    if let hit = windows.first(where: { window in
        window.layer == 0 && window.pid != options.ringPid
            && point.x >= window.origin.x && point.x <= window.maxX
            && point.y >= window.origin.y && point.y <= window.maxY
    }), hit.id != target.id {
        fail("window \(target.id) is under \(hit.id) at the drag point; drag \(hit.id) or raise it")
    }
    postDrag(from: point, speed: options.speed, seconds: options.seconds, direction: options.direction)
    exit(0)
}

guard options.ringPid > 0 else { fail("--ring-pid is required; the wrapper resolves it from the daemon") }

var frames: [Frame] = []
let deadline = Date().addingTimeInterval(options.seconds)
let tap: Double = 1.0 / 120.0
FileHandle.standardError.write(Data("drag the ringed window now, \(Int(options.seconds)) s\n".utf8))
while Date() < deadline {
    let started = CFAbsoluteTimeGetCurrent()
    frames.append(Frame(t: started, windows: onScreen()))
    let spent = CFAbsoluteTimeGetCurrent() - started
    if spent < tap { Thread.sleep(forTimeInterval: tap - spent) }
}
guard frames.count > 8 else { fail("\(frames.count) samples; is the daemon running?") }

let duration = frames.last!.t - frames.first!.t
func lookup(_ frame: Frame, _ id: Int) -> Rect? { frame.windows.first { $0.id == id } }

// The dragged window is the layer-0 window whose origin travels furthest, so the
// tool does not need to be told which window the hand picked.
var travel: [Int: Double] = [:]
var seen: [Int: Int] = [:]
for index in frames.indices {
    for window in frames[index].windows where window.layer == 0 && window.pid != options.ringPid {
        seen[window.id, default: 0] += 1
        guard index > 0, let before = lookup(frames[index - 1], window.id) else { continue }
        travel[window.id, default: 0] += Double(abs(window.origin.x - before.origin.x))
            + Double(abs(window.origin.y - before.origin.y))
    }
}
let dragged: Int
if options.dragged != 0 {
    dragged = options.dragged
} else {
    guard let best = travel.max(by: { $0.value < $1.value }), best.value > 8,
        let count = seen[best.key], count * 2 > frames.count
    else { fail("no window moved during the capture; drag the ringed window") }
    dragged = best.key
}

// Which window the ring is around, sample by sample. The panel is a daemon
// window that is not layer 0 and wraps something by the border size.
var ringed: [Int?] = []
for frame in frames {
    var best: (id: Int, error: Double)?
    for panel in frame.windows where panel.pid == options.ringPid && panel.layer != 0 {
        for window in frame.windows where window.layer == 0 && window.pid != options.ringPid {
            guard wrapping(panel: panel, window: window) else { continue }
            let i = insets(panel: panel, window: window)
            let error = abs(i.left - 3) + abs(i.top - 3) + abs(i.right - 3) + abs(i.bottom - 3)
            if best == nil || error < best!.error { best = (window.id, error) }
        }
    }
    ringed.append(best?.id)
}

let matched = frames.indices.filter { ringed[$0] == dragged }
let matchedShare = Double(matched.count) / Double(frames.count)
var offTarget: [Int: Int] = [:]
for id in ringed {
    guard let id, id != dragged else { continue }
    offTarget[id, default: 0] += 1
}
let worst = offTarget.max(by: { $0.value < $1.value })

// The ring is drawn outside the window by the border size, so the difference of
// their origins is constant with no lag. Take that constant out, and what is
// left is the offset in points. Restrict to the samples where the ring is on the
// dragged window, since a ring on another window has a different constant.
var windowXs: [Double] = []
var ringXs: [Double] = []
for index in matched {
    guard let panel = frames[index].windows.first(where: { $0.pid == options.ringPid && $0.layer != 0 }),
        let window = lookup(frames[index], dragged)
    else { continue }
    windowXs.append(Double(window.origin.x))
    ringXs.append(Double(panel.origin.x))
}
let differences = zip(ringXs, windowXs).map { $0 - $1 }
let base = median(differences)
let magnitudes = differences.map { abs($0 - base) }

// Which shift, in samples, best lines the ring up with the window. A still
// window scores the same at every shift, so only the samples where it moved
// carry an answer; a curve over all samples is flat and its minimum is noise.
let moved: [Bool] = ringXs.indices.map { index in
    guard index > 0 else { return false }
    return abs(windowXs[index] - windowXs[index - 1]) >= 1
}
let moving = moved.filter { $0 }.count

// The signed trail in points. The panel sits the border outside the window, so
// what remains is how far the ring is behind along x; positive on a rightward
// drag, negative on a leftward one, which is why the curve decides and this only
// says how large the effect is.
var trail: [Double] = []
for index in ringXs.indices where moved[index] {
    trail.append(windowXs[index] - ringXs[index] - 3)
}

var bestLag = 0
var bestError = Double.infinity
var curve: [(Int, Double)] = []
if ringXs.count > 8 {
    for lag in 0..<min(40, ringXs.count / 2) {
        var total = 0.0
        var count = 0
        for index in lag..<ringXs.count where moved[index] {
            total += abs(ringXs[index] - windowXs[index - lag])
            count += 1
        }
        guard count > 0 else { continue }
        let error = total / Double(count)
        curve.append((lag, error))
        if error < bestError { bestError = error; bestLag = lag }
    }
}

let stale = magnitudes.filter { $0 > 1 }.count
let lagMs = Double(bestLag) * 1000.0 * duration / Double(max(frames.count - 1, 1))
let curveText = curve.prefix(20).map { "\($0.0):\(String(format: "%.1f", $0.1))" }.joined(separator: " ")
let lagText = curve.isEmpty ? "n/a" : String(format: "%.1f", lagMs)
let report = [
    "samples=\(frames.count) seconds=\(String(format: "%.2f", duration)) dragged_window=\(dragged) travel=\(String(format: "%.0f", travel[dragged] ?? 0))pt",
    "ring_on_dragged_share=\(String(format: "%.0f", matchedShare * 100))% correct_samples=\(matched.count)",
    worst.map { "ring_on_other_window=\($0.key) samples=\($0.value) distinct=\(offTarget.count)" } ?? "ring_on_other_window=none",
    "jitter_points p50=\(String(format: "%.1f", median(magnitudes))) p95=\(String(format: "%.1f", percentile(magnitudes, 0.95))) max=\(String(format: "%.1f", magnitudes.max() ?? 0)) stale_share=\(String(format: "%.0f", magnitudes.isEmpty ? 0 : 100.0 * Double(stale) / Double(magnitudes.count)))%",
    "trail_points p50=\(String(format: "%.1f", median(trail))) p95=\(String(format: "%.1f", percentile(trail, 0.95))) moving_samples=\(moving)",
    "best_lag_ms=\(lagText) residual_at_best=\(curve.isEmpty ? "n/a" : String(format: "%.1f", bestError))pt",
    "lag_curve \(curveText)",
].joined(separator: "\n")
print(report)
// The raw pairs, so the daemon's own trace can be held against the window server
// at the same instant. A ring placed from a stale read looks the same as a ring
// placed late until the two sources are compared.
if !options.dump.isEmpty {
    var rows = "t\twindow_x\tpanel_x\n"
    for index in matched {
        guard let panel = frames[index].windows.first(where: { $0.pid == options.ringPid && $0.layer != 0 }),
            let window = lookup(frames[index], dragged)
        else { continue }
        rows += "\(String(format: "%.6f", frames[index].t))\t\(window.origin.x)\t\(panel.origin.x)\n"
    }
    try? rows.write(toFile: options.dump, atomically: true, encoding: .utf8)
}
if !options.out.isEmpty {
    try? report.write(toFile: options.out, atomically: true, encoding: .utf8)
}
