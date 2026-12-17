import AppKit
import TotalishCore

// MARK: - Tabs (⌘T, ⌘W, ⌃Tab / ⌃⇧Tab, ⌘L)

extension MainWindowController {
    private static let tabKeys = (left: "leftTabs", right: "rightTabs")
    /// What a version without tabs stored for each panel; read once, to become that panel's first tab.
    private static let oldKeys = (left: ("leftPath", "leftSort"), right: ("rightPath", "rightSort"))

    /// The tabs a side had when the app last quit, or `fallback` as its one tab.
    static func restoredTabs(left: Bool, fallback: URL) -> SavedTabs {
        let defaults = UserDefaults.standard
        let old = left ? oldKeys.left : oldKeys.right
        return SavedTabs(storageValue: defaults.string(forKey: left ? tabKeys.left : tabKeys.right),
                         legacyPath: defaults.string(forKey: old.0), legacySort: defaults.string(forKey: old.1),
                         fallback: fallback.path, exists: FileManager.default.fileExists(atPath:))
    }

    /// Remembers both sides' tabs for the next launch. A side without a local tab keeps what was stored.
    func saveTabs() {
        if let tabs = leftSide.saved { UserDefaults.standard.set(tabs.storageValue, forKey: Self.tabKeys.left) }
        if let tabs = rightSide.saved { UserDefaults.standard.set(tabs.storageValue, forKey: Self.tabKeys.right) }
    }

    func side(of panel: PanelController) -> PanelSide {
        leftSide.tabs.contains { $0 === panel } ? leftSide : rightSide
    }

    /// The tabs a file operation starts in. Its marks and its cursor belong to them, whichever tabs are
    /// shown when it ends.
    struct Origin {
        weak var active: PanelController?
        weak var other: PanelController?
    }

    var origin: Origin { Origin(active: active, other: inactive) }

    @objc func newTab(_ sender: Any?) { activeSide.newTab() }
    @objc func closeTab(_ sender: Any?) { activeSide.close(activeSide.selected) }
    @objc func nextTab(_ sender: Any?) { activeSide.step(1) }
    @objc func previousTab(_ sender: Any?) { activeSide.step(-1) }
    @objc func toggleTabLock(_ sender: Any?) { activeSide.toggleLock() }

    /// A locked tab was asked to go to `url`: that opens in a new tab beside it.
    func panelRequestsNewTab(_ panel: PanelController, at url: URL, focus: String?) {
        side(of: panel).open(url, focus: focus, from: panel)
    }
}

/// One side of the commander: its tabs, each a `PanelController` of its own with its folder, cursor, marks,
/// sort order, filter and folder sizes, and the strip to pick one from. One tab is shown at a time.
final class PanelSide: NSViewController {
    private(set) var tabs: [PanelController]
    private(set) var selected: Int
    var current: PanelController { tabs[selected] }
    /// The tabs, the shown one or a lock changed.
    var onChange: (() -> Void)?
    var isActive = false {
        didSet { tabs.forEach { $0.isActive = isActive } }
    }

    private let strip = TabStrip()
    private let content = NSView()
    /// The folders that are being listed for a new tab.
    private var opening: Set<URL> = []

