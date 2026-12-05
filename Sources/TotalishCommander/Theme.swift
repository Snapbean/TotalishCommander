import AppKit

/// Total Commander-inspired palette, drawn flat: warm paper chrome, white panels, navy cursor, red marked files.
@MainActor
enum Theme {
    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static let chrome = rgb(0xEDEAE3)
    static let border = rgb(0xD3CEC3)
    static let panelBackground = rgb(0xFDFCFA)
    static let text = rgb(0x24231F)
    static let dimText = rgb(0x8B867B)
    static let marked = rgb(0xCB2431)
    static let cursor = rgb(0x24439A)
    static let cursorInactive = rgb(0xE3E6F0)
    static let cursorText = NSColor.white
    static let cursorMarkedText = rgb(0xFFB3B3)
    static let headerInactive = rgb(0xE4E0D7)
    static let keyPressed = rgb(0xE4E0D7)
    static let keyLabel = rgb(0x24439A)

    static let cornerRadius: CGFloat = 6

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let boldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    static let smallFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let smallBoldFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
    static let columnHeaderFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
}
