import CoreGraphics
import Foundation

// Helper for tools/perf-workload.py. One process per subcommand, so the
// compile cost is paid once and every measurement starts from a running loop.
//
//   perf-workload watch-overlay PID MIN_AREA TIMEOUT_S   first line "START <uptime ns>",
//                                                        then "SEEN <uptime ns>" once an
//                                                        on-screen window of PID covers MIN_AREA
//                                                        points, then "VISIBLE <uptime ns>" once
//                                                        that window's alpha is at least 0.5, else
//                                                        "TIMEOUT"
//   perf-workload warp X Y                               moves the pointer
//   perf-workload pointer                                 prints "X Y"
//   perf-workload now                                    prints the uptime clock in ns

func uptimeNs() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { fail("usage: perf-workload watch-overlay PID MIN_AREA TIMEOUT_S | warp X Y | pointer | now") }

switch command {
case "now":
    print(uptimeNs())
case "pointer":
    let point = CGEvent(source: nil)?.location ?? .zero
    print("\(point.x) \(point.y)")
case "warp":
    guard arguments.count == 3, let x = Double(arguments[1]), let y = Double(arguments[2]) else {
        fail("warp expects X Y")
    }
    let warp = CGWarpMouseCursorPosition(CGPoint(x: x, y: y))
    let associate = CGAssociateMouseAndMouseCursorPosition(1)
    guard warp == .success, associate == .success else {
        fail("pointer warp to \(x), \(y) returned warp=\(warp.rawValue) associate=\(associate.rawValue)")
    }
case "watch-overlay":
    guard arguments.count == 4, let pid = Int(arguments[1]), let minArea = Double(arguments[2]),
        let timeout = Double(arguments[3]) else {
        fail("watch-overlay expects PID MIN_AREA TIMEOUT_S")
    }
    print("START \(uptimeNs())")
    fflush(stdout)
    let deadline = uptimeNs() + UInt64(timeout * 1_000_000_000)
    var seen = false
    while uptimeNs() < deadline {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            usleep(2000)
            continue
        }
        for entry in list {
            guard let owner = entry[kCGWindowOwnerPID as String] as? Int, owner == pid,
                let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double,
                width * height >= minArea else { continue }
            if !seen {
                seen = true
                print("SEEN \(uptimeNs())")
                fflush(stdout)
            }
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1.0
            if alpha >= 0.5 {
                print("VISIBLE \(uptimeNs())")
                exit(0)
            }
        }
        usleep(2000)
    }
    print("TIMEOUT")
default:
    fail("unknown subcommand \(command)")
}
