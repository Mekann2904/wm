@testable import WmCore
import CoreGraphics
import Foundation

extension SelfTest {

    mutating func windowListDecodeRules() {
        let window: [String: Any] = [
            kCGWindowNumber as String: 7,
            kCGWindowOwnerPID as String: 42,
            kCGWindowLayer as String: 25,
            kCGWindowOwnerName as String: "x",
            kCGWindowIsOnscreen as String: true,
            kCGWindowBounds as String: ["X": 1, "Y": 2, "Width": 300, "Height": 400],
        ]
        let frameless: [String: Any] = [kCGWindowNumber as String: 9, kCGWindowOwnerPID as String: 1]
        let nameless: [String: Any] = [kCGWindowOwnerPID as String: 1]

        let decoded = WindowList.parse([window, frameless, nameless] as CFArray)

        check(decoded.map(\.id) == [7, 9], "a window without a number is not a window; the others keep their order")
        let first = decoded.first
        check(
            first?.pid == 42 && first?.layer == 25 && first?.ownerName == "x" && first?.onScreen == true,
            "the owner, the layer and the on-screen flag come from the window server's dictionary"
        )
        check(first?.bounds == Box(x: 1, y: 2, width: 300, height: 400), "the bounds rectangle is a Box")
        check(decoded.last?.bounds == nil, "a window the server lists without bounds has none")
        check(WindowList.parse([] as CFArray).isEmpty, "an empty list decodes to no window")
    }
}
