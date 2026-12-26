import AppKit

/// Static geometry for the Finder icon and the fallback orb. It never schedules animation.
enum Emblem {
    static func draw(in box: NSRect, round: Bool) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let transform = NSAffineTransform()
        transform.translateX(by: box.minX, yBy: box.minY)
        transform.scaleX(by: box.width / 1000, yBy: box.height / 1000)
        transform.concat()
        let bounds = NSRect(x: 25, y: 25, width: 950, height: 950)
        let base =
            round ? NSBezierPath(ovalIn: bounds) : NSBezierPath(roundedRect: bounds, xRadius: 219, yRadius: 219)
        let colors = [NSColor.white, NSColor(srgbRed: 0.81, green: 0.89, blue: 1, alpha: 1)]
        NSGradient(colors: colors)?.draw(in: base, angle: -82)
        NSColor.white.withAlphaComponent(0.92).setStroke()
        base.lineWidth = 12
        base.stroke()
        let size = round ? 1.02 : 0.95
        for i in 0..<60 {
            let phase = Double(i) / 60 * 2 * Double.pi
            let path = NSBezierPath()
            for j in 0...140 {
                let theta = Double(j) / 140 * 2 * Double.pi
                let x = cos(theta)
                let y = sin(theta)
                let r =
                    (271 + 43 * cos(3 * theta + 0.81) + 78 * sin(phase + 2 * theta) + 26 * cos(phase - theta))
                    * size
                let p = NSPoint(x: 500 + x * r, y: 500 + y * r + 29 * sin(phase + theta * 3))
                if j == 0 { path.move(to: p) } else { path.line(to: p) }
            }
            path.close()
            let hue = 0.62 + 0.119 * cos(phase + 0.2)
            NSColor(calibratedHue: hue, saturation: 0.91, brightness: 0.98, alpha: 0.4).setStroke()
            path.lineWidth = round ? 10 : 7
            path.stroke()
        }
    }
}
