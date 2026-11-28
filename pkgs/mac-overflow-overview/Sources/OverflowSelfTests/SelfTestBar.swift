@testable import OverflowKit
import AppKit
import Foundation

extension SelfTest {
    mutating func barDisplayRules() {
        clockFormatting()
        calendarRules()
        geometryMapping()
        notchPlacement()
        calendarPopupRules()
        dnsSwitchRules()
        styleConstantsParity()
        barPanelViewLifetimeRules()
    }

    private mutating func clockFormatting() {
        var components = DateComponents()
        components.year = 2026; components.month = 8; components.day = 27
        components.hour = 13; components.minute = 5
        components.second = 7
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let date = calendar.date(from: components)!
        check(
            BarFormat.clock(date, timeZone: TimeZone(identifier: "Asia/Tokyo")!) == "2026/08/27 13:05:07",
            "clock must render %Y/%m/%d %H:%M:%S with zero padding"
        )
    }

    private mutating func calendarRules() {
        let utc = TimeZone(identifier: "UTC")!

        let august = BarCalendarSpec(year: 2026, month: 8)
        let grid = BarCalendar.monthGrid(august, timeZone: utc)
        check(grid.first?.prefix(6).allSatisfy { $0 == nil } == true, "2026-08 pads 6 leading cells before the Saturday first day")
        check(grid.first?[6] == 1, "2026-08 first day lands on the Sunday-start grid column 6")
        check(grid.flatMap { $0 }.compactMap { $0 } == Array(1...31), "grid carries every day of the month exactly once, in order")
        check(grid.allSatisfy { $0.count == 7 }, "every week row has exactly 7 cells")
        check(grid.count == 5 || grid.count == 6, "month grids span 5 or 6 weeks")

        check(BarCalendar.monthGrid(BarCalendarSpec(year: 2024, month: 3), timeZone: utc).flatMap { $0 }.count % 7 == 0, "all rows are uniform length regardless of trailing padding")
        check(BarCalendar.monthGrid(BarCalendarSpec(year: 2026, month: 13), timeZone: utc) == [], "invalid months render no grid")

        check(BarCalendar.monthTitle(august) == "2026年8月", "month title is yyyy年M月 without zero padding")

        check(BarCalendar.offset(august, byMonths: 1, timeZone: utc) == BarCalendarSpec(year: 2026, month: 9), "next month advances")
        check(BarCalendar.offset(BarCalendarSpec(year: 2016, month: 12), byMonths: 1, timeZone: utc) == BarCalendarSpec(year: 2017, month: 1), "december wraps into january of next year")
        check(BarCalendar.offset(BarCalendarSpec(year: 2025, month: 1), byMonths: -1, timeZone: utc) == BarCalendarSpec(year: 2024, month: 12), "january wraps back into december of previous year")
        check(
            BarCalendar.offset(BarCalendar.offset(august, byMonths: -17, timeZone: utc), byMonths: 17, timeZone: utc) == august,
            "round-trip month offsets restore the original month"
        )
    }

    private mutating func geometryMapping() {
        let primary = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let barFrame = BarGeometry.barFrame(screenFrame: primary)
        check(near(barFrame.maxY, primary.maxY), "bar pins to the top edge of its screen (position fixed; z-order handles the native bar)")
        check(near(barFrame.height, BarStyle.barHeight), "bar height matches the configured bar height")
        check(near(barFrame.width, primary.width), "bar spans the full display width")

        let offsetScreen = CGRect(x: -1920, y: -240, width: 1920, height: 1080)
        let offsetFrame = BarGeometry.barFrame(screenFrame: offsetScreen)
        check(
            offsetFrame.minX == offsetScreen.minX && near(offsetFrame.maxY, offsetScreen.maxY),
            "each display gets its own bar pinned to ITS top edge"
        )
    }

