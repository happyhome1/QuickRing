import AppKit

@main
struct IconGenerator {
    static func main() throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1])
        for nominal in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let w = nominal * scale
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: w, bitsPerSample: 8,
                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                    bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                let size = CGFloat(w)
                Emblem.draw(
                    in: NSRect(x: size * 0.075, y: size * 0.075, width: size * 0.85, height: size * 0.85),
                    round: false)
                NSGraphicsContext.restoreGraphicsState()
                let name = "icon_\(nominal)x\(nominal)" + (scale == 2 ? "@2x" : "") + ".png"
                try rep.representation(using: .png, properties: [:])!.write(to: base.appendingPathComponent(name))
            }
        }
    }
}
