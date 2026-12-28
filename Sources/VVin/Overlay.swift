import AppKit

// The small pill at the bottom of the screen: a mirrored live waveform while listening, a sweeping highlight while transcribing.
final class Overlay {
    private let panel: NSPanel
    private var isShown = false
    private var resultToken = 0
    private let pill = PillView(frame: NSRect(x: 0, y: 0, width: Overlay.waveWidth, height: 30))
    private let material = NSVisualEffectView()
    private static let waveWidth: CGFloat = 88

    init() {
        panel = NSPanel(contentRect: pill.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // Panels hide when their app deactivates by default, and switching desktops can count as that; the pill
        // then slid away with the old desktop and was gone once the switch finished.
        panel.hidesOnDeactivate = false
        // The system's own HUD material, as used by the volume and brightness overlays.
        material.frame = pill.frame
        material.material = .hudWindow
        material.state = .active
        material.wantsLayer = true
        material.layer!.cornerRadius = pill.frame.height / 2
        material.layer!.masksToBounds = true
        // Like the system's volume overlay, the pill stays dark in light mode too, so its text is light.
        material.appearance = NSAppearance(named: .darkAqua)
        material.addSubview(pill)
        panel.contentView = material
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, isShown else { return }
            panel.orderFrontRegardless()
        }
    }

    func show(_ mode: PillView.Mode) {
        resultToken += 1
        if mode != .result { resize(to: Self.waveWidth) }
        pill.mode = mode
        guard !isShown else { return }
        isShown = true
        // Placed on every new show, even one that starts while the last pill is still fading out, so it follows
        // him to whichever display he is working on.
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
        let area = screen.visibleFrame
        let origin = NSPoint(x: area.midX - pill.frame.width / 2, y: area.minY + 24)
        if !panel.isVisible || panel.frame.origin != origin {
            panel.alphaValue = 0
            panel.setFrameOrigin(origin)
            panel.orderFrontRegardless()
        }
        fade(to: 1, duration: 0.12)
    }

    func hide() {
        isShown = false
        fade(to: 0, duration: 0.2) { [self] in
            // A show that started during the fade-out wins.
            guard !isShown else { return }
            pill.mode = .hidden
            panel.orderOut(nil)
        }
    }

    // Grows or shrinks around the pill's centre, so it stays where it was on screen.
    private func resize(to width: CGFloat) {
        guard pill.frame.width != width else { return }
        let size = NSSize(width: width, height: pill.frame.height)
        var frame = panel.frame
        frame.origin.x = frame.midX - width / 2
        frame.size = size
        panel.setFrame(frame, display: true)
        material.frame.size = size
        pill.frame.size = size
    }

    private func fade(to alpha: CGFloat, duration: TimeInterval, then: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            panel.animator().alphaValue = alpha
        }, completionHandler: then)
    }

    func push(level rms: Float) {
        pill.push(level: rms)
    }

    // A second's note of what happened to the dictation: the icon of the app the text was pasted into, or that
    // nothing was heard. Moving between windows while talking, he can't otherwise tell where the text went.
    func showResult(icon: NSImage?, text: String, seconds: TimeInterval = 1.1) {
        show(.result)
        pill.result = (icon, text)
        resize(to: pill.resultWidth)
        let token = resultToken
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
            guard token == resultToken else { return }
            hide()
        }
    }
}

final class PillView: NSView {
    enum Mode { case hidden, listening, working, result }

    var result: (icon: NSImage?, text: String) = (nil, "") { didSet { needsDisplay = true } }

    var mode = Mode.hidden {
        didSet {
            history = Array(repeating: 0, count: history.count)
            timer?.invalidate()
            timer = nil
            if mode != .hidden {
                modeStarted = Date().timeIntervalSinceReferenceDate
                // Common modes, so the animation keeps running while a feedback box is open.
                let timer = Timer(timeInterval: 1 / 60, repeats: true) { [unowned self] _ in tick() }
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
            needsDisplay = true
        }
    }

    private static let barCount = 13

    // Newest level sits at the centre and older ones ripple outwards, so the history only needs half the bars.
    private var history = [CGFloat](repeating: 0, count: barCount / 2 + 1)
    private var shown = [CGFloat](repeating: 0, count: barCount)
    private var modeStarted: TimeInterval = 0
    private var timer: Timer?

    func push(level rms: Float) {
        let decibels = 20 * log10(max(rms, 1e-6))
        history.removeLast()
        history.insert(CGFloat(min(max((decibels + 55) / 40, 0), 1)), at: 0)
    }

    private func tick() {
        let centre = Self.barCount / 2
        let time = Date().timeIntervalSinceReferenceDate - modeStarted
        for index in 0..<Self.barCount {
            let distance = abs(index - centre)
            let target: CGFloat
            switch mode {
            case .listening:
                target = history[distance] * (1 - CGFloat(distance) * 0.07)
            case .working where NSWorkspace.shared.accessibilityDisplayShouldReduceMotion:
                target = 0.25
            case .working:
                // A soft highlight sweeping back and forth across resting bars.
                let sweep = (sin(time * 3.2) * 0.5 + 0.5) * Double(Self.barCount - 1)
                target = CGFloat(0.12 + 0.45 * exp(-pow(Double(index) - sweep, 2) / 3.5))
            case .hidden, .result:
                target = 0
            }
            shown[index] += (target - shown[index]) * (target > shown[index] ? 0.45 : 0.18)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard mode != .hidden else { return }
        if mode == .result {
            drawResult()
            return
        }
        let width: CGFloat = 2.5, gap: CGFloat = 2.5
        let total = CGFloat(Self.barCount) * width + CGFloat(Self.barCount - 1) * gap
        let bars = NSBezierPath()
        for (index, value) in shown.enumerated() {
            let height = 3 + value * (bounds.height - 11)
            let bar = NSRect(x: bounds.midX - total / 2 + CGFloat(index) * (width + gap), y: bounds.midY - height / 2, width: width, height: height)
            bars.append(NSBezierPath(roundedRect: bar, xRadius: width / 2, yRadius: width / 2))
        }
        Style.violet.withAlphaComponent(mode == .working ? 0.75 : 1).setFill()
        bars.fill()
    }

    private static let iconSide: CGFloat = 20, iconSpacing: CGFloat = 6, padding: CGFloat = 14

    private var resultText: NSAttributedString {
        NSAttributedString(string: result.text, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor])
    }

    private var resultContentWidth: CGFloat {
        (result.icon == nil ? 0 : Self.iconSide + Self.iconSpacing) + ceil(resultText.size().width)
    }

    var resultWidth: CGFloat { max(88, resultContentWidth + 2 * Self.padding) }

    private func drawResult() {
        let text = resultText
        let iconSide = Self.iconSide
        let iconWidth = result.icon == nil ? 0 : iconSide + Self.iconSpacing
        var x = bounds.midX - resultContentWidth / 2
        if let icon = result.icon {
            icon.draw(in: NSRect(x: x, y: bounds.midY - iconSide / 2, width: iconSide, height: iconSide))
            x += iconWidth
        }
        text.draw(at: NSPoint(x: x, y: bounds.midY - text.size().height / 2))
    }
}
