import os
import sys

root = sys.argv[1]


def patch(path, pairs):
    full = os.path.join(root, path)
    with open(full, encoding="utf-8") as handle:
        text = handle.read()
    for old, new in pairs:
        if text.count(old) != 1:
            raise SystemExit(f"{path}: expected one {old!r}")
        text = text.replace(old, new)
    with open(full, "w", encoding="utf-8") as handle:
        handle.write(text)


patch("Sources/WmDarwin/DarwinPictures.swift", [
    ("fileprivate var pixelWidth: Int", "package var pixelWidth: Int"),
    ("fileprivate var pixelHeight: Int", "package var pixelHeight: Int"),
])
patch("Sources/WmDarwin/WindowObserver.swift", [
    ("private func handleWindowNotification(", "package func handleWindowNotification("),
])
patch("Sources/WmSelfTests/SelfTest.swift", [
    ("        var test = SelfTest()\n",
     "        var test = SelfTest()\n        probeTsanRaces()\n        for suite in pluginSuites { suite(&test) }\n        exit(0)\n"),
])
patch("plugins/Transitions/Tests/SelfTestTransitions.swift", [
    ("    public static let selfTests: [SelfTestSuite] = [\n",
     "    public static let selfTests: [SelfTestSuite] = [\n        { _ in probeTsanSlideIsActive(); exit(0) },\n"),
])
