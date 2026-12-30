import WmCore
import Cocoa
import Darwin

// MARK: - App delegate

/// One footer/menu action hint. Typed so the alt+j menu never reverse-
/// maps display labels back to behavior — a label refactor cannot silently
/// drop menu items.
enum FooterHint: Equatable {
    case launch(DesktopAppAction)
    case pinToggle
    case pinMove(delta: Int)

    var label: String {
        switch self {
        case .launch(let action): action.label
        case .pinToggle: "pin"
        case .pinMove(let delta): delta < 0 ? "pinup" : "pindown"
        }
    }

    var keyLabel: String {
        switch self {
        case .launch(let action): action.keyLabel
        case .pinToggle: "⌃ p"
        case .pinMove(let delta): delta < 0 ? "⌃ j" : "⌃ k"
        }
    }
}

final class SearchPanelController:
    NSObject, InputExtension, NSWindowDelegate, NSTextFieldDelegate
{
    private var panel: LauncherPanel!
    private var contentContainer: NSView!
    private var field: NSTextField!
    private var separator: NSView!
    private var searchContainer: NSView!
    private var footerView: NSView!
    private var actionHints: [ActionHintView] = []
    private var scrollView: NSScrollView!
    private var listView: FlippedView!

    private var entries: [AppEntry] = []
    private var visible: [AppEntry] = []
    private var pinModel = PinModel()
    private var rowsByIndex: [Int: RowView] = [:]
    private var recycledRows: [RowView] = []
    private var boundsObserver: NSObjectProtocol?
    private var idlePurgeWork: DispatchWorkItem?
    private static let idleCacheTTL: TimeInterval = 30
    private static let rowOverscan = 2
    private var selectedIndex = 0
    private var listAreaHeight: CGFloat = CGFloat(maxVisibleRows) * rowHeight

    private var lastScan = Date.distantPast
    private var rescanning = false

    private var keyMonitor: Any?
    /// Bumps on every open/close so stale animation completions no-op.
    private var uiGeneration = 0
    /// True between a close request and its fade-out completion, so the
    /// resignKey side effect of hide() itself cannot re-enter hide().
    private var isClosing = false
    /// True while the alt+j action menu runs its nested tracking loop, so
    /// menu clicks do not register as focus loss.
    private var isMenuUp = false
    /// Footer hints currently rendered; change detection keeps arrow keys
    /// from tearing down and rebuilding identical hint views.
    private var renderedFooterHints: [FooterHint] = []

    private func prepare() {
        buildPanel()

        if entries.isEmpty {
            rescanEntries(async: false)
        }
        IconLoader.shared.prefetch(paths: entries.map(\.path))
        // Warm the view tree too, while the panel is hidden: the first open
        // then only reconfigures recycled rows instead of allocating one view
        // per app, so open #1 costs the same as every later open.
        applyFilter("")
        layoutPanelContent()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            return self.handleKey(event)
        }
    }

    // MARK: Panel construction

    private func buildPanel() {
        panel = LauncherPanel(
            contentRect: NSRect(x: 0, y: 0, width: launcherWidth, height: 200),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isMovable = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.colorSpace = .sRGB
        panel.animationBehavior = .none
        panel.delegate = self

        // Walker's default box is opaque #1f1f28 (not macOS vibrancy); a plain
        // layer-backed NSView avoids NSVisualEffectView's CABackdropLayer, Metal
        // shaders, and CoreUI material backing stores.
        contentContainer = NSView()
        contentContainer.wantsLayer = true
        contentContainer.layer?.backgroundColor = windowColor.cgColor
        contentContainer.layer?.cornerRadius = panelCornerRadius
        contentContainer.layer?.masksToBounds = true
        panel.contentView = contentContainer

        // The search box background is a separate rounded layer. NSTextField's
        // own drawsBackground paints a plain rectangle that ignores the field
        // layer's cornerRadius, so the field itself stays transparent.
        searchContainer = NSView()
        searchContainer.wantsLayer = true
        searchContainer.layer?.backgroundColor = searchColor.cgColor
        searchContainer.layer?.cornerRadius = 10
        searchContainer.layer?.masksToBounds = true
        contentContainer.addSubview(searchContainer)

        field = NSTextField()
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "Search"
        field.font = .systemFont(ofSize: 15)
        field.textColor = labelColor
        field.usesSingleLineMode = true
        field.delegate = self
        // The field lives inside the container; its frame carries the CSS
        // padding so placeholder, caret, and text share one rect.
        searchContainer.addSubview(field)

        separator = NSView()
        separator.wantsLayer = true
        separator.layer?.backgroundColor = searchColor.cgColor
        contentContainer.addSubview(separator)

        footerView = NSView()
        contentContainer.addSubview(footerView)
        updateFooter()

        listView = FlippedView()
        scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = listView
        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.updateVisibleRows()
        }
        contentContainer.addSubview(scrollView)
    }

    private var panelHeight: CGFloat {
        panelBottomInset + footerHeight + 0.5 + listAreaHeight
            + searchListGap + searchRowHeight + contentInset
    }

    /// Upstream desktopapplications actions, in upstream config order. The
    /// launch actions come from the shared `DesktopAppAction` catalog; the
    /// pin group varies with the selection (pinned items show pinup/pindown
    /// and "unpin", everything else shows "pin").
    private var currentActionHints: [FooterHint] {
        var hints = DesktopAppAction.allCases
            .filter { $0 != .start }
            .map { FooterHint.launch($0) }
        if selectedEntryIsPinned {
            hints.append(.pinMove(delta: -1))
            hints.append(.pinMove(delta: 1))
        }
        hints.append(.pinToggle)
        hints.append(.launch(.start))
        return hints
    }

    private var selectedEntryIsPinned: Bool {
        selectedEntry().map { pinModel.contains($0.path) } ?? false
    }

    private func selectedEntry() -> AppEntry? {
        guard selectedIndex >= 0 && selectedIndex < visible.count else { return nil }
        return visible[selectedIndex]
    }

    /// Rebuilds the footer hint views only when the hint set actually
    /// changed; moving the selection between same-kind rows stays free.
    private func updateFooter() {
        let hints = currentActionHints
        guard hints != renderedFooterHints else { return }
        renderedFooterHints = hints
        actionHints.forEach { $0.removeFromSuperview() }
        actionHints = hints.map { ActionHintView(action: $0.label, key: $0.keyLabel) }
        actionHints.forEach(footerView.addSubview)
        layoutFooterHints()
    }

    private func layoutFooterHints() {
        let gap: CGFloat = 10
        let hintWidths = actionHints.map(\.preferredWidth)
        let totalHintWidth = hintWidths.reduce(0, +)
            + gap * CGFloat(max(actionHints.count - 1, 0))
        var hintX = max(0, footerView.bounds.width - totalHintWidth)
        for (index, hint) in actionHints.enumerated() {
            hint.frame = NSRect(
                x: hintX,
                y: 5,
                width: hintWidths[index],
                height: 42
            )
            hintX += hintWidths[index] + gap
        }
    }

    private func layoutPanelContent() {
        let width = launcherWidth
        contentContainer.setFrameSize(NSSize(width: width, height: panelHeight))

        // Unflipped coordinates: footer at bottom, results in the middle,
        // and Walker's boxed search input at the top.
        footerView.frame = NSRect(
            x: contentInset,
            y: panelBottomInset,
            width: width - 2 * contentInset,
            height: footerHeight
        )
        layoutFooterHints()
        separator.frame = NSRect(
            x: contentInset,
            y: panelBottomInset + footerHeight,
            width: width - 2 * contentInset,
            height: 0.5
        )
        let listBottom = separator.frame.maxY
        scrollView.frame = NSRect(
            x: contentInset,
            y: listBottom,
            width: width - 2 * contentInset,
            height: listAreaHeight
        )
        let searchBaseline = listBottom + listAreaHeight + searchListGap
        searchContainer.frame = NSRect(
            x: contentInset,
            y: searchBaseline,
            width: width - 2 * contentInset,
            height: searchRowHeight
        )
        // Padding is baked into the field's frame instead of a custom cell:
        // the field editor (caret + typed text) lives inside these bounds,
        // so placeholder, caret, and text all share one predictable rect.
        field.frame = NSRect(
            x: 10,
            y: (searchRowHeight - 20) / 2,
            width: searchContainer.bounds.width - 20,
            height: 20
        )
    }

    static func visibleRowRange(
        contentOffsetY: CGFloat,
        viewportHeight: CGFloat,
        rowHeight: CGFloat,
        totalCount: Int,
        overscan: Int = rowOverscan
    ) -> Range<Int> {
        guard totalCount > 0, rowHeight > 0 else { return 0..<0 }
        let height = max(viewportHeight, rowHeight)
        let first = max(0, Int(floor(contentOffsetY / rowHeight)) - overscan)
        let last = min(totalCount, Int(ceil((contentOffsetY + height) / rowHeight)) + overscan)
        guard first < last else { return 0..<0 }
        return first..<last
    }

    /// Virtualizes the list so only the rows intersecting the scroll viewport
    /// (plus a small overscan) exist as AppKit views, avoiding hundreds of
    /// off-screen layers, text fields, and icon views.
    private func layoutRows() {
        let listWidth = launcherWidth - 2 * contentInset
        // Document height must cover ALL rows, not just the visible area,
        // or the scroll view has nothing to scroll when the selection moves
        // beyond the first maxVisibleRows entries. The panel frame stays
        // fixed (listAreaHeight); only the document grows.
        listView.setFrameSize(
            NSSize(width: listWidth, height: CGFloat(visible.count) * rowHeight)
        )
        updateVisibleRows()
        updateFooter()
    }

    private func updateVisibleRows() {
        guard scrollView != nil, listView != nil else { return }
        let listWidth = launcherWidth - 2 * contentInset
        let clipBounds = scrollView.contentView.bounds
        let viewportHeight = clipBounds.height > 0 ? clipBounds.height : listAreaHeight
        let range = Self.visibleRowRange(
            contentOffsetY: clipBounds.origin.y,
            viewportHeight: viewportHeight,
            rowHeight: rowHeight,
            totalCount: visible.count
        )

        let maxPoolSize = maxVisibleRows + Self.rowOverscan * 2 + 2
        let staleIndices = rowsByIndex.keys.filter { !range.contains($0) }
        for index in staleIndices {
            guard let row = rowsByIndex.removeValue(forKey: index) else { continue }
            row.isHidden = true
            row.setHighlighted(false)
            if recycledRows.count < maxPoolSize {
                recycledRows.append(row)
            } else {
                row.reset()
                row.removeFromSuperview()
            }
        }

        for index in range {
            let row: RowView
            if let existing = rowsByIndex[index] {
                row = existing
            } else if let recycled = recycledRows.popLast() {
                row = recycled
                rowsByIndex[index] = row
            } else {
                row = RowView()
                row.onActivate = { [weak self] entry in
                    self?.launch(entry)
                }
                listView.addSubview(row)
                rowsByIndex[index] = row
            }
            row.isHidden = false
            let frame = NSRect(
                x: 0,
                y: CGFloat(index) * rowHeight,
                width: listWidth,
                height: rowHeight
            )
            if row.frame != frame {
                row.frame = frame
            }
            row.configure(
                visible[index],
                quickKey: pinModel.quickLabel(for: visible[index].path)
            )
            row.setHighlighted(index == selectedIndex)
        }
    }

    private func releaseVisibleRowImages() {
        for row in rowsByIndex.values {
            row.reset()
            row.isHidden = true
        }
        for row in recycledRows {
            row.reset()
            row.isHidden = true
        }
        recycledRows.append(contentsOf: rowsByIndex.values)
        rowsByIndex.removeAll()
        let maxPoolSize = maxVisibleRows + Self.rowOverscan * 2
        while recycledRows.count > maxPoolSize {
            recycledRows.removeLast().removeFromSuperview()
        }
    }

    // MARK: Data

    private func rescanEntries(async: Bool) {
        if async {
            guard !rescanning else { return }
            rescanning = true
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let scanned = LauncherStore.scan(rootPaths: LauncherStore.standardRootPaths())
                // A background rescan landing mid-fade would re-render every
                // row during the open animation. Identical app sets skip the
                // refresh entirely; changed ones still refresh live.
                let previousPaths = self?.entries.map(\.path) ?? []
                let pathsChanged = scanned.map(\.path) != previousPaths
                DispatchQueue.main.async {
                    guard let self, self.panel != nil else { return }
                    self.rescanning = false
                    self.entries = scanned
                    self.lastScan = Date()
                    IconLoader.shared.prefetch(paths: scanned.map(\.path))
                    // Refresh the visible list if the user has not typed yet.
                    if self.panel.isVisible && self.field.stringValue.isEmpty && pathsChanged {
                        self.applyFilter("")
                    }
                }
            }
        } else {
            entries = LauncherStore.scan(rootPaths: LauncherStore.standardRootPaths())
            lastScan = Date()
        }
    }

    private func applyFilter(_ rawQuery: String) {
        visible = LauncherStore.filter(entries, rawQuery: rawQuery)
        visible = PinModel.applyPinning(
            visible,
            pinnedOrder: pinModel.order,
            rawQuery: rawQuery
        )
        selectedIndex = visible.isEmpty ? -1 : 0
        // NOTE: the panel frame deliberately does NOT change here. Resizing
        // on every keystroke is the main source of perceived jank.
        layoutRows()
        if selectedIndex >= 0 {
            scrollToRow(selectedIndex, animated: false)
        } else {
            scrollToTop()
        }
    }

    private func highlightSelection() {
        for (index, row) in rowsByIndex {
            row.setHighlighted(index == selectedIndex)
        }
        // Selection changes which pin actions apply; updateFooter's change
        // detection keeps this cheap for same-kind selection moves.
        updateFooter()
    }

    private func scrollToTop() {
        listView.scroll(NSPoint(x: 0, y: 0))
        updateVisibleRows()
    }

    private func scrollToRow(_ index: Int, animated: Bool) {
        guard index >= 0 && index < visible.count else { return }
        let rowTop = CGFloat(index) * rowHeight
        let rowBottom = rowTop + rowHeight
        let bounds = scrollView.contentView.bounds
        var origin = bounds.origin.y
        if rowTop < origin {
            origin = rowTop
        } else if rowBottom > origin + bounds.height {
            origin = rowBottom - bounds.height
        } else {
            return
        }
        if animated {
            NSAnimationContext.runAnimationGroup(
                { context in
                    context.duration = 0.12
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    scrollView.contentView.animator().setBoundsOrigin(
                        NSPoint(x: 0, y: origin)
                    )
                },
                completionHandler: { [weak self] in
                    self?.updateVisibleRows()
                }
            )
        } else {
            listView.scroll(NSPoint(x: 0, y: origin))
            updateVisibleRows()
        }
    }

    // MARK: Show / hide

    func toggle() {
        if panel == nil { prepare() }
        FileHandle.standardError.write(
            Data("[mac-launcher] toggle: visible=\(panel.isVisible) isClosing=\(isClosing)\n".utf8)
        )
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    func holdsFocus() -> Bool { panel?.isVisible == true }

    func releaseFocusHold() {
        guard holdsFocus(), !isMenuUp, !panel.frame.contains(NSEvent.mouseLocation) else { return }
        hide()
    }

    func stop() {
        uiGeneration += 1
        idlePurgeWork?.cancel()
        idlePurgeWork = nil
        tearDownPanel(dropEntries: true)
    }

    private func tearDownPanel(dropEntries: Bool = false) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        boundsObserver = nil
        releaseVisibleRowImages()
        recycledRows.forEach { $0.removeFromSuperview() }
        recycledRows.removeAll()
        actionHints.forEach { $0.removeFromSuperview() }
        actionHints.removeAll()
        renderedFooterHints.removeAll()
        visible.removeAll()
        if dropEntries {
            entries.removeAll()
            lastScan = .distantPast
        }
        IconLoader.shared.clearCache()
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
        contentContainer = nil
        field = nil
        separator = nil
        searchContainer = nil
        footerView = nil
        scrollView = nil
        listView = nil
        CATransaction.flush()
    }

    private func show() {
        let startedAt = CACurrentMediaTime()
        idlePurgeWork?.cancel()
        idlePurgeWork = nil
        // Cancels any in-flight close: bumping the generation makes its
        // completionHandler a no-op, and the panel is fully re-shown below.
        uiGeneration += 1
        isClosing = false

        // Served from the warm cache; a stale cache triggers a background
        // rescan but never delays the open.
        if Date().timeIntervalSince(lastScan) > scanStalenessInterval {
            rescanEntries(async: true)
        }
        field.stringValue = ""
        applyFilter("")

        // Height is fixed for the lifetime of this open, derived from the
        // full list size (capped), so typing cannot resize the panel.
        listAreaHeight = CGFloat(min(max(visible.count, 1), maxVisibleRows)) * rowHeight
        layoutPanelContent()

        panel.alphaValue = 0
        panel.setFrame(centeredPanelFrame(), display: false)
        panel.invalidateShadow()
        panel.orderFrontRegardless()

        // The panel is nonactivating, but the launcher app itself must become
        // the active application, or AppKit routes key events to the previous
        // front app and arrow keys never reach the field.
        NSApp.activate(ignoringOtherApps: true)

        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)

        // The activate/makeFirstResponder pair above can lose the responder
        // race with the previously front app. Re-assert on the next runloop
        // tick via the window (field.becomeFirstResponder alone does not
        // start a proper field-editor session).
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel?.isVisible == true else { return }
            if self.field.currentEditor() == nil {
                self.panel.makeFirstResponder(self.field)
            }
        }

        // Fade in at the final frame — no scale-up: the panel appears at
        // exactly its final size and position. 80ms easeOut keeps the
        // keypress-to-paint path under the 100ms perception floor.
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = openAnimationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        })
        logShowLatency(since: startedAt, label: "ordered")
        DispatchQueue.main.async { [weak self, startedAt] in
            // Lands on the next runloop pass, by which point AppKit has
            // flushed the first painted frame — a close upper bound on
            // actual time-to-paint.
            self?.logShowLatency(since: startedAt, label: "painted")
        }
    }

    private func logShowLatency(since startedAt: CFTimeInterval, label: String) {
        FileHandle.standardError.write(
            Data(
                "[mac-launcher] show \(label): \(Int((CACurrentMediaTime() - startedAt) * 1000))ms\n"
                    .utf8
            )
        )
    }

    private func hide() {
        guard !isClosing else { return }
        isClosing = true
        uiGeneration += 1
        let generation = uiGeneration
        panel.makeFirstResponder(nil)
        NSAnimationContext.runAnimationGroup(
            { context in
                context.duration = 0.1
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0
            },
            completionHandler: { [weak self] in
                guard let self, self.uiGeneration == generation else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.isClosing = false
                self.releaseVisibleRowImages()
                self.scheduleIdlePurge(generation: generation)
                // Return keyboard focus to the previously active app, since
                // show() activated this process to receive key events.
                if NSApp.isActive && NSApp.keyWindow == nil { NSApp.deactivate() }
            }
        )
    }

    private func scheduleIdlePurge(generation: Int) {
        idlePurgeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.uiGeneration == generation, self.panel?.isVisible != true else { return }
            self.idlePurgeWork = nil
            self.tearDownPanel()
            malloc_zone_pressure_relief(nil, 0)
        }
        idlePurgeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleCacheTTL, execute: work)
    }

    /// Centered on the screen that contains the pointer, per Walker's
    /// behavior of following the active display.
    private func centeredPanelFrame() -> NSRect {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSPointInRect(mouse, $0.frame) } ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSRect(
            x: visibleFrame.midX - launcherWidth / 2,
            y: visibleFrame.midY - panelHeight / 2,
            width: launcherWidth,
            height: panelHeight
        )
    }

    private func launch(_ entry: AppEntry, action: DesktopAppAction = .start) {
        let configuration = NSWorkspace.OpenConfiguration()
        // Every launcher launch must open a NEW window: a plain open of an
        // already-running app only re-activates its existing windows.
        // Requesting a second application instance (`open -n`) gives
        // multi-instance apps a fresh window, and single-instance apps
        // forward to their running copy, which opens a window or activates.
        configuration.createsNewApplicationInstance = true
        configuration.activates = !action.keepOpen
        NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: entry.path),
            configuration: configuration
        )
        if action.keepOpen {
            moveSelection(1)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(field)
        } else {
            hide()
        }
    }

    // MARK: Events

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard panel.isVisible, field.window === panel else { return event }
        guard let action = LauncherKeyBindings.action(
            keyCode: Int(event.keyCode),
            modifiers: event.modifierFlags
        ) else {
            return event
        }
        perform(action)
        return nil
    }

    private func perform(_ action: LauncherAction) {
        switch action {
        case .moveSelection(let delta):
            moveSelection(delta)
        case .launch(let appAction):
            if let entry = selectedEntry() {
                launch(entry, action: appAction)
            }
        case .quickActivate(let slot):
            quickActivate(slot: slot)
        case .togglePin:
            togglePin()
        case .movePin(let delta):
            movePin(delta)
        case .showActions:
            showActionsMenu()
        case .close:
            hide()
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !visible.isEmpty else { return }
        let next = max(0, min(visible.count - 1, selectedIndex + delta))
        guard next != selectedIndex else { return }
        selectedIndex = next
        highlightSelection()
        scrollToRow(selectedIndex, animated: true)
    }

    private func togglePin() {
        guard let entry = selectedEntry() else { return }
        pinModel.toggle(entry.path)
        pinModel.persist()
        applyFilter(field.stringValue)
        restoreSelection(to: entry.path)
    }

    /// Walker's pinup/pindown: swap the selected pinned app with its pin
    /// neighbor and keep the selection on it for repeated presses.
    private func movePin(_ delta: Int) {
        guard let entry = selectedEntry() else { return }
        pinModel.move(entry.path, delta: delta)
        pinModel.persist()
        applyFilter(field.stringValue)
        restoreSelection(to: entry.path)
    }

    /// Re-selects the same app after a pin change re-sorted the list.
    private func restoreSelection(to path: String) {
        guard let index = visible.firstIndex(where: { $0.path == path }) else { return }
        selectedIndex = index
        highlightSelection()
        scrollToRow(index, animated: true)
    }

    private func quickActivate(slot: Int) {
        guard let target = pinModel.quickTarget(slot: slot, visible: visible) else { return }
        FileHandle.standardError.write(
            Data("[mac-launcher] quick activate F\(slot + 1): \(target.name)\n".utf8)
        )
        launch(target)
    }

    // MARK: Walker's show_actions (alt j)

    /// Walker's `show_actions` presents the actions available on the selected
    /// item (upstream default: alt j). Menu contents come from the same
    /// currentActionHints list as the footer, resolved through the typed
    /// FooterHint — a label refactor can never silently drop menu items.
    private func showActionsMenu() {
        guard let entry = selectedEntry() else { return }

        let menu = NSMenu()
        let addAction: (String, @escaping () -> Void) -> Void = { [weak self] title, handler in
            guard let self else { return }
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.target = self
            item.action = #selector(self.menuAction(_:))
            item.representedObject = handler
            menu.addItem(item)
        }

        // Menu contents come from the same currentActionHints list as the
        // footer, so the two surfaces cannot drift apart.
        for hint in currentActionHints {
            switch hint {
            case .launch(let action):
                addAction(hint.label) { self.launch(entry, action: action) }
            case .pinToggle:
                addAction(hint.label) { self.togglePin() }
            case .pinMove:
                // pinup/pindown are footer key hints with no menu analog.
                continue
            }
        }

        // Present the menu above the panel, aligned to the selected row —
        // matching where Walker draws its action list. popUp runs a nested
        // tracking loop; isMenuUp keeps that loop's focus churn from hiding
        // the panel via windowDidResignKey.
        let rowScreenY: CGFloat
        if selectedIndex >= 0 && selectedIndex < visible.count {
            let rowFrame = NSRect(
                x: 0,
                y: CGFloat(selectedIndex) * rowHeight,
                width: launcherWidth - 2 * contentInset,
                height: rowHeight
            )
            let listFrameInPanel = listView.convert(rowFrame, to: nil)
            rowScreenY = panel.convertToScreen(listFrameInPanel).minY
        } else {
            rowScreenY = panel.frame.minY
        }
        isMenuUp = true
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: panel.frame.minX + contentInset + 26, y: rowScreenY),
            in: nil
        )
        isMenuUp = false
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        (sender.representedObject as? () -> Void)?()
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        applyFilter(field.stringValue)
    }

    // MARK: NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        // Walker closes when focus moves elsewhere. isClosing guards the
        // resignKey that hide() itself triggers; isMenuUp guards the action
        // menu's nested tracking loop.
        guard panel.isVisible, !isClosing, !isMenuUp else { return }
        hide()
    }
}
