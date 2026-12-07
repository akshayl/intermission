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
                context.scaleBy(x: CGFloat(pixels) / 24, y: CGFloat(pixels) / 24)
                context.addPath(CGPath(roundedRect: CGRect(x: 0.4, y: 0.4, width: 23.2, height: 23.2),
                                       cornerWidth: 5.5, cornerHeight: 5.5, transform: nil))
                context.setFillColor(NSColor(srgbRed: 32/255, green: 53/255, blue: 44/255, alpha: 1).cgColor)
                context.fillPath()
                context.addPath(IntermissionMark().path(in: CGRect(x: 5, y: 5, width: 14, height: 14)).cgPath)
                context.setFillColor(NSColor(srgbRed: 210/255, green: 236/255, blue: 158/255, alpha: 1).cgColor)
                context.fillPath()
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
