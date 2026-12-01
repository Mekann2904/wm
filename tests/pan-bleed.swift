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

func onScreenWindows() -> [Window] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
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
    FileHandle.standardError.write(Data("usage: pan-bleed <duration-s> [poll-ms]\n".utf8))
    exit(2)
}

guard let duration = arguments.first.flatMap({ Double($0) }), duration > 0, arguments.count <= 2 else { usage() }
guard let pollMs = arguments.count == 2 ? Int(arguments[1]) : 8, pollMs > 0 else { usage() }
let pollInterval = Double(pollMs) / 1000

let displays = activeDisplays()
guard displays.count >= 2 else {
    FileHandle.standardError.write(Data("pan-bleed requires two or more active displays\n".utf8))
    exit(2)
}

let start = CFAbsoluteTimeGetCurrent()
let end = start + duration
var home: [Int: Set<CGDirectDisplayID>] = [:]
var owners: [Int: String] = [:]
var bleeds: [Int: Bleed] = [:]

func sample(now: Int) {
    for window in onScreenWindows() {
        let reached = Set(displays.filter { overlaps(window.rect, $0.bounds) }.map(\.id))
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

var next = start
while next < end {
    sample(now: Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
    next += pollInterval
    let remaining = min(next, end) - CFAbsoluteTimeGetCurrent()
    if remaining > 0 { Thread.sleep(forTimeInterval: remaining) }
}

if bleeds.isEmpty {
    print("no bleed")
    exit(0)
}
for id in bleeds.keys.sorted() {
    let bleed = bleeds[id]!
    let rect = bleed.rect
    print("BLEED \(id) \(owners[id] ?? "?") \(bleed.first)-\(bleed.last) ms (\(bleed.samples) samples) last rect x=\(Int(rect.minX.rounded())) y=\(Int(rect.minY.rounded())) \(Int(rect.width.rounded()))x\(Int(rect.height.rounded()))")
}
exit(1)
