import AppKit

// One accent and one mark (a mirrored waveform), shared by the app icon, the menu bar, the menu and the pill.
enum Style {
    static let violet = NSColor(srgbRed: 0.78, green: 0.52, blue: 1.0, alpha: 1)
    static let lavender = NSColor(srgbRed: 0.93, green: 0.88, blue: 1.0, alpha: 1)
    static let deepBottom = NSColor(srgbRed: 0.11, green: 0.05, blue: 0.22, alpha: 1)
    static let hairline = NSColor(white: 1, alpha: 0.14)

    static let markHeights: [CGFloat] = [0.35, 0.65, 1, 0.65, 0.35]

    // Bars centred in rect; heights are fractions of the rect's height.
    static func barsPath(in rect: NSRect, heights: [CGFloat], barWidth: CGFloat, gap: CGFloat) -> NSBezierPath {
        let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
        let path = NSBezierPath()
        for (index, fraction) in heights.enumerated() {
            let height = max(barWidth, fraction * rect.height)
            let bar = NSRect(x: rect.midX - total / 2 + CGFloat(index) * (barWidth + gap), y: rect.midY - height / 2, width: barWidth, height: height)
            path.append(NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2))
        }
        return path
    }

    // The app icon's artwork at any size: purple squircle and the mark.
    static func drawIcon(in rect: NSRect) {
        let radius = rect.width * 0.225
        let squircle = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSGradient(starting: NSColor(srgbRed: 0.42, green: 0.22, blue: 0.78, alpha: 1), ending: deepBottom)!.draw(in: squircle, angle: -90)
        hairline.setStroke()
        squircle.lineWidth = max(1, rect.width / 200)
        squircle.stroke()
        let bars = barsPath(in: rect.insetBy(dx: rect.width * 0.2, dy: rect.height * 0.27), heights: [0.3, 0.55, 0.8, 1, 0.8, 0.55, 0.3], barWidth: rect.width * 0.06, gap: rect.width * 0.035)
        NSGradient(starting: lavender, ending: violet)!.draw(in: bars, angle: -90)
    }

    static func icon(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            drawIcon(in: rect)
            return true
        }
    }
}
