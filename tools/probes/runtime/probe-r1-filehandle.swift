import Foundation

final class Race {
    let path: String
    let rounds: Int
    let done = DispatchSemaphore(value: 0)
    var stop = false
    var written = 0

    init(path: String, rounds: Int) {
        self.path = path
        self.rounds = rounds
    }

    func run() {
        let writer = Thread { [self] in
            while !stop {
                FileHandle.standardError.write(Data("x".utf8))
                written += 1
            }
            done.signal()
        }
        writer.start()
        for _ in 0..<rounds {
            guard freopen(path, "w", stderr) != nil else { return }
        }
        stop = true
        _ = done.wait(timeout: .now() + 30)
        print("filehandle rounds=\(rounds) writes returned=\(written) process still alive")
    }
}

Race(path: CommandLine.arguments[1], rounds: Int(CommandLine.arguments[2]) ?? 2000).run()
