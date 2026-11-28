import AppKit

struct DesktopImageSample: Equatable {
    let url: URL?
    let modifiedAt: Date?
}

final class DesktopImage {
    let changed = ObserversOf<URL>()
    private(set) var sample: DesktopImageSample?
    var read: () -> DesktopImageSample

    init(read: @escaping () -> DesktopImageSample = DesktopImage.sampleDesktop) {
        self.read = read
    }

    func refresh() {
        let next = read()
        let emit = Self.shouldEmit(previous: sample, next: next)
        sample = next
        if let emit {
            changed.send(emit)
        }
    }

    static func shouldEmit(previous: DesktopImageSample?, next: DesktopImageSample) -> URL? {
        guard let url = next.url else { return nil }
        guard let previous else { return url }
        if previous.url != next.url || previous.modifiedAt != next.modifiedAt {
            return url
        }
        return nil
    }

    static func sampleDesktop() -> DesktopImageSample {
        guard let screen = NSScreen.screens.first else {
            return DesktopImageSample(url: nil, modifiedAt: nil)
        }
        let url = NSWorkspace.shared.desktopImageURL(for: screen)
        var modifiedAt: Date?
        if let url, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
            modifiedAt = attributes[.modificationDate] as? Date
        }
        return DesktopImageSample(url: url, modifiedAt: modifiedAt)
    }
}
