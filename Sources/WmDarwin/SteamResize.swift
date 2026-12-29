import Foundation
import WmCore

/// Wine exposes AXPosition but not AXSize for the SDL library. Keep one pipe
/// across a burst of writes so a layout change doesn't start Wine per frame.
final class SteamResize {
    static let shared = SteamResize()
    private static let executable = NSHomeDirectory() + "/.config/mac-steam-bridge/resize-window"
    static var available: Bool { FileManager.default.isExecutableFile(atPath: executable) }

    private let lock = NSLock()
    private var worker: (process: Process, input: Pipe, output: Pipe)?
    private var expiry: DispatchWorkItem?

    func setSize(_ frame: Box) -> Bool {
        guard let width = UInt32(exactly: frame.width.rounded()),
              let height = UInt32(exactly: frame.height.rounded()) else { return false }
        lock.lock()
        defer { lock.unlock() }
        expiry?.cancel()
        let cold = worker?.process.isRunning != true
        if cold {
            let process = Process()
            let input = Pipe(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: Self.executable)
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { return false }
            do { try process.run() } catch { return false }
            worker = (process, input, output)
        }
        guard let worker else { return false }
        var dimensions = [width.littleEndian, height.littleEndian]
        let sent = write(worker.input.fileHandleForWriting.fileDescriptor, &dimensions, 8)
        var reply = pollfd(fd: worker.output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var ok: UInt8 = 0
        guard sent == 8, poll(&reply, 1, cold ? 1500 : 250) == 1, read(reply.fd, &ok, 1) == 1 else {
            if worker.process.isRunning { worker.process.terminate() }
            self.worker = nil
            return false
        }
        let expiry = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            try? self.worker?.input.fileHandleForWriting.close()
            self.worker = nil
        }
        self.expiry = expiry
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: expiry)
        return ok == 1
    }
}
