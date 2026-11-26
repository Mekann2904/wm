import AppKit
import Foundation

#if canImport(OverflowKit)
import OverflowKit
import OverflowSelfTests
#endif

import AppKit
import Foundation

private let configPath = NSHomeDirectory() + "/.config/mac-overflow-overview/config.toml"
private let lockPath = NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/primary.lock"

if CommandLine.arguments.contains("--self-test") {
    let failures = SelfTest.run()
    exit(failures == 0 ? 0 : 1)
}

if CommandLine.arguments.contains("--bench") {
    exit(Bench.run())
}

let arguments = Array(CommandLine.arguments.dropFirst())

if arguments.first == "daemon" {
    DaemonMain.run(configPath: configPath, lockPath: lockPath)
    exit(0)
}

if arguments.first == "bar" {
    BarMain.run(configPath: configPath)
    exit(0)
}

guard arguments.first == nil || arguments.first?.hasPrefix("-") == false else {
    FileHandle.standardError.write(
        Data("usage: mac-overflow-overview [--self-test] [daemon | bar | <command> ...]\n".utf8)
    )
    exit(2)
}

guard let request = Ipc.parseArguments(arguments) else {
    FileHandle.standardError.write(
        Data(
            """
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
              caps-overlay <toggle|status>
              wallpaper <toggle|on|off>
              zen <toggle|on|off|swap window-id>
              measure-corners
              prepare-restart
              reload-config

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
