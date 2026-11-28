@testable import OverflowKit
import Foundation

extension SelfTest {
    mutating func desktopImageOwner() {
        let picture = URL(fileURLWithPath: "/tmp/desktop-image-a.jpg")
        let other = URL(fileURLWithPath: "/tmp/desktop-image-b.jpg")
        let morning = Date(timeIntervalSince1970: 1_000)
        let evening = Date(timeIntervalSince1970: 2_000)

        check(DesktopImage.shouldEmit(previous: nil, next: DesktopImageSample(url: picture, modifiedAt: morning)) == picture,
              "the first sample emits its URL")
        check(DesktopImage.shouldEmit(previous: DesktopImageSample(url: picture, modifiedAt: morning),
                                      next: DesktopImageSample(url: picture, modifiedAt: morning)) == nil,
              "the same pair does not emit")
        check(DesktopImage.shouldEmit(previous: DesktopImageSample(url: picture, modifiedAt: morning),
                                      next: DesktopImageSample(url: picture, modifiedAt: evening)) == picture,
              "a new date emits")
        check(DesktopImage.shouldEmit(previous: DesktopImageSample(url: picture, modifiedAt: morning),
                                      next: DesktopImageSample(url: other, modifiedAt: morning)) == other,
              "a new URL emits")
        check(DesktopImage.shouldEmit(previous: nil, next: DesktopImageSample(url: nil, modifiedAt: nil)) == nil
              && DesktopImage.shouldEmit(previous: DesktopImageSample(url: picture, modifiedAt: morning),
                                         next: DesktopImageSample(url: nil, modifiedAt: nil)) == nil,
              "a nil URL never emits, as a first sample or after a URL")

        var current = DesktopImageSample(url: picture, modifiedAt: morning)
        let image = DesktopImage(read: { current })
        var received: [URL] = []
        image.changed.add { received.append($0) }
        check(image.sample == nil && received.isEmpty, "a fresh desktop image has no sample and has emitted nothing")
        image.refresh()
        check(image.sample == current && received == [picture], "refresh keeps the sample and emits a change once")
        image.refresh()
        check(received == [picture], "refresh with an unchanged sample sends nothing")
        current = DesktopImageSample(url: picture, modifiedAt: evening)
        image.refresh()
        check(image.sample == current && received == [picture, picture],
              "an observer receives exactly the URL that was emitted")
        current = DesktopImageSample(url: nil, modifiedAt: nil)
        image.refresh()
        check(image.sample == DesktopImageSample(url: nil, modifiedAt: nil) && received == [picture, picture],
              "refresh keeps a nil sample and emits nothing for it")

        let engine = Self.isolatedEngine(config: Config(), monitors: [Self.isolatedDisplay(901, x: 0)])
        var reads = 0
        current = DesktopImageSample(url: picture, modifiedAt: morning)
        engine.desktopImage.read = {
            reads += 1
            return current
        }
        var pluginReceived: [URL] = []
        let events = PluginEvents(
            panelChanged: engine.panelChanged,
            freshKittyLaunch: Observers(),
            desktopImageChanged: engine.desktopImage.changed
        )
        events.desktopImageChanged.add { pluginReceived.append($0) }
        engine.desktopImage.refresh()
        check(reads == 1 && pluginReceived == [picture],
              "the plugin event is the desktop image's own event: one refresh reaches the plugin observer")
        let beforeReload = reads
        engine.reloadConfig(Config())
        check(reads == beforeReload + 1 && pluginReceived == [picture],
              "reload-config refreshes the desktop image once and emits nothing unchanged")
        let beforeHost = reads
        engine.refreshDesktopImage()
        check(reads == beforeHost + 1, "the host's refreshDesktopImage refreshes the engine's image")
        let beforeSession = reads
        engine.readSpaceSnapshot = { monitors in
            SpaceSight.Snapshot(displays: [monitors[0].id: .init(id: 7, isUserSpace: true)], focusedSpace: 7, separateSpaces: false)
        }
        engine.sessionSpaceDidChange()
        check(reads == beforeSession + 1, "a session space change refreshes the desktop image once")
    }
}
