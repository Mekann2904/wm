import AppKit
import ApplicationServices
import CoreVideo
import Foundation
import WmCore
import WmDarwin
import WmKernel

func probeTsanRaces() {
    let rounds = 20_000
    FileHandle.standardError.write(Data("probe C7: pixelWidth written on main while wm.capture stores frames\n".utf8))
    let capture = DarwinPictures.WindowCapture(windowID: WindowId(1), pixelWidth: 64, pixelHeight: 64, streamWidth: 64, streamHeight: 64)
    let done = DispatchSemaphore(value: 0)
    DispatchQueue(label: "probe.capture", qos: .userInitiated).async {
        for _ in 0..<rounds {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            if let buffer { capture.store(buffer) }
        }
        done.signal()
    }
    var i = 0
    while done.wait(timeout: .now()) == .timedOut {
        capture.resize(storedWidth: 64 + (i % 2), storedHeight: 64 + (i % 2), streamWidth: 64, streamHeight: 64)
        i += 1
    }

    FileHandle.standardError.write(Data("probe C4: inbox read on the ax thread while main clears it\n".utf8))
    let observer = WindowObserver()
    let observerDone = DispatchSemaphore(value: 0)
    DispatchQueue(label: "probe.ax-observer", qos: .userInitiated).async {
        for _ in 0..<rounds {
            observer.handleWindowNotification(id: WindowId(7), notification: kAXWindowMovedNotification as String as NSString, element: AXUIElementCreateApplication(getpid()))
        }
        observerDone.signal()
    }
    for _ in 0..<rounds {
        observer.inbox = nil
    }
    _ = observerDone.wait(timeout: .now() + 60)

    FileHandle.standardError.write(Data("probe done\n".utf8))
}
