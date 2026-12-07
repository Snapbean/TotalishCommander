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
/// The strip is hidden while there is a single tab that is not locked.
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
    private var stripHeight: NSLayoutConstraint!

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
        stripHeight = strip.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: root.topAnchor),
            strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stripHeight,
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
        // A tab in the background is listed and refreshed too, so each has its view from the start.
        tabs.forEach { _ = $0.view }
        show(selected, focus: false)
    }

    // MARK: - Commands

    /// ⌘T: the shown tab's folder once more, with the cursor on the same file.
    func newTab() {
        open(current.directory, focus: current.cursorItem?.name, from: current)
    }

    /// Opens `url` in a new tab to the right of `origin`, sorted like it, and shows it. A local folder
    /// that can't be listed gets a message and no tab.
    func open(_ url: URL, focus: String?, from origin: PanelController) {
        let tab = PanelController(directory: origin.directory, sortOrder: origin.sortOrder)
        tab.delegate = origin.delegate
        tab.showHidden = origin.showHidden
        tab.isActive = isActive
        _ = tab.view
        guard tab.navigate(to: url, focus: focus) else { return }
        let index = (tabs.firstIndex { $0 === origin } ?? selected) + 1
        tabs.insert(tab, at: index)
        show(index, focus: false)
    }

    /// ⌘W, or the × of a tab. The last tab stays.
    func close(_ index: Int) {
        guard tabs.count > 1 else { return NSSound.beep() }
        let tab = tabs.remove(at: index)
        tab.cancelSizing()
        tab.delegate = nil // whatever it is still loading no longer matters
        if index == selected {
            select(min(index, tabs.count - 1), focus: false)
        } else {
            if index < selected { selected -= 1 }
            refresh()
            onChange?()
        }
    }

    /// Shows the tab at `index` as it was left, and picks up what changed in its folder meanwhile
    /// (local folders only, like the refresh when the window gets the keyboard back).
    func select(_ index: Int, focus: Bool) {
        show(index, focus: focus)
        if !current.directory.isRemote { current.reload(keepSizes: true) }
    }

    /// ⌃Tab / ⌃⇧Tab: the next or previous tab, around the ends.
    func step(_ delta: Int) {
        guard tabs.count > 1 else { return NSSound.beep() }
        select((selected + delta + tabs.count) % tabs.count, focus: false)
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
        strip.isHidden = tabs.count == 1 && !current.isLocked
        stripHeight.constant = strip.isHidden ? 0 : 26
    }

    private static func title(_ directory: URL) -> String {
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

/// The row of tabs above a panel, with a + at its end.
final class TabStrip: NSView {
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onAdd: (() -> Void)?
    private let stack = NSStackView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true // while hidden at height 0
        stack.orientation = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 2
        let add = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")!,
                           target: self, action: #selector(addClicked))
        add.isBordered = false
        add.contentTintColor = Theme.dimText
        add.toolTip = "New Tab (⌘T)"
        for v in [stack, add] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.heightAnchor.constraint(equalToConstant: 22),
            add.leadingAnchor.constraint(equalTo: stack.trailingAnchor, constant: 4),
            add.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            add.centerYAnchor.constraint(equalTo: stack.centerYAnchor),
            add.widthAnchor.constraint(equalToConstant: 18),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ tabs: [(title: String, path: String, locked: Bool)], selected: Int) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, tab) in tabs.enumerated() {
            let item = TabItem(title: tab.title, locked: tab.locked, selected: index == selected)
            item.toolTip = tab.path
            item.onSelect = { [weak self] in self?.onSelect?(index) }
            item.onClose = { [weak self] in self?.onClose?(index) }
            item.close.isHidden = tabs.count == 1 // the last tab stays
            stack.addArrangedSubview(item)
        }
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
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(locked ? "\(title), locked" : title)
        setAccessibilityValue(selected)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        Theme.panelBackground.setFill()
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
