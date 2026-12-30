import Cocoa

// MARK: - Views

/// Nonactivating panel that can still take key/main status: needed for the
/// search field to receive keyboard events without stealing app focus.
final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class RowView: NSView {
    var entry: AppEntry?
    var onActivate: ((AppEntry) -> Void)?

    private var highlighted = false
    /// Last configured identity; lets identical reconfiguration (reopening,
    /// rescan refresh) skip all label and icon work.
    private var configuredPath: String?
    private var configuredName: String?
    private var configuredQuickKey: String?
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let quickLabel = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true

        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)

        label.font = .systemFont(ofSize: 15)
        label.textColor = labelColor
        label.cell?.truncatesLastVisibleLine = true
        addSubview(label)

        quickLabel.font = .systemFont(ofSize: 12)
        quickLabel.textColor = labelColor
        quickLabel.alignment = .right
        addSubview(quickLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Reconfigures a recycled row for a new entry without recreating views.
    /// Reconfiguring the same entry with the same quick slot is a no-op, so
    /// repeated relayouts never pay label/icon work twice.
    func configure(_ newEntry: AppEntry, quickKey: String?) {
        let unchanged =
            configuredPath == newEntry.path
            && configuredName == newEntry.name
            && configuredQuickKey == quickKey
        entry = newEntry
        configuredPath = newEntry.path
        configuredName = newEntry.name
        configuredQuickKey = quickKey
        guard !unchanged else { return }
        label.stringValue = newEntry.name
        quickLabel.stringValue = quickKey ?? ""
        IconLoader.shared.load(
            path: newEntry.path,
            into: iconView,
            placeholder: IconLoader.placeholderIcon
        )
    }

    func reset() {
        entry = nil
        configuredPath = nil
        configuredName = nil
        configuredQuickKey = nil
        iconView.identifier = nil
        iconView.image = nil
        label.stringValue = ""
        quickLabel.stringValue = ""
        setHighlighted(false)
    }

    func setHighlighted(_ newValue: Bool) {
        guard highlighted != newValue else { return }
        highlighted = newValue
        // Layer background color animates cheaply (no drawRect invalidation),
        // keeping arrow-key navigation smooth even with dozens of rows.
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        layer?.backgroundColor = newValue ? selectionColor.cgColor : nil
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        iconView.frame = NSRect(
            x: 10,
            y: (rowHeight - iconSize) / 2,
            width: iconSize,
            height: iconSize
        )
        quickLabel.frame = NSRect(
            x: bounds.width - 44,
            y: (rowHeight - 16) / 2,
            width: 34,
            height: 16
        )
        label.frame = NSRect(
            x: iconView.frame.maxX + 10,
            y: (rowHeight - 20) / 2,
            width: max(quickLabel.frame.minX - iconView.frame.maxX - 20, 20),
            height: 20
        )
    }

    override func mouseDown(with event: NSEvent) {
        if let entry {
            onActivate?(entry)
        }
    }
}

/// One footer keybind hint: a bordered action label above its key label,
/// vertically centered. Width derives from actual glyph sizes because AppKit
/// font metrics differ from GTK's.
final class ActionHintView: NSView {
    private let actionLabel: NSTextField
    private let keyLabel: NSTextField

    var preferredWidth: CGFloat {
        max(
            actionLabel.intrinsicContentSize.width + 14,
            keyLabel.intrinsicContentSize.width + 10
        )
    }

    init(action: String, key: String) {
        actionLabel = NSTextField(labelWithString: action)
        keyLabel = NSTextField(labelWithString: key)
        super.init(frame: .zero)

        actionLabel.font = .systemFont(ofSize: 12)
        actionLabel.textColor = labelColor.withAlphaComponent(0.6)
        actionLabel.alignment = .center
        actionLabel.wantsLayer = true
        actionLabel.layer?.cornerRadius = 3.5
        actionLabel.layer?.borderWidth = 0.5
        actionLabel.layer?.borderColor = labelColor.withAlphaComponent(0.6).cgColor
        addSubview(actionLabel)

        keyLabel.font = .systemFont(ofSize: 12)
        keyLabel.textColor = labelColor.withAlphaComponent(0.35)
        keyLabel.alignment = .center
        addSubview(keyLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        let pillHeight = (actionLabel.font?.boundingRectForFont.height ?? 10) + 5
        let keyHeight = (keyLabel.font?.boundingRectForFont.height ?? 10) + 2
        let stackHeight = pillHeight + 3 + keyHeight
        let stackY = max((bounds.height - stackHeight) / 2, 0)
        actionLabel.frame = NSRect(
            x: 0,
            y: stackY + keyHeight + 3,
            width: bounds.width,
            height: pillHeight
        )
        keyLabel.frame = NSRect(
            x: 0,
            y: stackY,
            width: bounds.width,
            height: keyHeight
        )
    }
}
