import AppKit
import Foundation
import WmCore
import WmBarHost

final class FixtureItem: NSView, BarItem {
    var onExtentChanged: (() -> Void)?
    var popupTitle: PopupTitle?
    var presses: [(button: BarPress, point: NSPoint)] = []
    var shownCount = 0
    var hiddenCount = 0

    var size: CGFloat

    init(_ size: CGFloat) {
        self.size = size
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    var extent: CGFloat { size }

    func press(_ button: BarPress, at point: NSPoint) {
        presses.append((button, point))
    }

    func shown() { shownCount += 1 }
    func hidden() { hiddenCount += 1 }
}

extension SelfTest {
    mutating func barItemRules() {
        let strip = NSRect(x: 0, y: 0, width: 1512, height: 57)

        let notched = BarGeometry.leadingFrames(extents: [178], centerMinX: 706, notchLeftEdge: 582.5, bounds: strip)
        let plain = BarGeometry.leadingFrames(extents: [178], centerMinX: 706, notchLeftEdge: nil, bounds: strip)
        let unclocked = BarGeometry.leadingFrames(extents: [178], centerMinX: nil, notchLeftEdge: nil, bounds: strip)
        check(
            notched == [NSRect(x: 396.5, y: 0, width: 178, height: 57)]
                && plain == [NSRect(x: 520, y: 0, width: 178, height: 57)]
                && unclocked == [NSRect(x: 570, y: 0, width: 178, height: 57)],
            "a leading row ends 8 pt left of the clock slot or the notch edge, whichever is nearer, or of the strip's centre without either"
        )

        let packed = BarGeometry.leadingFrames(extents: [178, 164], centerMinX: 706, notchLeftEdge: nil, bounds: strip)
        check(
            packed == [NSRect(x: 348, y: 0, width: 178, height: 57), NSRect(x: 534, y: 0, width: 164, height: 57)],
            "two leading items pack right to left with 8 pt between them"
        )

        let withEmpty = BarGeometry.leadingFrames(extents: [0, 164], centerMinX: 706, notchLeftEdge: nil, bounds: strip)
        check(
            withEmpty[0] == nil && withEmpty[1] == NSRect(x: 534, y: 0, width: 164, height: 57),
            "a zero-extent item gets no frame and takes no space"
        )

        let floored = BarGeometry.leadingFrames(extents: [700], centerMinX: 706, notchLeftEdge: 582.5, bounds: strip)
        check(
            floored == [NSRect(x: 8, y: 0, width: 700, height: 57)],
            "a row that would pass 8 pt from the left edge starts at 8 pt"
        )

        let first = FixtureItem(100)
        let second = FixtureItem(50)
        let panels = [
            [BarItemPlacement(item: first, frame: NSRect(x: 0, y: 0, width: 100, height: 57))],
            [BarItemPlacement(item: second, frame: NSRect(x: 400, y: 0, width: 50, height: 57))],
        ]
        BarController.forwardPresses(leftEdge: true, rightEdge: false, at: NSPoint(x: 410, y: 20), panels: panels, popupFrame: nil)
        BarController.forwardPresses(leftEdge: true, rightEdge: true, at: NSPoint(x: 90, y: 30), panels: panels, popupFrame: nil)
        BarController.forwardPresses(leftEdge: false, rightEdge: false, at: NSPoint(x: 90, y: 30), panels: panels, popupFrame: nil)
        check(
            second.presses.count == 1 && second.presses[0].button == .left && second.presses[0].point == NSPoint(x: 10, y: 20)
                && first.presses.count == 2 && first.presses[0].button == .left && first.presses[1].button == .right
                && first.presses[0].point == NSPoint(x: 90, y: 30) && first.presses[1].point == NSPoint(x: 90, y: 30),
            "left and right edges reach the leading item under the point, in the item's own coordinates; a held button reaches nothing"
        )

        let popupFrame = NSRect(x: 0, y: -450, width: 600, height: 500)
        BarController.forwardPresses(leftEdge: true, rightEdge: true, at: NSPoint(x: 90, y: 30), panels: panels, popupFrame: popupFrame)
        check(first.presses.count == 2, "a press inside the popup frame never reaches a leading item")

        let gapLeft = FixtureItem(100)
        let gapRight = FixtureItem(50)
        let gapped = [[
            BarItemPlacement(item: gapLeft, frame: NSRect(x: 0, y: 0, width: 100, height: 57)),
            BarItemPlacement(item: gapRight, frame: NSRect(x: 200, y: 0, width: 50, height: 57)),
        ]]
        BarController.forwardPresses(leftEdge: true, rightEdge: true, at: NSPoint(x: 150, y: 20), panels: gapped, popupFrame: nil)
        BarController.forwardPresses(leftEdge: true, rightEdge: true, at: NSPoint(x: 210, y: 20), panels: [], popupFrame: nil)
        check(
            gapLeft.presses.isEmpty && gapRight.presses.isEmpty,
            "the gap between items and an empty frame list never hit"
        )

        let width = PopupPanel.size(forScreenWidth: 1512, notchWidth: 347, columns: 2, height: 500).width
        func makePopup(contentTopInset: CGFloat, onCloseRequested: @escaping () -> Void = {}) -> PopupView {
            PopupView(
                frame: NSRect(x: 0, y: 0, width: width, height: 500 + contentTopInset),
                contentTopInset: contentTopInset,
                columns: 2,
                onCloseRequested: onCloseRequested
            )
        }
        func leftPress(at point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }

        let heading = FixtureItem(68)
        let body = FixtureItem(456)
        let cards = FixtureItem(164)
        let controller = FixtureItem(58)
        let popup = makePopup(contentTopInset: 0)
        popup.setBarItems(heading: [heading], body: body, section: [cards, controller])
        let opened = heading.shownCount == 1 && body.shownCount == 1 && cards.shownCount == 1 && controller.shownCount == 1
            && heading.frame == NSRect(x: 540, y: 456, width: 68, height: 44)
            && cards.frame == NSRect(x: 520, y: 278, width: 520, height: 164)
            && controller.frame == NSRect(x: 520, y: 206, width: 520, height: 58)
        check(
            body.frame == NSRect(x: 0, y: 0, width: 520, height: 500),
            "a body item takes the popup's left column from the bottom to the content top at the popup column width"
        )
        popup.mouseDown(with: leftPress(at: NSPoint(x: 600, y: 300)))
        popup.mouseDown(with: leftPress(at: NSPoint(x: 580, y: 480)))
        popup.mouseDown(with: leftPress(at: NSPoint(x: 100, y: 450)))
        check(
            cards.presses.count == 1 && cards.presses[0].button == .left && cards.presses[0].point == NSPoint(x: 80, y: 22)
                && heading.presses.count == 1 && heading.presses[0].button == .left && heading.presses[0].point == NSPoint(x: 40, y: 24)
                && body.presses.count == 1 && body.presses[0].button == .left && body.presses[0].point == NSPoint(x: 100, y: 450)
                && controller.presses.isEmpty,
            "a left press in the popup reaches the body, heading or section item containing the point, in the item's own coordinates, and nothing else"
        )
        popup.removeBarItems()
        check(
            opened && heading.hiddenCount == 1 && body.hiddenCount == 1 && cards.hiddenCount == 1 && controller.hiddenCount == 1
                && !heading.isPlaced && !body.isPlaced && !cards.isPlaced && !controller.isPlaced,
            "a popup shows its heading, body and sections at the slot frames and hides them all when it closes"
        )

        var closes = 0
        let notchedPopup = makePopup(contentTopInset: 37, onCloseRequested: { closes += 1 })
        notchedPopup.setBarItems(heading: [heading], body: body, section: [cards, controller])
        notchedPopup.mouseDown(with: leftPress(at: NSPoint(x: 600, y: 520)))
        check(
            closes == 1 && body.frame == NSRect(x: 0, y: 0, width: 520, height: 500) && cards.presses.count == 1,
            "a press in the popup's top inset closes it without reaching an item, and the body still starts at the popup's bottom"
        )

        let lone = PopupPanel.size(forScreenWidth: 1512, notchWidth: 347, columns: 1, height: 300).width
        let loneCards = FixtureItem(164)
        let oneColumn = PopupView(
            frame: NSRect(x: 0, y: 0, width: lone, height: 300), contentTopInset: 0, columns: 1, onCloseRequested: {}
        )
        oneColumn.setBarItems(heading: [], body: nil, section: [loneCards])
        check(
            loneCards.frame.minX == 0 && loneCards.frame.maxX <= lone,
            "a popup with sections and no body lays its sections out inside its one column (\(loneCards.frame), width \(lone))"
        )
        let loneHeading = FixtureItem(60)
        oneColumn.setBarItems(heading: [loneHeading], body: nil, section: [loneCards])
        check(
            loneHeading.isPlaced && loneHeading.frame.minX >= 0 && loneHeading.frame.maxX <= lone,
            "a popup with sections and no body lays its heading out inside its one column (\(loneHeading.frame), width \(lone))"
        )
        oneColumn.removeBarItems()

        let bodyTitle = PopupTitle(symbol: "square", label: "Body")
        let headingTitle = PopupTitle(symbol: "triangle", label: "Heading")
        let sectionTitle = PopupTitle(symbol: "circle", label: "Section")

        let titledBody = FixtureItem(456)
        titledBody.popupTitle = bodyTitle
        let titledSection = FixtureItem(58)
        titledSection.popupTitle = sectionTitle
        let bodyWins = makePopup(contentTopInset: 0)
        bodyWins.setBarItems(heading: [], body: titledBody, section: [titledSection])

        let untitledHeading = FixtureItem(68)
        let titledHeading = FixtureItem(68)
        titledHeading.popupTitle = headingTitle
        let laterSection = FixtureItem(58)
        laterSection.popupTitle = sectionTitle
        let headingWins = makePopup(contentTopInset: 0)
        headingWins.setBarItems(heading: [untitledHeading, titledHeading], body: nil, section: [laterSection])

        let noTitle = makePopup(contentTopInset: 0)
        noTitle.setBarItems(heading: [FixtureItem(68)], body: FixtureItem(456), section: [FixtureItem(58)])

        check(
            bodyWins.title == bodyTitle && headingWins.title == headingTitle && noTitle.title == nil,
            "a popup's title is the body item's, else the first heading or section item's, else nothing"
        )

        cards.size = 100
        cards.onExtentChanged?()
        check(
            cards.frame == NSRect(x: 520, y: 342, width: 520, height: 100)
                && controller.frame == NSRect(x: 520, y: 270, width: 520, height: 58),
            "a popup item that announces a new extent is laid out again, and so is the section below it"
        )

        let headings = BarGeometry.headingFrames(extents: [68, 40], leftColumnWidth: 520, titleBottom: 456, sideColumn: true)
        check(
            headings == [NSRect(x: 540, y: 456, width: 68, height: 44), NSRect(x: 632, y: 456, width: 40, height: 44)]
                && BarGeometry.headingFrames(extents: [68], leftColumnWidth: 520, titleBottom: 456, sideColumn: false) == [nil],
            "headings sit in the 44 pt title strip from 20 pt into the side column with 24 pt between them, only when the side column exists"
        )

        let stacked = BarGeometry.sectionFrames(extents: [164, 58], sideColumnX: 520, sideColumnWidth: 520, titleBottom: 456)
        check(
            stacked == [NSRect(x: 520, y: 278, width: 520, height: 164), NSRect(x: 520, y: 206, width: 520, height: 58)],
            "sections stack from 14 pt below the title line with 14 pt between them, across the side column's full width"
        )

        let noBody = BarGeometry.sectionFrames(extents: [58], sideColumnX: 0, sideColumnWidth: 520, titleBottom: 456).first ?? nil
        check(
            noBody?.origin.x == 0 && noBody?.width == 520,
            "a popup without a body lays its sections out from its edge, a column wide (got \(noBody.map { "\($0)" } ?? "nil"))"
        )

        let atTheLimit = BarGeometry.sectionFrames(extents: [426], sideColumnX: 520, sideColumnWidth: 520, titleBottom: 456)
        let pastTheLimit = BarGeometry.sectionFrames(extents: [427], sideColumnX: 520, sideColumnWidth: 520, titleBottom: 456)
        check(
            atTheLimit == [NSRect(x: 520, y: 16, width: 520, height: 426)] && pastTheLimit == [nil],
            "a section stops 16 pt above the popup's bottom: one ending at 16 pt is placed, one ending lower is not"
        )

        let tooTall = BarGeometry.sectionFrames(extents: [164, 427, 58], sideColumnX: 520, sideColumnWidth: 520, titleBottom: 456)
        check(
            tooTall[0] == NSRect(x: 520, y: 278, width: 520, height: 164) && tooTall[1] == nil
                && tooTall[2] == NSRect(x: 520, y: 206, width: 520, height: 58),
            "a section that does not fit is not placed and the next one takes its place"
        )

        check(
            near(BarGeometry.popupWidth(screenWidth: 1512, notchWidth: 347, columns: 1), 520.5)
                && BarGeometry.popupColumnWidth(totalWidth: 520.5, columns: 1) == 520
                && BarGeometry.popupColumns(bodyExtent: 0, sectionExtents: [], titleHeight: 44) == 0
                && BarGeometry.popupColumns(bodyExtent: 0, sectionExtents: [58], titleHeight: 44) == 1
                && BarGeometry.popupColumns(bodyExtent: 456, sectionExtents: [], titleHeight: 44) == 1
                && BarGeometry.popupColumns(bodyExtent: 456, sectionExtents: [58], titleHeight: 44) == 2
                && BarGeometry.popupColumns(bodyExtent: 456, sectionExtents: [427], titleHeight: 44) == 1,
            "a popup with no body and no placed section has no columns, a placed body or section is one column of notch * 1.5, and both are two"
        )

        weak var shownItem: FixtureItem?
        weak var emptyItem: FixtureItem?
        autoreleasepool {
            let view = BarPanelView(frame: NSRect(x: 0, y: 0, width: 1600, height: 57))
            let placed = FixtureItem(100)
            let empty = FixtureItem(0)
            shownItem = placed
            emptyItem = empty
            view.setLeadingItems([placed, empty])
            let placedRight = placed.shownCount == 1 && placed.frame == NSRect(x: 692, y: 0, width: 100, height: 57)
                && empty.shownCount == 0 && !empty.isPlaced
            placed.size = 50
            placed.onExtentChanged?()
            let relaid = placed.frame == NSRect(x: 742, y: 0, width: 50, height: 57)
            view.removeLeadingItems()
            check(
                placedRight && placed.hiddenCount == 1 && !placed.isPlaced && empty.hiddenCount == 0,
                "a strip shows its leading item 8 pt left of its centre and hides it on removal; a zero-extent item is never shown or hidden"
            )
            check(relaid, "a strip item that announces a new extent is laid out again, still 8 pt left of the centre")
        }
        check(shownItem == nil && emptyItem == nil, "a rebuilt strip releases the items it stopped showing")
    }
}
