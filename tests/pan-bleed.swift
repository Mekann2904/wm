import CoreGraphics
import Foundation

struct Display {
    let id: CGDirectDisplayID
    let bounds: CGRect
}

struct Window {
    let id: Int
    let owner: String
    let rect: CGRect
}

struct Bleed {
    var first: Int
    var last: Int
    var samples: Int
    var rect: CGRect
}

func activeDisplays() -> [Display] {
    var count: UInt32 = 0
    CGGetActiveDisplayList(0, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    return ids.prefix(Int(count)).map { Display(id: $0, bounds: CGDisplayBounds($0)) }
}

func windows(_ options: CGWindowListOption) -> [Window] {
    guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
        return []
    }
    return list.compactMap { info in
        guard let id = info[kCGWindowNumber as String] as? Int,
              (info[kCGWindowLayer as String] as? Int) == 0,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
        else { return nil }
        return Window(id: id, owner: info[kCGWindowOwnerName as String] as? String ?? "?", rect: rect)
    }
}

func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
    a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
}

let arguments = Array(CommandLine.arguments.dropFirst())
func usage() -> Never {
    FileHandle.standardError.write(Data(
        ("usage: pan-bleed <duration-s> [poll-ms] [--own X,Y]\n"
            + "       pan-bleed --frames <id,id,...> --own X,Y\n").utf8
    ))
    exit(2)
}

func point(_ text: String) -> CGPoint? {
    let parts = text.split(separator: ",").compactMap { Double($0) }
    return parts.count == 2 ? CGPoint(x: parts[0], y: parts[1]) : nil
}

var own: CGPoint?
var frames: [Int]?
var positional: [String] = []
var rest = arguments
while !rest.isEmpty {
    switch rest.first {
    case "--own":
        guard rest.count >= 2, let value = point(rest[1]) else { usage() }
        own = value
        rest.removeFirst(2)
    case "--frames":
        guard rest.count >= 2 else { usage() }
        frames = rest[1].split(separator: ",").compactMap { Int($0) }
        rest.removeFirst(2)
    default:
        positional.append(rest.removeFirst())
    }
}

let displays = activeDisplays()
guard displays.count >= 2 else {
    FileHandle.standardError.write(Data("pan-bleed requires two or more active displays\n".utf8))
    exit(2)
}
let ownDisplay = own.flatMap { point in displays.first { $0.bounds.contains(point) }?.id }

func windowInfo(_ id: Int) -> Window? {
    guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]],
          let info = list.first,
          let bounds = info[kCGWindowBounds as String] as? NSDictionary,
          let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
    else { return nil }
    return Window(id: id, owner: info[kCGWindowOwnerName as String] as? String ?? "?", rect: rect)
}

func report(_ bleeds: [(id: Int, owner: String, line: String)]) -> Never {
    if bleeds.isEmpty {
        print("no bleed")
        exit(0)
    }
    for bleed in bleeds { print("BLEED \(bleed.id) \(bleed.owner) \(bleed.line)") }
    exit(1)
}

func describe(_ rect: CGRect) -> String {
    "x=\(Int(rect.minX.rounded())) y=\(Int(rect.minY.rounded())) \(Int(rect.width.rounded()))x\(Int(rect.height.rounded()))"
}

if let frames {
    guard ownDisplay != nil else { usage() }
    var found: [(id: Int, owner: String, line: String)] = []
    for id in frames {
        guard let window = windowInfo(id) else {
            FileHandle.standardError.write(Data("pan-bleed could not read window \(id)\n".utf8))
            exit(2)
        }
        let strangers = displays.filter { $0.id != ownDisplay && overlaps(window.rect, $0.bounds) }
        if !strangers.isEmpty { found.append((id, window.owner, "frame \(describe(window.rect)) overlaps \(strangers.map { String($0.id) }.joined(separator: ","))")) }
    }
    report(found)
}

guard let duration = positional.first.flatMap({ Double($0) }), duration > 0, positional.count <= 2, ownDisplay != nil || own == nil else { usage() }
guard let pollMs = positional.count == 2 ? Int(positional[1]) : 8, pollMs > 0 else { usage() }
let pollInterval = Double(pollMs) / 1000

let start = CFAbsoluteTimeGetCurrent()
let end = start + duration
var home: [Int: Set<CGDirectDisplayID>] = [:]
var owners: [Int: String] = [:]
var bleeds: [Int: Bleed] = [:]

func displaysReached(by window: Window) -> Set<CGDirectDisplayID> {
    Set(displays.filter { $0.id != ownDisplay && overlaps(window.rect, $0.bounds) }.map(\.id))
}

func sample(now: Int) {
    for window in windows(.optionOnScreenOnly) {
        let reached = displaysReached(by: window)
        if home[window.id] == nil { home[window.id] = reached }
        owners[window.id] = window.owner
        if reached.count > 1 || !reached.subtracting(home[window.id] ?? []).isEmpty {
            var bleed = bleeds[window.id] ?? Bleed(first: now, last: now, samples: 0, rect: window.rect)
            bleed.last = now
            bleed.samples += 1
            bleed.rect = window.rect
            bleeds[window.id] = bleed
        }
    }
}

for window in windows(.optionAll) {
    home[window.id] = displaysReached(by: window)
}
var next = start
while next < end {
    sample(now: Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
    next += pollInterval
    let remaining = min(next, end) - CFAbsoluteTimeGetCurrent()
    if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
}

report(bleeds.keys.sorted().map { id in
    let bleed = bleeds[id]!
    return (id, owners[id] ?? "?", "\(bleed.first)-\(bleed.last) ms (\(bleed.samples) samples) last rect \(describe(bleed.rect))")
})
