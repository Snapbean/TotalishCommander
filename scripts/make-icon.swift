// Draws the app icon and writes Resources/AppIcon.icns. Run from the repository root:
//   swift scripts/make-icon.swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Draws the icon on a 1024-point canvas with the origin at the top left.
func draw(in ctx: CGContext) {
    let navy = color(0x24439A), paper = color(0xFDFCFA), line = color(0xC9C4B8)

    // Tile: the macOS icon shape, 824 points inside the 1024 canvas, with a soft shadow.
    let tile = rounded(CGRect(x: 100, y: 100, width: 824, height: 824), 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, alpha: 0.3))
    ctx.addPath(tile)
    ctx.setFillColor(navy)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [color(0x4466D6), color(0x1B3482)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])
    ctx.restoreGState()

    // Two panels: the left one active (navy header, cursor row), the right one with a marked file.
    for (index, x) in [CGFloat(172), 524].enumerated() {
        let active = index == 0
        let panel = CGRect(x: x, y: 232, width: 328, height: 560)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: color(0x000000, alpha: 0.25))
        ctx.addPath(rounded(panel, 40))
        ctx.setFillColor(paper)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(rounded(panel, 40))
        ctx.clip()
        ctx.setFillColor(active ? navy : color(0xE4E0D7))
        ctx.fill(CGRect(x: panel.minX, y: panel.minY, width: panel.width, height: 84))

        let widths: [CGFloat] = active ? [150, 200, 120, 180, 96, 160] : [190, 110, 170, 140, 210, 90]
        for (row, width) in widths.enumerated() {
            let y = panel.minY + 84 + 38 + CGFloat(row) * 72
            var fill = line
            if active && row == 1 {
                ctx.setFillColor(navy)
                ctx.addPath(rounded(CGRect(x: panel.minX + 18, y: y - 20, width: panel.width - 36, height: 68), 16))
                ctx.fillPath()
                fill = paper
            } else if !active && row == 2 {
                fill = color(0xCB2431)
            }
            ctx.setFillColor(fill)
            ctx.addPath(rounded(CGRect(x: panel.minX + 44, y: y, width: width, height: 28), 14))
            ctx.fillPath()
        }
        ctx.restoreGState()
    }
}

func png(pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: scale, y: -scale)
    draw(in: ctx)
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: iconset) }
for points in [16, 32, 128, 256, 512] {
    try png(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

try fm.createDirectory(atPath: "Resources", withIntermediateDirectories: true)
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(1) }
print("Wrote Resources/AppIcon.icns")
