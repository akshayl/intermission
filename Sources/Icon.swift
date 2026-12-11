import AppKit
import SwiftUI

// SwiftUI's own State. In the macOS 27 SDK `@State` is a macro whose plugin only Xcode
// has; by this name the Command Line Tools build it with any SDK.
typealias ViewState<Value> = SwiftUI.State<Value>

// The mark: square brackets and 3 × 8 rounded eye/pause bars.
struct IntermissionMark: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        let x = rect.midX - 12 * scale
        let y = rect.midY - 12 * scale
        let left: [CGPoint] = [
            .init(x: 6, y: 2.8), .init(x: 1.8, y: 2.8),
            .init(x: 1.8, y: 21.2), .init(x: 6, y: 21.2),
            .init(x: 6, y: 18.8), .init(x: 4.2, y: 18.8),
            .init(x: 4.2, y: 5.2), .init(x: 6, y: 5.2)
        ]
        var path = Path()
        for points in [left, left.map { CGPoint(x: 24 - $0.x, y: $0.y) }] {
            path.addLines(points)
            path.closeSubpath()
        }
        for eyeX in [7.0, 14.0] {
            path.addRoundedRect(in: CGRect(x: eyeX, y: 8, width: 3, height: 8),
                                cornerSize: CGSize(width: 1.5, height: 1.5))
        }
        return path.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x, ty: y))
    }

    static func statusImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(IntermissionMark().path(in: rect).cgPath)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Intermission"
        return image
    }

    // The app icon, as chosen: on macOS's icon grid, a rounded square of
    // 824 in 1024 with room for its shadow; teal at the top left into cobalt at the bottom
    // right, a soft light at the top, pale blue brackets and white eyes, so the pause
    // reads first. Drawn in 1024 units, y up.
    static let iconTeal = NSColor(srgbRed: 0x1B/255, green: 0xA8/255, blue: 0x9E/255, alpha: 1)
    static let iconCobalt = NSColor(srgbRed: 0x1B/255, green: 0x54/255, blue: 0xBF/255, alpha: 1)
    static let iconBrackets = NSColor(srgbRed: 0xC8/255, green: 0xED/255, blue: 0xFB/255, alpha: 1)

    static func drawAppIcon(in context: CGContext, pixels: CGFloat) {
        context.saveGState()
        context.scaleBy(x: pixels / 1024, y: pixels / 1024)
        let body = CGRect(x: 100, y: 100, width: 824, height: 824)
        let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
        let space = CGColorSpaceCreateDeviceRGB()
        // The shadow under it, inside the grid's margin.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        context.addPath(shape); context.setFillColor(iconCobalt.cgColor); context.fillPath()
        context.restoreGState()
        context.saveGState()
        context.addPath(shape); context.clip()
        if let gradient = CGGradient(colorsSpace: space, colors: [iconTeal.cgColor, iconCobalt.cgColor] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: body.minX + 0.15 * body.width, y: body.maxY),
                                       end: CGPoint(x: body.minX + 0.85 * body.width, y: body.minY), options: [])
        }
        if let light = CGGradient(colorsSpace: space, colors: [NSColor.white.withAlphaComponent(0.2).cgColor, NSColor.white.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(light, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.maxY - 0.45 * body.height), options: [])
        }
        context.restoreGState()
        // A fine light edge.
        context.addPath(CGPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184, cornerHeight: 184, transform: nil))
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor); context.setLineWidth(3); context.strokePath()
        // The mark, 504 across: brackets first, then the eyes over them in white.
        let mark = CGRect(x: 260, y: 260, width: 504, height: 504)
        context.addPath(IntermissionMark().path(in: mark).cgPath)
        context.setFillColor(iconBrackets.cgColor); context.fillPath()
        let unit = mark.width / 24
        for eyeX in [7.0, 14.0] {
            context.addPath(CGPath(roundedRect: CGRect(x: mark.minX + eyeX * unit, y: mark.minY + 8 * unit, width: 3 * unit, height: 8 * unit),
                                   cornerWidth: 1.5 * unit, cornerHeight: 1.5 * unit, transform: nil))
        }
        context.setFillColor(NSColor.white.cgColor); context.fillPath()
        context.restoreGState()
    }

    static func writeIconset(at directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for factor in [1, 2] {
                let pixels = size * factor
                guard let context = CGContext(data: nil, width: pixels, height: pixels,
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                drawAppIcon(in: context, pixels: CGFloat(pixels))
                guard let cgImage = context.makeImage(),
                      let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let suffix = factor == 2 ? "@2x" : ""
                try png.write(to: directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
            }
        }
    }
}
