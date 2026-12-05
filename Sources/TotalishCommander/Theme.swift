import AppKit

/// Total Commander-inspired palette: warm grey chrome, paper-white panels, navy cursor, red marked files.
@MainActor
enum Theme {
    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static let chrome = rgb(0xD6D2C8)
    static let chromeDark = rgb(0xA9A499)
    static let panelBackground = rgb(0xFBFAF6)
    static let text = rgb(0x1E1E1E)
    static let dimText = rgb(0x6B675E)
    static let marked = rgb(0xD0202A)
    static let cursor = rgb(0x1F3E8C)
    static let cursorText = NSColor.white
    static let cursorMarkedText = rgb(0xFFB3B3)
    static let headerActiveTop = rgb(0x3A5DB8)
    static let headerActiveBottom = rgb(0x1F3E8C)
    static let headerInactive = rgb(0xBDB8AD)
    static let keyLabel = rgb(0x1F3E8C)

    static let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    static let boldFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .semibold)
    static let smallFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let smallBoldFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
}
