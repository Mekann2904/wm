import AppKit
import Foundation
@testable import WmCore
@testable import WmKernel

/// The configuration without `--config PATH`: the file a package's wrapper names in
/// `WM_CONFIG`, else the file of the home directory. `--config PATH` at the front wins.
private let configPath = ProcessInfo.processInfo.environment["WM_CONFIG"]
    ?? NSHomeDirectory() + "/.config/mac-overflow-overview/config.toml"
private let lockPath = NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/primary.lock"
private let hasBar = InstalledBar.host != nil

/// The commands this build answers, from the same table the daemon dispatches on. A plugin
/// that declares a command the rules refuse is reported here as the daemon reports it.
private let registry = CommandRegistry(
    InstalledPlugins.plugins.map { (name: $0.name, daemon: $0.daemon) },
    report: { refusal in FileHandle.standardError.write(Data("[wm] \(refusal.line)\n".utf8)) }
)

private var usageLine: String { registry.usageLines(bar: hasBar)[0] }

/// The lines under `commands:`: every core command, then every plugin command in link order.
private var commandLines: String {
    registry.usageLines(bar: hasBar).dropFirst().map { "  \($0)" }.joined(separator: "\n")
}

private func refuse(_ line: String) -> Never {
    FileHandle.standardError.write(Data("\(usageLine)\n\(line)\n\ncommands:\n\(commandLines)\n".utf8))
    exit(2)
}

let invocation = Invocation.parse(Array(CommandLine.arguments.dropFirst()), defaultConfigPath: configPath)
guard let invocation = invocation else {
    FileHandle.standardError.write(Data(usageLine.utf8))
    exit(2)
}
let arguments = invocation.arguments

if arguments.first == "daemon" {
    App.runDaemon(configPath: invocation.configPath, lockPath: lockPath, plugins: InstalledPlugins.plugins)
    exit(0)
}

if arguments.first == "bar", let host = InstalledBar.host {
    host.run(configPath: invocation.configPath, plugins: InstalledPlugins.plugins)
    exit(0)
}

if arguments.first == "check-config" {
    exit(checkConfig(path: invocation.configPath, registry: registry))
}

if arguments == ["usage"] {
    print("\(usageLine)\n\ncommands:\n\(commandLines)")
    exit(0)
}

guard let request = registry.parse(arguments) else {
    let words = arguments.joined(separator: " ")
    let refusal = registry.refusal(for: arguments) ?? "is an unknown command"
    refuse(
        refusal == "is an unknown command" || refusal == "spells no command"
            ? "unknown command: \(words)" : "\(arguments.first ?? "") \(refusal)"
    )
}

do {
    let timeout: Double = arguments.first == "measure-corners" ? 30 : 2
    let response = try Ipc.send(request, timeout: timeout)
    if let result = response.result {
        print(result)
    }
    if !response.ok {
        if let error = response.error {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
        }
        exit(1)
    }
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
