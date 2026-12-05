import AppKit
import TotalishCore

/// Rows of running copy/move operations above the function-key bar. Non-modal: keep working while they run.
final class TransferProgressList: NSStackView {
    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        setHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows a row that follows `progress` until `finish(_:)` is called with it.
    func add(title: String, progress: TransferProgress) -> TransferProgressRow {
        let row = TransferProgressRow(title: title, progress: progress)
        addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        edgeInsets.top = 6
        return row
    }

    /// ⌘.: cancels the most recently started transfer. Returns false when there is nothing to cancel.
    func cancelNewest() -> Bool {
        guard let row = arrangedSubviews.compactMap({ $0 as? TransferProgressRow }).last(where: { !$0.isCancelling })
        else { return false }
        row.cancel()
        return true
    }

    func finish(_ row: TransferProgressRow) {
        row.stop()
        removeArrangedSubview(row)
        row.removeFromSuperview()
        if arrangedSubviews.isEmpty { edgeInsets.top = 0 }
    }
}

final class TransferProgressRow: NSView {
    private let progress: TransferProgress
    private let started = Date()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let bar = RetroProgressBar()
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var timer: Timer?
    private(set) var isCancelling = false

    private static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    init(title text: String, progress: TransferProgress) {
        self.progress = progress
        super.init(frame: .zero)
        title.stringValue = text
        title.font = Theme.smallBoldFont
        title.textColor = Theme.text
        title.lineBreakMode = .byTruncatingMiddle
        detail.font = Theme.smallFont
        detail.textColor = Theme.dimText
        detail.lineBreakMode = .byTruncatingMiddle
        detail.alignment = .right
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cancelButton.controlSize = .small
        cancelButton.font = Theme.smallFont
        cancelButton.bezelStyle = .push
        cancelButton.refusesFirstResponder = true // keep keyboard focus in the panels
        cancelButton.toolTip = "Cancel (⌘.)"
        cancelButton.target = self
        cancelButton.action = #selector(cancel)

        for v in [title, detail, bar, cancelButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 12),
            detail.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -8),
            detail.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.6),
            bar.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -8),
            cancelButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            cancelButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.heightAnchor.constraint(equalToConstant: 12),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func cancel() {
        guard !isCancelling else { return }
        isCancelling = true
        cancelButton.isEnabled = false
        progress.cancel() // the engine stops after interrupting the current file
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        let s = progress.snapshot
        bar.fraction = s.fraction
        if isCancelling {
            detail.stringValue = "Cancelling …"
            return
        }
        guard s.totalBytes > 0 else {
            detail.stringValue = "Preparing …"
            return
        }
        var parts = ["\(Self.bytes.string(fromByteCount: s.doneBytes)) of \(Self.bytes.string(fromByteCount: s.totalBytes))"]
        let elapsed = Date().timeIntervalSince(started)
        if elapsed > 1, s.doneBytes > 0 {
            let speed = Double(s.doneBytes) / elapsed
            parts.append("\(Self.bytes.string(fromByteCount: Int64(speed)))/s")
            parts.append(Self.duration(Double(s.totalBytes - s.doneBytes) / speed) + " left")
        }
        if !s.currentName.isEmpty { parts.append(s.currentName) }
        detail.stringValue = parts.joined(separator: " · ")
    }

    private static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Flat, bordered bar filled with the header's navy gradient.
final class RetroProgressBar: NSView {
    var fraction: Double = 0 {
        didSet { if fraction != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        let frame = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 2, yRadius: 2)
        Theme.panelBackground.setFill()
        frame.fill()
        let width = (bounds.width - 4) * CGFloat(fraction)
        if width > 0 {
            let fill = NSBezierPath(roundedRect: NSRect(x: 2, y: 2, width: width, height: bounds.height - 4), xRadius: 1, yRadius: 1)
            NSGradient(starting: Theme.headerActiveTop, ending: Theme.headerActiveBottom)?.draw(in: fill, angle: -90)
        }
        Theme.chromeDark.setStroke()
        frame.lineWidth = 1
        frame.stroke()
    }
}
