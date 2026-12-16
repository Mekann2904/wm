import AppKit
import CoreGraphics
import Foundation

final class Slide {
    private(set) var isActive = false
    private let desktopImage: (Int) -> CGImage?
    private var activeCompletion: ((CGImage?) -> Void)?

    init(desktopImage: @escaping (Int) -> CGImage?) { self.desktopImage = desktopImage }

    func animate(completion: @escaping (CGImage?) -> Void) {
        guard !isActive else { return }
        isActive = true
        activeCompletion = completion
        Task(priority: .userInitiated) { [weak self] in
            let display: CGImage? = try? await Self.captureDisplay()
            let wallpaper = display ?? self?.desktopImage(1)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isActive = false
                let done = self.activeCompletion
                self.activeCompletion = nil
                done?(wallpaper)
            }
        }
    }

    private static func captureDisplay() async throws -> CGImage {
        throw CocoaError(.fileNoSuchFile)
    }
}

let mainThreadReads = NSLock()
var onMain: Bool?
var screensRead = 0
let done = DispatchSemaphore(value: 0)
let slide = Slide { monitor in
    let isMain = Thread.isMainThread
    let screen = NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == UInt32(monitor)
    }
    mainThreadReads.lock()
    onMain = isMain
    screensRead = screen == nil ? 0 : 1
    mainThreadReads.unlock()
    return nil
}
slide.animate { _ in done.signal() }
_ = done.wait(timeout: .now() + 10)
mainThreadReads.lock()
let readOnMain = onMain == true
mainThreadReads.unlock()
print("desktopImage ran on the main thread: \(readOnMain); NSScreen.screens read: \(screensRead == 1)")
