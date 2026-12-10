import AppKit
import Foundation
@testable import WmCore

private let configPath = NSHomeDirectory() + "/.config/mac-overflow-overview/config.toml"
private let lockPath = NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/primary.lock"
private let usage = "usage: wm [--config PATH] [daemon" + (InstalledBar.host == nil ? "" : " | bar") + " | check-config | <command> ...]\n"

let pluginUsage = InstalledPlugins.plugins.flatMap { entry in (entry.daemon?.commands ?? []).map(\.usage) }
let pluginCommandNames = Set(pluginUsage.compactMap { $0.split(separator: " ").first.map(String.init) })

let invocation = Invocation.parse(Array(CommandLine.arguments.dropFirst()), defaultConfigPath: configPath)
guard let invocation = invocation else {
    FileHandle.standardError.write(Data(usage.utf8))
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
    exit(checkConfig(path: invocation.configPath))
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
              grid [toggle|on|off] [--monitor DISPLAY_ID]
              panel <toggle|on|off|next|prev>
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
