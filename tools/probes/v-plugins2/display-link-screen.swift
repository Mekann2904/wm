import AppKit
import QuartzCore

/// A display link made from an NSScreen keeps time with that screen (NSScreen.h, macOS 14). One link
/// is made per screen. Each link's rate is its callbacks a second, so on displays of different
/// refresh rates the two lines differ. The last line is the phase between the two links' callbacks
/// over the run, the first ten callbacks left out: a phase that stays put means the two displays
/// refresh in step, one that wanders means two clocks.
///   swift tools/probes/v-plugins2/display-link-screen.swift [samples]
let wanted = CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1]) ?? 240 : 240
guard let app = NSApplication.shared as NSApplication? else { exit(2) }
app.setActivationPolicy(.accessory)

final class Sampler: NSObject {
    struct Sample {
        let frame: CFTimeInterval
    }

    var screens: [(NSScreen, UInt32)] = []
    var samples: [UInt32: [Sample]] = [:]
    var links: [UInt32: CADisplayLink] = [:]
    var runs = 0

    func displayID(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    func start() {
        screens = NSScreen.screens.compactMap { screen in displayID(screen).map { (screen, $0) } }
        for (screen, id) in screens {
            let link = screen.displayLink(target: self, selector: #selector(fire(_:)))
            link.add(to: .main, forMode: .common)
            links[id] = link
            samples[id] = []
        }
        print("screens: " + screens.map { "\($0.1) \($0.0.localizedName) \($0.0.frame.width)x\($0.0.frame.height)" }.joined(separator: "; "))
    }

    @objc func fire(_ link: CADisplayLink) {
        guard let id = links.first(where: { $0.value === link })?.key else { return }
        samples[id]?.append(Sample(frame: link.timestamp))
        if let count = samples[id]?.count, count >= wanted {
            link.invalidate()
            runs += 1
            if runs >= links.count {
                report()
                exit(0)
            }
        }
    }

    func report() {
        for (made, madeSamples) in samples.sorted(by: { $0.key < $1.key }) {
            let seconds = madeSamples.last!.frame - madeSamples.first!.frame
            print("link made from screen \(made): \(madeSamples.count) callbacks in \(String(format: "%.2f", seconds)) s"
                + " = \(String(format: "%.1f", Double(madeSamples.count - 1) / seconds)) Hz")
        }
        guard let first = samples.sorted(by: { $0.key < $1.key }).first, let second = samples.sorted(by: { $0.key < $1.key }).dropFirst().first else {
            return
        }
        let others = second.value.map(\.frame)
        let refresh = 1000.0 / 60.0
        let phases = first.value.dropFirst(10).map { sample -> Double in
            let nearest = others.min(by: { abs($0 - sample.frame) < abs($1 - sample.frame) })!
            var phase = (sample.frame - nearest) * 1000
            while phase > refresh / 2 { phase -= refresh }
            while phase < -refresh / 2 { phase += refresh }
            return phase
        }
        let sorted = phases.sorted()
        func at(_ fraction: Double) -> String {
            String(format: "%+.3f ms", sorted[Int(Double(sorted.count - 1) * fraction)])
        }
        print("the phase of link \(first.key) against link \(second.key) over \(phases.count) callbacks:"
            + " first \(String(format: "%+.3f", phases.first ?? 0)) ms, last \(String(format: "%+.3f", phases.last ?? 0)) ms;"
            + " median \(at(0.5)), a tenth \(at(0.1)), nine tenths \(at(0.9))")
    }
}

let sampler = Sampler()
DispatchQueue.main.async { sampler.start() }
DispatchQueue.main.asyncAfter(deadline: .now() + Double(wanted) / 30.0 + 10) {
    print("a display link did not fire \(wanted) times in time")
    exit(3)
}
app.run()
