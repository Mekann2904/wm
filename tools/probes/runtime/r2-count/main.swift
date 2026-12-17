import Foundation

func size(_ path: String) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int) ?? -1
}

func fixture(_ directory: String, cap: Int) -> Trace.Destination {
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let destination = Trace.Destination(directory: directory, byteCap: cap, generations: 3, isFixture: true)
    Trace.destinationOverride = destination
    return destination
}

let root = CommandLine.arguments[1]
let message = "xxxxxxx"
let measured = fixture(root + "/measure", cap: 1 << 20)
Trace.log(message)
let line = size(measured.logPath)

do {
    let destination = fixture(root + "/failed", cap: 2 * line)
    signal(SIGXFSZ, SIG_IGN)
    var limit = rlimit()
    getrlimit(RLIMIT_FSIZE, &limit)
    let saved = limit.rlim_cur
    limit.rlim_cur = 0
    setrlimit(RLIMIT_FSIZE, &limit)
    for _ in 0..<3 { Trace.log(message) }
    limit.rlim_cur = saved
    setrlimit(RLIMIT_FSIZE, &limit)
    let refused = size(destination.logPath)
    var lines = 0
    while !FileManager.default.fileExists(atPath: destination.generationPath(1)), lines < 20 {
        Trace.log(message)
        lines += 1
    }
    print("A three refused writes left \(refused) bytes on disk; cap \(2 * line); "
        + "rotation came after \(lines) more lines, trace.log.1 holds \(size(destination.generationPath(1))) bytes")
}

do {
    let directory = root + "/replaced"
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let live = Trace.Destination(directory: directory, byteCap: 4 * line, generations: 3)
    Trace.destinationOverride = live
    FileManager.default.createFile(atPath: live.markerPath, contents: nil)
    func settled(_ body: () -> Void) { usleep(600_000); body() }
    settled { Trace.log(message) }
    try? FileManager.default.moveItem(atPath: live.logPath, toPath: directory + "/moved-away")
    FileManager.default.createFile(atPath: live.logPath, contents: nil)
    settled { Trace.log(message) }
    settled { Trace.log(message) }
    settled { Trace.log(message) }
    let before = size(live.logPath)
    settled { Trace.log(message) }
    let rotated = size(live.generationPath(1))
    print("B live destination, cap \(4 * line); trace.log replaced by an empty file after 1 line; "
        + "the line that rotates found \(before) bytes in trace.log and left "
        + (rotated < 0 ? "no rotation yet, the file holds its cap" : "\(rotated) in trace.log.1"))
}