    private mutating func notchPlacement() {
        check(BarGeometry.isNotchedScreen(topInset: 56, deepestScreenTopInset: 56), "deepest inset screen is the built-in one")
        check(!BarGeometry.isNotchedScreen(topInset: 0, deepestScreenTopInset: 56), "external displays are never notch candidates")
        check(BarGeometry.isNotchedScreen(topInset: 0, deepestScreenTopInset: 0) == false, "single external-only setup has no notch drop")

        let legacy = CGFloat(120) + BarStyle.labelGap * 2
        check(
            BarGeometry.clockSlotWidth(textWidth: 120) == legacy * 2,
            "clock slot doubles the legacy hit width"
        )

        check(BarGeometry.clockTextTopInset(barHeight: BarStyle.barHeight, textHeight: 12, notchDepth: 0) == 0, "no notch keeps centered clock")
        check(BarGeometry.clockTextTopInset(barHeight: BarStyle.barHeight, textHeight: 12, notchDepth: 16) == 8, "shallow notch drops by depth minus safety gap")
        check(BarGeometry.clockTextTopInset(barHeight: BarStyle.barHeight, textHeight: 12, notchDepth: 24) == 16, "medium notch still respects the gap formula")
        check(BarGeometry.clockTextTopInset(barHeight: BarStyle.barHeight, textHeight: 12, notchDepth: 56) == 42, "live machine notch depth drops the clock but caps before the bottom margin (57-12-3)")
        check(BarGeometry.clockTextTopInset(barHeight: 40, textHeight: 12, notchDepth: 56) == 25, "deep notch caps before eating the bottom margin")
        check(BarGeometry.clockTextTopInset(barHeight: 10, textHeight: 12, notchDepth: 30) == 0, "degenerate band keeps centering instead of clipping")

        do {
            let steady = NSRect(x: 100, y: 0, width: 220, height: 57)
            let shifted = NSRect(x: 100, y: 0, width: 230, height: 57)
            let full = NSRect(x: 0, y: 0, width: 3000, height: 57)
            check(
                BarGeometry.clockDirtyRect(previous: steady, current: steady, bounds: full) == steady,
                "a steady tick repaints only the clock slot"
            )
            check(
                BarGeometry.clockDirtyRect(previous: steady, current: shifted, bounds: full) == steady.union(shifted),
                "a width change repaints both the old and new slot pixels"
            )
            check(
                BarGeometry.clockDirtyRect(previous: nil, current: steady, bounds: full) == steady,
                "the first label after layout repaints the slot only"
            )
            check(
                BarGeometry.clockDirtyRect(previous: nil, current: nil, bounds: full) == full,
                "before the first layout the whole strip is the region"
            )
        }
    }

    private mutating func calendarPopupRules() {
        check(BarController.clockWatchInterval <= 0.1, "clock click watch polls fast enough to catch short presses")
        let slots = [
            NSRect(x: 0, y: 0, width: 200, height: 57),
            NSRect(x: 300, y: 0, width: 200, height: 57),
        ]
        check(BarController.clockSlotIndex(containing: NSPoint(x: 100, y: 28), frames: slots) == 0, "clock slot hit-test resolves the first screen")
        check(BarController.clockSlotIndex(containing: NSPoint(x: 400, y: 28), frames: slots) == 1, "clock slot hit-test resolves the second screen")
        check(BarController.clockSlotIndex(containing: NSPoint(x: 250, y: 28), frames: slots) == nil, "the gap between slots is not a click target")
        check(BarController.clockSlotIndex(containing: NSPoint(x: 0, y: 0), frames: [.zero]) == nil, "zero-frame placeholder screens never match")

        let rect = NSRect(x: 10, y: 20, width: 288, height: 238)
        let path = BarGeometry.islandBadgePath(in: rect)
        let box = path.boundingBoxOfPath
        check(abs(box.minX - rect.minX) < 0.5 && abs(box.maxX - rect.maxX) < 0.5, "badge spans the full width of its frame")
        check(abs(box.minY - rect.minY) < 0.5 && abs(box.maxY - rect.maxY) < 0.5, "badge height matches its frame")
        check(CalendarPopupBadgeShape.bottomRadius == 22, "bottom-only rounding radius stays put")

        check(
            BarGeometry.calendarBadgeWidth(screenWidth: 2560, notchWidth: 347, columns: 2) == 1041,
            "badge width = two columns of notch * 1.5"
        )
        check(
            BarGeometry.calendarBadgeWidth(screenWidth: 1000, notchWidth: 900, columns: 2) == 1000,
            "an absurd notch estimate is capped by the screen width"
        )
        for (screenWidth, notchWidth) in [(1512.0, 520.0), (1024.0, 520.0), (1024.0, 150.0), (2560.0, 520.0)] {
            let screen = NSRect(x: 0, y: 0, width: screenWidth, height: 1000)
            let width = CalendarPopupPanel.size(
                forScreenWidth: screen.width,
                notchWidth: CGFloat(notchWidth),
                columns: 2
            ).width
            let left = BarGeometry.barFrame(screenFrame: screen).midX - width / 2
            check(
                width <= screenWidth,
                "the two-column calendar badge is no wider than a \(Int(screenWidth))pt screen at a \(Int(notchWidth))pt notch"
            )
            check(
                left >= 0 && left + width <= screenWidth,
                "the calendar badge hangs inside a \(Int(screenWidth))pt screen at a \(Int(notchWidth))pt notch"
            )
        }
        let estimated = BarGeometry.estimateNotchWidth(
            screenWidth: 1512,
            menuBarBandWindows: [
                (x: 560, width: 150), (x: 892, width: 150),
            ]
        )
        check(near(estimated, 182), "the notch is the empty run between the flanking band clusters")
        check(
            near(CalendarPopupPanel.size(forScreenWidth: 1512, notchWidth: CGFloat(estimated), columns: 2).width, 546),
            "the calendar popup is sized from the measured notch"
        )
        check(
            near(
                BarGeometry.estimateNotchWidth(
                    screenWidth: 1512,
                    menuBarBandWindows: [(x: 850, width: 150)]
                ),
                205.0
            ),
            "a lone band cluster's outer margin is not a notch; it falls back to the physical ratio"
        )
        check(
            near(
                BarGeometry.estimateNotchWidth(
                    screenWidth: 1512,
                    menuBarBandWindows: [(x: 130, width: 520), (x: 1250, width: 30), (x: 1330, width: 132)]
                ),
                205.0
            ),
            "band windows that all fail the centered filter fall back to the physical ratio"
        )
        check(
            near(BarGeometry.estimateNotchWidth(screenWidth: 1512, menuBarBandWindows: []), 205.0),
            "no band windows falls back to the 14\"/16\" physical ratio"
        )

        check(path.contains(CGPoint(x: rect.midX, y: rect.maxY - 1)), "top edge is solid — the badge hangs from the bar")
        check(
            !path.contains(CGPoint(x: rect.minX + 1, y: rect.minY + 1)),
            "bottom corners are rounded away like the Dynamic Island"
        )
    }