    init(_ saved: SavedTabs) {
        tabs = saved.tabs.map { tab in
            let panel = PanelController(directory: URL(fileURLWithPath: tab.path), sortOrder: tab.sortOrder)
            panel.isLocked = tab.locked
            return panel
        }
        selected = saved.active
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// What to remember of the tabs for the next launch; nil when none of them is local.
    var saved: SavedTabs? {
        SavedTabs(open: tabs.map { ($0.directory, $0.sortOrder, $0.isLocked) }, active: selected)
    }

    override func loadView() {
        let root = NSView()
        for v in [strip, content] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: root.topAnchor),
            strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            strip.heightAnchor.constraint(equalToConstant: 26),
            content.topAnchor.constraint(equalTo: strip.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        // A click in the strip also brings the keyboard to this side.
        strip.onSelect = { [weak self] in self?.select($0, focus: true) }
        strip.onClose = { [weak self] in self?.close($0) }
        strip.onAdd = { [weak self] in
            self?.newTab()
            self?.focus()
        }
        view = root
        // Background tabs restored at launch load their views lazily when first selected.
        show(selected, focus: false)
    }

    // MARK: - Commands

    /// ⌘T: the shown tab's folder once more, with the cursor on the same file.
    func newTab(then: ((PanelController) -> Void)? = nil) {
        open(current.directory, focus: current.cursorItem?.name, from: current, then: then)
    }

    /// Opens `url` in a new tab to the right of `origin`, sorted like it, and shows it. The tab appears
    /// once the folder is listed (at once for a local one; a remote one or an archive takes a moment);
    /// a folder that can't be listed gets a message and no tab. `then` gets the tab when it is there.
    func open(_ url: URL, focus: String?, from origin: PanelController, then: ((PanelController) -> Void)? = nil) {
        // Asked again while the folder is still being listed (Return pressed twice): one tab, not two.
        guard opening.insert(url).inserted else { return }
        let shown = current
        let tab = PanelController(directory: origin.directory, sortOrder: origin.sortOrder)
        let delegate = origin.delegate
        tab.delegate = delegate
        tab.showHidden = origin.showHidden
        _ = tab.view
        let activity = delegate?.beginActivity("Opening \(url.displayPath) in a new tab …")
        // The tab is kept alive by this closure until its listing has arrived or failed.
        tab.onFirstListing = { [weak self, weak origin, weak shown] arrived in
            if let activity { delegate?.endActivity(activity) }
            guard let self else { return }
            opening.remove(url)
            guard arrived else { return }
            let index = TabRules.indexForNewTab(origin: tabs.firstIndex { $0 === origin }, selected: selected)
            let movedOn = current !== shown // the user picked another tab meanwhile: that one stays shown
            tab.isActive = isActive
            tabs.insert(tab, at: index)
            if movedOn {
                if index <= selected { selected += 1 }
                refresh()
                onChange?()
            } else {
                show(index, focus: false)
            }
            then?(tab)
        }
        tab.navigate(to: url, focus: focus)
    }

    /// ⌘W, or the × of a tab. The last tab stays.
    func close(_ index: Int) {
        guard tabs.count > 1 else { return NSSound.beep() }
        let tab = tabs.remove(at: index)
        tab.cancelSizing()
        tab.delegate = nil // whatever it is still loading no longer matters
        let stays = TabRules.selection(afterClosing: index, selected: selected, remaining: tabs.count)
        if index == selected {
            select(stays, focus: false)
        } else {
            selected = stays
            refresh()
            onChange?()
        }
    }

    /// Shows the tab at `index` as it was left, and picks up what changed in its folder meanwhile, like
    /// the refresh when the window gets the keyboard back. Not on a remote machine or inside an archive,
    /// where a listing costs a connection or reading the archive through, and not while folder sizes are
    /// being calculated, which a new listing would start over. A tab restored at launch is listed here.
    func select(_ index: Int, focus: Bool) {
        show(index, focus: focus)
        if !current.isListed || !(current.directory.needsLocalCopy || current.isSizing) {
            current.reload(keepSizes: true)
        }
    }

    /// ⌃Tab / ⌃⇧Tab: the next or previous tab, around the ends.
    func step(_ delta: Int) {
        guard tabs.count > 1 else { return NSSound.beep() }
        select(TabRules.step(from: selected, by: delta, count: tabs.count), focus: false)
    }

    func toggleLock() {
        current.isLocked.toggle()
        refresh()
        onChange?()
    }

    /// Brings the strip up to date with the tabs' folders and locks.
    func refresh() {
        strip.show(tabs.map { (Self.title($0.directory), $0.directory.displayPath, $0.isLocked) },
                   selected: selected)
    }

    private static func title(_ directory: URL) -> String {
        if directory.isSearch { return "Found in \(title(directory.searchRoot))" }
        let name = directory.lastPathComponent.isEmpty ? "/" : directory.lastPathComponent
        return directory.isRemote ? "\(directory.host ?? ""):\(name)" : name
    }

    /// Puts the tab at `index` in place of the one shown. The keyboard follows when this side has it, or with `focus`.
    private func show(_ index: Int, focus: Bool) {
        let hadKeyboard = (view.window?.firstResponder as? NSView)?.isDescendant(of: view) ?? false
        content.subviews.forEach { $0.removeFromSuperview() }
        selected = index
        current.view.frame = content.bounds
        current.view.autoresizingMask = [.width, .height]
        content.addSubview(current.view)
        if focus || hadKeyboard || isActive { self.focus() }
        refresh()
        onChange?()
    }

    private func focus() {
        view.window?.makeFirstResponder(current.table)
    }
}

/// The row of tabs above a panel, with a + at its end. The tabs share the width equally; when there are
/// too many to stay readable they keep a minimum width and the row scrolls, the shown tab kept in view.
final class TabStrip: NSView {
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onAdd: (() -> Void)?
    private let stack = NSStackView()
    private let scroll = NSScrollView()
    static let minimumTabWidth: CGFloat = 96
    static let preferredTabWidth: CGFloat = 180

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        // The tabs keep their preferred width while they fit, shrink together when they don't, and
        // scroll once their minimum widths need more than the strip has.
        let fit = stack.widthAnchor.constraint(lessThanOrEqualTo: scroll.contentView.widthAnchor)
        fit.priority = NSLayoutConstraint.Priority(40) // above the preferred width, too weak to widen the panel
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentView.bottomAnchor),
            fit,
        ])
        let add = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")!,
                           target: self, action: #selector(addClicked))
        add.isBordered = false
        add.contentTintColor = Theme.dimText
        add.toolTip = "New Tab (⌘T)"
        for v in [scroll, add] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            // The tabs stand on the panel, clear of its rounded corner.
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 22),
            add.leadingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 4),
            add.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            add.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            add.widthAnchor.constraint(equalToConstant: 18),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    private struct TabState: Equatable {
        let title: String
        let path: String
        let locked: Bool
    }
    private var renderedTabs: [TabState] = []
    private var renderedSelected = -1

    func show(_ tabs: [(title: String, path: String, locked: Bool)], selected: Int) {
        let next = tabs.map { TabState(title: $0.title, path: $0.path, locked: $0.locked) }
        if next == renderedTabs, selected == renderedSelected { return }
        renderedTabs = next
        renderedSelected = selected
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, tab) in tabs.enumerated() {
            let item = TabItem(title: tab.title, locked: tab.locked, selected: index == selected)
            item.toolTip = tab.path
            item.onSelect = { [weak self] in self?.onSelect?(index) }
            item.onClose = { [weak self] in self?.onClose?(index) }
            item.close.isHidden = tabs.count == 1 // the last tab stays
            item.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumTabWidth).isActive = true
            let preferred = item.widthAnchor.constraint(equalToConstant: Self.preferredTabWidth)
            preferred.priority = NSLayoutConstraint.Priority(30)
            preferred.isActive = true
            stack.addArrangedSubview(item)
        }
        layoutSubtreeIfNeeded()
        let shown = stack.arrangedSubviews[selected]
        shown.scrollToVisible(shown.bounds)
    }

    @objc private func addClicked() { onAdd?() }
}

