import os
import sys

root, mode = sys.argv[1], sys.argv[2]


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


patch("plugins/Transitions/Tests/SelfTestTransitions.swift", [
    (
        "        PluginBench(\"--bench-slide-content\", BenchSlideContent.run)\n",
        "        PluginBench(\"--bench-slide-content\", BenchSlideContent.run),\n"
        "        PluginBench(\"--probe-slide-cover\", SlideCoverProbe.run)\n",
    ),
])
if mode == "fixed":
    patch("plugins/Transitions/WorkspaceSlide.swift", [
        ("wallpaper: display ?? self?.desktopImage(monitor),", "wallpaper: self?.desktopImage(monitor) ?? display,"),
    ])
