import Foundation

let directory = CommandLine.arguments[1] + "/deadlock-" + CommandLine.arguments[2]
try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
Trace.destinationOverride = Trace.Destination(directory: directory, isFixture: true)

func described() -> String {
    Trace.log("inner")
    return "outer"
}

if CommandLine.arguments[2] == "plain" {
    Trace.log("first outer line")
} else {
    Trace.log("first \(described()) line")
}
print("returned from a message that \(CommandLine.arguments[2] == "plain" ? "does not log" : "logs")")
