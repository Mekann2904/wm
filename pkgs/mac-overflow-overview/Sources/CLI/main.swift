import AppKit
import Foundation

#if canImport(OverflowKit)
@testable import OverflowKit
import OverflowSelfTests
#endif

import AppKit
import Foundation

private let configPath = NSHomeDirectory() + "/.config/mac-overflow-overview/config.toml"
private let lockPath = NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/primary.lock"
private let usage = "usage: mac-overflow-overview [--config PATH] [--self-test] [daemon | bar | <command> ...]\n"

let pluginUsage = InstalledPlugins.plugins.flatMap { entry in (entry.daemon?.commands ?? []).map(\.usage) }
let pluginCommandNames = Set(pluginUsage.compactMap { $0.split(separator: " ").first.map(String.init) })

let invocation = Invocation.parse(Array(CommandLine.arguments.dropFirst()), defaultConfigPath: configPath)
guard let invocation = invocation else {
    FileHandle.standardError.write(Data(usage.utf8))
    exit(2)
}
let arguments = invocation.arguments

if arguments.contains("--self-test") {
    let failures = SelfTest.run(pluginSuites: InstalledPlugins.selfTestSuites)
    exit(failures == 0 ? 0 : 1)
}

if arguments.contains("--bench") {
    exit(App.runBench())
}

if arguments.first == "daemon" {
    App.runDaemon(configPath: invocation.configPath, lockPath: lockPath, plugins: InstalledPlugins.plugins)
    exit(0)
}

if arguments.first == "bar" {
    App.runBar(configPath: invocation.configPath, plugins: InstalledPlugins.plugins)
    exit(0)
}

guard arguments.first == nil || arguments.first?.hasPrefix("-") == false else {
    FileHandle.standardError.write(Data(usage.utf8))
    exit(2)
}

guard let request = Ipc.parseArguments(arguments, pluginCommands: pluginCommandNames) else {
    FileHandle.standardError.write(
        Data(
            """
            \(usage)
            unknown command: \(arguments.joined(separator: " "))

            commands:
              status
              focus <left|right|up|down|window-id>
              close
              workspace <next|prev|N> [--monitor DISPLAY_ID]
              move <left|right|up|down>
              move-node-to-workspace <N|next|prev> [--follow]
              pan <+N|-N>
              columns <2|3|4|next|prev> [--monitor DISPLAY_ID]
              fullscreen [toggle|on|off]
              overview <toggle|on|off>
              panel <toggle|on|off>
              zen <toggle|on|off|swap window-id>
              measure-corners
              prepare-restart
              reload-config
            \(pluginUsage.map { "  \($0)" }.joined(separator: "\n"))

            """.utf8
        )
    )
    exit(2)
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