/// One tab in the strip: a lock when it is locked, the folder's name, and a × to close it.
/// The shown tab is drawn like the panel below it.
final class TabItem: NSView {
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    private let isSelected: Bool
    let close: NSButton

    init(title: String, locked: Bool, selected: Bool) {
        isSelected = selected
        close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")!,
                         target: nil, action: #selector(closeClicked))
        super.init(frame: .zero)
        close.target = self
        close.isBordered = false
        close.imageScaling = .scaleProportionallyDown
        close.contentTintColor = Theme.dimText
        close.toolTip = "Close Tab (⌘W)"
        close.setAccessibilityLabel("Close tab \(title)")
        let label = NSTextField(labelWithString: title)
        label.font = selected ? Theme.smallBoldFont : Theme.smallFont
        label.textColor = selected ? Theme.text : Theme.dimText
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let lock = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Locked")!)
        lock.contentTintColor = Theme.dimText
        lock.isHidden = !locked
        for v in [lock, label, close] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            lock.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            lock.centerYAnchor.constraint(equalTo: centerYAnchor),
            lock.widthAnchor.constraint(equalToConstant: locked ? 11 : 0),
            lock.heightAnchor.constraint(equalToConstant: 11),
            label.leadingAnchor.constraint(equalTo: lock.trailingAnchor, constant: locked ? 4 : 0),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 4),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 10),
            close.heightAnchor.constraint(equalToConstant: 10),
        ])
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(locked ? "\(title), locked" : title)
        setAccessibilityValue(selected)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        // Rounded at the top only: the lower corners lie below the bounds and are clipped away.
        var frame = bounds.insetBy(dx: 0.5, dy: 0.5)
        frame.origin.y -= 6
        frame.size.height += 6
        let shape = NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5)
        (isSelected ? Theme.panelBackground : Theme.headerInactive).setFill()
        shape.fill()
        Theme.border.setStroke()
        shape.stroke()
    }

    /// A click anywhere but on the × picks the tab.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === close ? hit : self
    }

    override func mouseDown(with event: NSEvent) { onSelect?() }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    @objc private func closeClicked() { onClose?() }
}
