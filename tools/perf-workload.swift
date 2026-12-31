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

struct LayoutSample: Encodable {
    let ns: UInt64
    let frames: [Int: [Double]]
    let footprint: UInt64
}

struct Observation: Encodable {
    var samples: [LayoutSample] = []
    var owners: [Int: Int] = [:]
    var commandNS: UInt64?
    var energyNJ: UInt64?
    var wallNS: UInt64 = 0
    var cpuTicks: UInt64 = 0
    var observerCPU: UInt64 = 0
}

func usage(_ pid: pid_t) -> rusage_info_v6 {
    var info = rusage_info_v6()
    let result = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
        }
    }
    guard result == 0 else { fail("cannot read process counters for \(pid): errno \(errno)") }
    return info
}

func observeLayout() {
    guard arguments.count >= 5, let pid = pid_t(arguments[1]), pid > 0,
          let seconds = Double(arguments[2]), (1...600).contains(seconds),
          let hz = UInt64(arguments[3]), (1...120).contains(hz) else { fail("invalid observation parameters") }
    let ids = Set(arguments[4].split(separator: ",").compactMap { Int($0) })
    let interval = 1_000_000_000 / hz
    var report = Observation()
    var child: Process?
    let before = usage(pid)
    let own = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    let start = uptimeNs()
    let end = start + UInt64(seconds * 1e9)
    var next = start
    while uptimeNs() < end {
        autoreleasepool {
            var frames: [Int: [Double]] = [:]
            if !ids.isEmpty {
                guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
                else { fail("WindowServer did not return a window list") }
                for item in list {
                    guard let id = item[kCGWindowNumber as String] as? Int, ids.contains(id),
                          let owner = item[kCGWindowOwnerPID as String] as? Int,
                          let bounds = item[kCGWindowBounds as String] as? [String: Double],
                          let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"]
                    else { continue }
                    if let prior = report.owners[id], prior != owner { fail("window ID reused during observation") }
                    report.owners[id] = owner
                    frames[id] = [x, y, w, h]
                }
            }
            let sample = LayoutSample(ns: uptimeNs() - start, frames: frames, footprint: usage(pid).ri_phys_footprint)
            report.samples.append(sample)
            if child == nil, arguments.count > 5, sample.ns >= 500_000_000 {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: arguments[5])
                process.arguments = Array(arguments.dropFirst(6))
                process.standardOutput = FileHandle.nullDevice
                report.commandNS = uptimeNs() - start
                do { try process.run() } catch { fail("cannot start column command: \(error)") }
                child = process
            }
        }
        repeat { next += interval } while next < uptimeNs()
        let now = uptimeNs()
        if next > now { usleep(useconds_t((next - now) / 1000)) }
    }
    report.wallNS = uptimeNs() - start
    report.observerCPU = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - own
    let after = usage(pid)
    guard before.ri_proc_start_abstime == after.ri_proc_start_abstime else { fail("daemon changed") }
    report.cpuTicks = (after.ri_user_time - before.ri_user_time) + (after.ri_system_time - before.ri_system_time)
    if after.ri_energy_nj > before.ri_energy_nj { report.energyNJ = after.ri_energy_nj - before.ri_energy_nj }
    if let child {
        if child.isRunning { child.terminate(); fail("column command timed out") }
        guard child.terminationStatus == 0 else { fail("column command failed") }
    }
    do { FileHandle.standardOutput.write(try JSONEncoder().encode(report)) }
    catch { fail("could not encode observation: \(error)") }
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
case "observe":
    observeLayout()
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
