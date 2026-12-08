import CoreGraphics
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

struct Window {
    let id: Int
    let layer: Int
    let bounds: CGRect
}

let cli = ProcessInfo.processInfo.environment["WM_CLI"] ?? "wm"

func status() -> [String: Any] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [cli, "status"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = Pipe()
    do {
        try process.run()
    } catch {
        fail("cannot run \(cli) status")
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        fail("\(cli) status exited \(process.terminationStatus)")
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        fail("\(cli) status printed no JSON")
    }
    return object
}

func monitor(_ id: Int) -> [String: Any] {
    let monitors = status()["monitors"] as? [[String: Any]] ?? []
    guard let monitor = monitors.first(where: { $0["id"] as? Int == id }) else {
        fail("display \(id) is not connected")
    }
    return monitor
}

func activeWorkspace(_ monitor: [String: Any]) -> [String: Any] {
    let workspaces = monitor["workspaces"] as? [[String: Any]] ?? []
    guard let workspace = workspaces.first(where: { $0["active"] as? Bool == true }) else {
        fail("display \(monitor["id"] ?? "?") has no active workspace")
    }
    return workspace
}

func onScreen() -> [Window] {
    guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
    else { return [] }
    return raw.compactMap { entry in
        guard let id = entry[kCGWindowNumber as String] as? Int,
            let layer = entry[kCGWindowLayer as String] as? Int,
            let dictionary = entry[kCGWindowBounds as String] as? NSDictionary,
            let bounds = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
        else { return nil }
        return Window(id: id, layer: layer, bounds: bounds)
    }
}

func move(to point: CGPoint) {
    let start = CGEvent(source: nil)?.location ?? point
    let steps = 12
    for step in 1...steps {
        let fraction = Double(step) / Double(steps)
        let at = CGPoint(
            x: start.x + (point.x - start.x) * fraction,
            y: start.y + (point.y - start.y) * fraction
        )
        if let event = CGEvent(
            mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: at, mouseButton: .left)
        {
            event.post(tap: .cghidEventTap)
        }
        usleep(12_000)
    }
}

var off = 0
var on = 0
var seconds = 3.0
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let flag = arguments.removeFirst()
    func value() -> String {
        guard !arguments.isEmpty else { fail("\(flag) needs a value") }
        return arguments.removeFirst()
    }
    switch flag {
    case "--off": off = Int(value()) ?? 0
    case "--on": on = Int(value()) ?? 0
    case "--seconds": seconds = Double(value()) ?? seconds
    default: fail("unknown flag \(flag)")
    }
}
guard off > 0, on > 0 else {
    fail("usage: swift tests/grid-off-focus.swift --off DISPLAY_ID --on DISPLAY_ID [--seconds N]")
}

let display = CGDisplayBounds(CGDirectDisplayID(on))
let windows = onScreen()
let columns = activeWorkspace(monitor(on))["columns"] as? [[Int]] ?? []
var target: Window?
for id in columns.flatMap({ $0 }) {
    guard let window = windows.first(where: { $0.id == id && $0.layer == 0 }) else { continue }
    let centre = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
    if display.contains(centre) {
        target = window
        break
    }
}
guard let target else {
    fail("display \(on) has no tiled window on screen with its centre inside it")
}

let workspace = activeWorkspace(monitor(off))
let listed = (workspace["columns"] as? [[Int]] ?? []).flatMap { $0 }
    + (workspace["floating"] as? [Int] ?? [])
let members = listed.filter { id in
    windows.contains { $0.id == id && $0.layer == 0 && !$0.bounds.intersects(display) }
}
guard !members.isEmpty else {
    fail("no window of display \(off) is on screen clear of display \(on); the pass has nothing to raise")
}
print("target=\(target.id) members=\(members.map(String.init).joined(separator: ","))")
fflush(stdout)

let home = CGEvent(source: nil)?.location ?? CGPoint.zero
if target.bounds.contains(home) {
    let other = CGDisplayBounds(CGDirectDisplayID(off))
    move(to: CGPoint(x: other.midX, y: other.midY))
}
move(to: CGPoint(x: target.bounds.midX, y: target.bounds.midY))
usleep(useconds_t(seconds * 1_000_000))
move(to: home)
