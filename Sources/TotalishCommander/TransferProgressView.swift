import AppKit
import TotalishCore

/// Rows of running and queued copy/move operations above the function-key bar. Non-modal: keep working while they run.
final class TransferProgressList: NSStackView {
    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        setHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows a row that follows `job` in `queue` until `finish(_:)` is called with it.
    func add(title: String, job: TransferQueue.Job, queue: TransferQueue) {
        let row = TransferProgressRow(title: title, job: job, queue: queue)
        addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        edgeInsets.top = 6
    }

    func finish(_ job: TransferQueue.Job) {
        guard let row = arrangedSubviews.compactMap({ $0 as? TransferProgressRow }).first(where: { $0.job === job })
        else { return }
        row.stop()
        removeArrangedSubview(row)
        row.removeFromSuperview()
        if arrangedSubviews.isEmpty { edgeInsets.top = 0 }
    }
}

final class TransferProgressRow: NSView {
    let job: TransferQueue.Job
    private let queue: TransferQueue
    /// When and at how many bytes the job last started running, for the speed. Nil while it waits.
    private var running: (since: Date, bytes: Int64)?
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let bar = RetroProgressBar()
    private let pauseButton = NSButton(title: "Pause", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var timer: Timer?

    private static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    init(title text: String, job: TransferQueue.Job, queue: TransferQueue) {
        self.job = job
        self.queue = queue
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
        for button in [pauseButton, cancelButton] {
            button.controlSize = .small
            button.font = Theme.smallFont
            button.bezelStyle = .push
            button.refusesFirstResponder = true // keep keyboard focus in the panels
            button.target = self
        }
        pauseButton.action = #selector(pauseOrResume)
        cancelButton.toolTip = "Cancel (⌘.)"
        cancelButton.action = #selector(cancel)

        for v in [title, detail, bar, pauseButton, cancelButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 12),
            detail.trailingAnchor.constraint(equalTo: pauseButton.leadingAnchor, constant: -8),
            detail.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.6),
            bar.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: pauseButton.leadingAnchor, constant: -8),
            pauseButton.trailingAnchor.constraint(equalTo: cancelButton.leadingAnchor, constant: -6),
            pauseButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            // "Pause" and "Resume" take the same room, so the bar doesn't jump.
            pauseButton.widthAnchor.constraint(equalTo: cancelButton.widthAnchor),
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
        queue.cancel(job) // the engine stops after interrupting the current file
        refresh()
    }

    @objc func pauseOrResume() {
        if job.state == .paused || job.isInterrupted { queue.resume(job) } else { queue.pause(job) }
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func refresh() {
        let s = job.progress.snapshot
        let waiting = job.state != .running || s.isPaused
        bar.fraction = s.fraction
        pauseButton.title = job.state == .paused || job.isInterrupted ? "Resume" : "Pause"
        pauseButton.isEnabled = !job.progress.isCancelled
        cancelButton.isEnabled = !job.progress.isCancelled
        if waiting { running = nil }
        if job.progress.isCancelled {
            detail.stringValue = "Cancelling …"
            return
        }
        guard s.totalBytes > 0 || waiting else {
            detail.stringValue = "Preparing …"
            return
        }
        var parts: [String] = []
        if job.state == .queued {
            parts.append("Queued")
        } else if job.state == .paused {
            parts.append("Paused")
        } else if let reason = s.interruption {
            parts.append("Interrupted, Resume continues: " + (reason.split(separator: "\n").first ?? ""))
        }
        if s.totalBytes > 0 {
            parts.append("\(Self.bytes.string(fromByteCount: s.doneBytes)) of \(Self.bytes.string(fromByteCount: s.totalBytes))")
        }
        if !waiting {
            let start = running ?? (Date(), s.doneBytes)
            running = start
            let elapsed = Date().timeIntervalSince(start.since), done = s.doneBytes - start.bytes
            if elapsed > 1, done > 0 {
                let speed = Double(done) / elapsed
                parts.append("\(Self.bytes.string(fromByteCount: Int64(speed)))/s")
                parts.append(Self.duration(Double(s.totalBytes - s.doneBytes) / speed) + " left")
            }
            if !s.currentName.isEmpty { parts.append(s.currentName) }
        }
        detail.stringValue = parts.joined(separator: " · ")
    }

    private static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Flat, bordered bar filled with the cursor's navy.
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
            Theme.cursor.setFill()
            fill.fill()
        }
        Theme.border.setStroke()
        frame.lineWidth = 1
        frame.stroke()
    }
}
