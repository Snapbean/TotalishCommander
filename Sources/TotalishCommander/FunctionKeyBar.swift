import AppKit

/// The classic bottom row of function-key buttons. Each button shows its key in navy and sends its action.
final class FunctionKeyBar: NSView {
    init(items: [(key: String, title: String, action: Selector)]) {
        super.init(frame: .zero)
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        for item in items {
            stack.addArrangedSubview(FunctionKeyButton(key: item.key, title: item.title, action: item.action))
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

private final class FunctionKeyButton: NSButton {
    init(key: String, title: String, action: Selector) {
        super.init(frame: .zero)
        self.action = action
        self.target = nil // responder chain
        isBordered = false
        refusesFirstResponder = true // keep keyboard focus in the panels
        let text = NSMutableAttributedString(
            string: key + " ", attributes: [.font: Theme.smallBoldFont, .foregroundColor: Theme.keyLabel])
        text.append(NSAttributedString(string: title, attributes: [.font: Theme.smallFont, .foregroundColor: Theme.text]))
        attributedTitle = text
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        // Raised, slightly bevelled key cap.
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        let pressed = isHighlighted
        NSGradient(starting: Theme.rgb(pressed ? 0xC9C4B9 : 0xF4F2EC),
                   ending: Theme.rgb(pressed ? 0xDAD6CC : 0xDCD8CE))?.draw(in: path, angle: -90)
        Theme.chromeDark.setStroke()
        path.lineWidth = 1
        path.stroke()
        super.draw(dirtyRect)
    }
}
