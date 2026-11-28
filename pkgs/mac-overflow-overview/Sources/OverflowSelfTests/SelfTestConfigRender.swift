@testable import OverflowKit
import Foundation

extension SelfTest {
    mutating func configFlag() {
        check(
            Invocation.parse(["--config", "/a/b", "daemon"], defaultConfigPath: "/default")
                == Invocation(configPath: "/a/b", arguments: ["daemon"]),
            "--config PATH is taken from the first two arguments and the rest follows without them"
        )
        check(
            Invocation.parse(["daemon"], defaultConfigPath: "/default")
                == Invocation(configPath: "/default", arguments: ["daemon"])
                && Invocation.parse([], defaultConfigPath: "/default")
                    == Invocation(configPath: "/default", arguments: []),
            "without --config the default path is used and the arguments are kept as written"
        )
        check(
            Invocation.parse(["--config"], defaultConfigPath: "/default") == nil,
            "--config without a path is refused"
        )
        let late = Invocation.parse(["status", "--config", "/x"], defaultConfigPath: "/default")
        check(
            late == Invocation(configPath: "/default", arguments: ["status", "--config", "/x"])
                && Ipc.parseArguments(late?.arguments ?? [], pluginCommands: [])
                    == Ipc.Request(command: "status", args: []),
            "--config is read in first position only: later it is an ordinary argument, so the status command still parses"
        )
    }
}
