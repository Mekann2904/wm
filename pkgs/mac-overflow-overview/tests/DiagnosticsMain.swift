import Foundation

@testable import OverflowKit
import OverflowSelfTests

// The build-only half of `checkPhase`: the suites and the bench are linked here,
// never into the installed binary.
@main
enum Diagnostics {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.contains("--self-test") {
            let failures = SelfTest.run(pluginSuites: InstalledPluginSuites.selfTestSuites)
            exit(failures == 0 ? 0 : 1)
        }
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
        FileHandle.standardError.write(Data("usage: overflow-diagnostics [--self-test | --bench | --bench-scan [--iterations N] | --bench-probe | --bench-tick]\n".utf8))
        exit(2)
    }
}