    private mutating func dnsSwitchRules() {
        check(
            DnsControl.classify(getDnsServersOutput: "There aren't any DNS Servers set on Wi-Fi.\n") == .provider(.dhcp),
            "unset manual servers classify as DHCP (manual解除状態)"
        )
        check(
            DnsControl.classify(getDnsServersOutput: DnsProvider.cloudflare.servers.joined(separator: "\n")) == .provider(.cloudflare),
            "the exact Cloudflare set classifies as Cloudflare"
        )
        check(
            DnsControl.classify(getDnsServersOutput: DnsProvider.google.servers.reversed().joined(separator: "\n")) == .provider(.google),
            "classification is order-insensitive"
        )
        check(
            DnsControl.classify(getDnsServersOutput: "1.1.1.1\n9.9.9.9") == .custom,
            "unknown server sets classify as custom instead of guessing"
        )
        check(
            DnsControl.classify(getDnsServersOutput: "") == .custom,
            "failed/empty reads classify as custom rather than DHCP"
        )
        check(
            DnsControl.setDnsServersArguments(provider: .dhcp) == ["-setdnsservers", "Wi-Fi", "empty"],
            "DHCP clears manual servers via empty"
        )
        check(
            Array(DnsControl.setDnsServersArguments(provider: .cloudflare).dropFirst(2)) == DnsProvider.cloudflare.servers,
            "providers pass their full v4+v6 server list to networksetup"
        )
        check(
            DnsProvider.dhcp.servers.isEmpty && !DnsProvider.cloudflare.servers.isEmpty,
            "DHCP carries no manual servers while providers do"
        )
        check(
            DnsLatency.parseDigQueryTime(";; Query time: 26 msec\n;; SERVER: 1.1.1.1#53(1.1.1.1)") == 26,
            "dig +stats query time parsing takes the first msec value"
        )
        check(
            DnsLatency.parseDigQueryTime(";; communications error to 1.2.3.4#53: connection refused") == nil,
            "dig failures yield no sample instead of a bogus zero"
        )
        let scutilFixture = """
        DNS configuration

        resolver #1
          search domain[0] : tail123456.ts.net
          nameserver[0] : 100.100.100.100
          nameserver[1] : fd7a:115c:a1e0::53
          if_index : 19 (utun4)

        resolver #2
          nameserver[0] : 2001:db8:50c4:7500:3ae0:8eff:fe5b:c7e
          nameserver[1] : 192.168.1.1
          if_index : 11 (en0)
        """
        check(
            DnsLatency.systemResolverServers(scutilDnsOutput: scutilFixture)
                == ["2001:db8:50c4:7500:3ae0:8eff:fe5b:c7e", "192.168.1.1"],
            "system resolvers exclude Tailscale MagicDNS and keep scutil order"
        )
        check(
            DnsLatency.measurementTarget(provider: .dhcp, systemResolvers: ["192.168.1.1"]) == "192.168.1.1"
                && DnsLatency.measurementTarget(provider: .cloudflare, systemResolvers: ["192.168.1.1"]) == "1.1.1.1"
                && DnsLatency.measurementTarget(provider: .dhcp, systemResolvers: []) == nil,
            "latency targets: providers hit their primary server, DHCP hits the live system resolver"
        )
        check(
            near(CalendarPopupPanel.defaultHeight, 500),
            "the two-column popup keeps the historical 500pt height — DNS is added beside, not below"
        )
        check(
            near(CalendarPopupPanel.size(forScreenWidth: 1512, notchWidth: 347, columns: 2).width, 1041),
            "popup width holds the calendar + DNS columns at notch * 1.5 each"
        )
        check(
            near(BarGeometry.calendarColumnWidth(totalWidth: 614, columns: 2), 307),
            "the calendar column keeps its single-column width inside the doubled popup"
        )
        check(
            ControllerModeViewState.from(modeName: "desktop") == .cursor
                && ControllerModeViewState.from(modeName: "game") == .steam
                && ControllerModeViewState.from(modeName: nil) == .unavailable,
            "controller popup reflects desktop/game companion modes and unavailable state"
        )
        let sectionFrames = BarGeometry.sectionFrames(
            extents: [DnsSectionItem().extent, ControllerCardItem().extent],
            leftColumnWidth: 307,
            titleBottom: CalendarPopupPanel.titleBottom
        )
        check(
            { guard let dnsCards = sectionFrames[0], let controller = sectionFrames[1] else { return false }
              return controller.minY >= 16 && controller.maxY < dnsCards.minY
            }(),
            "controller mode switch fits below DNS cards without overlapping the popup edge"
        )
        check(
            BarAssets.cloudflareIcon != nil && BarAssets.googleIcon != nil,
            "the DNS provider SVGs decode from the Nix-generated asset table"
        )
        check(
            (BarAssets.cloudflareIcon?.size.width ?? 0) > 1 && (BarAssets.googleIcon?.size.width ?? 0) > 1,
            "DNS provider marks embed at real intrinsic sizes too"
        )
    }

