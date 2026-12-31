import Foundation

import WmCore
import WmKernel
import WmSelfTests

// The build-only half of `checkPhase`: the suites and the bench are linked here,
// never into the installed binary.
@main
enum Diagnostics {
    static func main() {
        // Without these the bench traces into the daemon's live directory, and a bench
        // that saved state would write the live state.json.
        let benchDirectory = NSTemporaryDirectory()
            + "mac-overflow-diagnostics-\(ProcessInfo.processInfo.globallyUniqueString)"
        Trace.destinationOverride = Trace.Destination(directory: benchDirectory)
        StatePersistence.testPathOverride = benchDirectory + "/state.json"
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.contains("--self-test") {
            let failures = SelfTest.run(pluginSuites: InstalledPluginSuites.selfTestSuites)
            exit(failures == 0 ? 0 : 1)
        }
        if arguments == ["--bench-layout"] { exit(LayoutBench.run()) }
        if arguments.first == "--bench-dual" { exit(LayoutBench.dual(arguments)) }
        if arguments.contains("--bench") {
            // BENCH_ROUNDS repeats the whole bench in one process so `sample` can profile it.
            let rounds = Int(ProcessInfo.processInfo.environment["BENCH_ROUNDS"] ?? "") ?? 1
            var errors: Int32 = 0
            for _ in 0..<max(rounds, 1) { errors += Bench.run() }
            exit(errors)
        }
        if arguments.contains("--bench-scan") {
            exit(BenchScan.run(arguments))
        }
        if arguments.contains("--bench-probe") {
            exit(BenchScan.runProbe(arguments))
        }
        if arguments.contains("--bench-tick") {
            exit(BenchScan.runTick(arguments))
        }
        if arguments.contains("--bench-status") {
            exit(BenchScan.runStatus(arguments))
        }
        if arguments.contains("--bench-decoration") {
            exit(BenchScan.runDecoration(arguments))
        }
        if arguments.contains("--bench-frontmost") {
            exit(BenchScan.runFrontmost(arguments))
        }
        if arguments.contains("--bench-trace") {
            exit(BenchScan.runTrace(arguments))
        }
        if arguments.contains("--bench-persist") {
            exit(BenchScan.runPersist(arguments))
        }
        if arguments.contains("--bench-mouse-move") {
            exit(BenchScan.runMouseMove(arguments))
        }
        if arguments.contains("--bench-micro") {
            exit(BenchScan.runMicro(arguments))
        }
        if arguments.contains("--bench-window-query") {
            exit(BenchSync.runWindowQuery(arguments))
        }
        if arguments.contains("--bench-location") {
            exit(BenchSync.runLocation(arguments))
        }
        if arguments.contains("--bench-forget") {
            exit(BenchSync.runForget(arguments))
        }
        if arguments.contains("--bench-timeout") {
            exit(BenchSync.runTimeout(arguments))
        }
        if arguments.contains("--bench-capture") || arguments.contains("--bench-capture-fixture") {
            exit(BenchCapture.run(arguments))
        }
        for bench in InstalledPluginSuites.benches where arguments.contains(bench.argument) {
            exit(bench.run(arguments))
        }
        FileHandle.standardError.write(Data("usage: wm-diagnostics [--self-test | --bench | --bench-layout | --bench-dual [--scale 1..32] [--display qhd|uhd|uhdHidpi[+...]] | --bench-scan [--iterations N] | --bench-probe | --bench-tick | --bench-persist [--iterations N] [--archived N]: the quiet tick's persistence pass | --bench-mouse-move [--iterations N]: the calls of one pointer event | --bench-micro [--iterations N]: isolated costs | --bench-window-query [--iterations N]: the window server's per-window frame read and on-screen listing | --bench-location [--windows N] [--workspaces N]: the store's location scans | --bench-forget [--elements N] [--applications N]: forgetting one window | --bench-timeout [--iterations N]: the messaging timeout a drain sets around a frame write | --bench-status [--iterations N] | --bench-decoration [--iterations N] | --bench-frontmost [--iterations N] | --bench-trace [--iterations N] | --bench-overview [hold seconds: a screen-saver panel covers the primary display for the hold] | --bench-capture WINDOWS HOLD [--native WxH] [--slot WxH] [--active-ms N] [--idle-ms N] [--static]: the capture path over floating panels | --bench-ring-layers [hold seconds: the ring drawn and layered, side by side] | --bench-ring-layers-bitmap PREFIX | --bench-ring-edge: the controller's ring at a screen's edges and under a covering window]]\n".utf8))
        exit(2)
    }
}
