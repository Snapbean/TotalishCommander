import AppKit

/// Total Commander-inspired palette, drawn flat: warm paper chrome, white panels, navy cursor, red marked files.
/// Every colour has a light and a dark variant and follows the system appearance.
@MainActor
enum Theme {
    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static func rgb(light: UInt32, dark: UInt32) -> NSColor {
        let (lightColor, darkColor) = (rgb(light), rgb(dark))
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor
        }
    }

    static let chrome = rgb(light: 0xEDEAE3, dark: 0x1B1A18)
    static let border = rgb(light: 0xD3CEC3, dark: 0x3B3935)
    static let panelBackground = rgb(light: 0xFDFCFA, dark: 0x252421)
    static let text = rgb(light: 0x24231F, dark: 0xE6E2D9)
    static let dimText = rgb(light: 0x8B867B, dark: 0x8F8A7F)
    static let marked = rgb(light: 0xCB2431, dark: 0xFF6B6B)
    static let cursor = rgb(light: 0x24439A, dark: 0x3557C4)
    static let cursorInactive = rgb(light: 0xE3E6F0, dark: 0x343843)
    static let cursorText = NSColor.white
    static let cursorMarkedText = rgb(0xFFB3B3)
    static let headerInactive = rgb(light: 0xE4E0D7, dark: 0x302E2B)
    static let keyPressed = rgb(light: 0xE4E0D7, dark: 0x34322E)
    static let keyLabel = rgb(light: 0x24439A, dark: 0x8FA8F5)

    static let cornerRadius: CGFloat = 6

    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let boldFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    static let smallFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    static let smallBoldFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
    static let columnHeaderFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
}