    private mutating func styleConstantsParity() {
        check(near(BarStyle.barHeight, 57), "--bar height matches the measured native menu bar (57pt)")
        check(near(BarStyle.backgroundAlpha, 0.0), "background fill is fully transparent (tint removed)")
        check(BarStyle.fontFamily == "Hack Nerd Font", "fonts use the bar style font family")
        check(near(Double(BarStyle.statusFontSize), 10), "right cluster font size 10 (--default)")
        check(
            NSWindow.Level.statusBar.rawValue == 25,
            "statusBar level stays 25 across SDKs"
        )
        let barLevel = NSWindow.Level.statusBar.rawValue + 1
        let popupLevel = barLevel + 1
        check(
            barLevel > CGWindowLevelForKey(.mainMenuWindow) && barLevel > NSWindow.Level.statusBar.rawValue,
            "bar sits ABOVE the always-visible macOS 26 native menu bar"
        )
        check(
            CGWindowLevelForKey(.popUpMenuWindow) > popupLevel,
            "popup menus still render above the bar stack"
        )
        check(
            CGWindowLevelForKey(.normalWindow) < barLevel,
            "bar covers normal app windows"
        )
    }

    private mutating func barPanelViewLifetimeRules() {
        let controller = BarController(config: Config())
        weak var wired: BarPanelView?
        autoreleasepool {
            let view = BarPanelView(frame: NSRect(x: 0, y: 0, width: 1600, height: 57))
            controller.wirePanelView(view, slotIndex: 0)
            let cards = FixtureItem(178)
            view.setLeadingItems([cards])
            check(
                view.onClockClicked != nil && view.onClockFrameChanged != nil
                    && cards.isPlaced && cards.frame == NSRect(x: 614, y: 0, width: 178, height: 57),
                "wiring installs the bar view's two callbacks and places its leading item left of the clock"
            )
            wired = view
        }
        check(wired == nil, "a rebuilt bar releases the view it stopped showing")
    }
}
