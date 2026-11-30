import AppKit
import Foundation
import QuartzCore

final class DisplayTicker {
    final class Target: NSObject {
        var handler: (() -> Void)?
        @objc func fire() {
            handler?()
        }
    }

    private let target = Target()
    private var link: CADisplayLink?
    private var timer: Timer?

    init() {}

    func setHandler(_ handler: @escaping () -> Void) {
        target.handler = handler
    }

    func start() {
        guard link == nil, timer == nil else { return }
        if let screen = NSScreen.main {
            let link = screen.displayLink(target: target, selector: #selector(Target.fire))
            link.add(to: RunLoop.main, forMode: RunLoop.Mode.common)
            self.link = link
        } else {
            let timer = Timer(
                timeInterval: 1.0 / 60.0,
                target: target,
                selector: #selector(Target.fire),
                userInfo: nil,
                repeats: true
            )
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
    }
}
