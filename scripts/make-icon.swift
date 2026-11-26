import AppKit
import Foundation

// Render the same charcoal tile and DR monogram used in the sidebar at each icon resolution.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let side = CGFloat(pixels)
        let tile = NSRect(x: side * 0.06, y: side * 0.06, width: side * 0.88, height: side * 0.88)
        let path = NSBezierPath(roundedRect: tile, xRadius: side * 0.19, yRadius: side * 0.19)
        NSColor(white: 0.12, alpha: 1).setFill()
        path.fill()
        NSColor(white: 0.33, alpha: 1).setStroke()
        path.lineWidth = max(0.65, side * 0.006)
        path.stroke()
        let text = NSAttributedString(string: "DR", attributes: [
            .font: NSFont.systemFont(ofSize: side * 0.45, weight: .bold),
            .kern: -side * 0.035,
            .foregroundColor: NSColor(white: 0.94, alpha: 1)
        ])
        text.draw(at: NSPoint(x: (side - text.size().width) / 2, y: (side - text.size().height) / 2))
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        try rep.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
