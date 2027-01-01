import AppKit

// The small pill at the bottom of the screen: a mirrored live waveform while listening, a sweeping highlight while transcribing.
final class Overlay {
    private var panel = Overlay.makePanel()
    private var isShown = false
    private var resultToken = 0
    private var follower: Timer?
    private var wasVisible = true
    private let pill = PillView(frame: NSRect(x: 0, y: 0, width: Overlay.waveWidth, height: 30))
    private let material = NSVisualEffectView()
    private static let waveWidth: CGFloat = 88

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: waveWidth, height: 30), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // Panels hide when their app deactivates by default, and switching desktops can count as that; the pill
        // then slid away with the old desktop and was gone once the switch finished.
        panel.hidesOnDeactivate = false
        return panel
    }

    init() {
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
            if !panel.isOnActiveSpace { renewPanel() }
            panel.orderFrontRegardless()
        }
    }

    // macOS can tie a window meant for every desktop to just one, and ordering it front doesn't undo that: after his
    // external monitor was unplugged the pill only showed on the first desktop (2027-01-01). A new window is on all
    // of them again, so the pill gets one each time it appears and whenever it goes missing.
    private func renewPanel() {
        let old = panel
        panel = Self.makePanel()
        panel.setFrame(old.frame, display: false)
        panel.alphaValue = isShown ? 1 : 0
        panel.ignoresMouseEvents = old.ignoresMouseEvents
        old.orderOut(nil)
        panel.contentView = material
    }

    func show(_ mode: PillView.Mode) {
        guard mode != .hidden else { return hide() }
        resultToken += 1
        if mode != .result { resize(to: Self.waveWidth) }
        pill.mode = mode
        panel.ignoresMouseEvents = true
        if !isShown, !panel.isVisible { renewPanel() }
        place()
        guard !isShown else { return }
        isShown = true
        fade(to: 1, duration: 0.12)
        follow()
    }

    private func place() {
        let area = Self.screenInUse().visibleFrame
        let origin = NSPoint(x: area.midX - panel.frame.width / 2, y: area.minY + 24)
        // macOS rounds the position to whole points, so an exact comparison would keep moving it.
        guard !panel.isVisible || abs(panel.frame.minX - origin.x) > 1 || abs(panel.frame.minY - origin.y) > 1 else { return }
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
    }

    // Switching to a window on the other display while talking left the pill behind on the first one (his report,
    // 2026-12-30). Moving between two windows of one app sends no notification, so this looks twice a second,
    // only while the pill is up. It also puts the pill back if macOS dropped it from the screen, and logs that.
    private func follow() {
        wasVisible = true
        follower?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [unowned self] _ in
            place()
            let visible = panel.occlusionState.contains(.visible) && panel.isOnActiveSpace
            if !visible {
                // Once per disappearance unless it's on the wrong desktop: a pill that is merely covered would flicker.
                if wasVisible || !panel.isOnActiveSpace { renewPanel() }
                panel.orderFrontRegardless()
            }
            guard visible != wasVisible else { return }
            wasVisible = visible
            EventLog.write("pill \(visible ? "visible again" : "NOT visible") on \(panel.screen?.localizedName ?? "no display"), displays connected: \(NSScreen.screens.count)")
        }
        RunLoop.main.add(timer, forMode: .common)
        follower = timer
    }

    // The display with the window he is typing in. The mouse is often left on the other one, and going by it
    // put the pill where he wasn't looking; it only decides when the app in front has no window.
    private static func screenInUse() -> NSScreen {
        let screens = NSScreen.screens
        if let app = NSWorkspace.shared.frontmostApplication,
           let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
           let window = windows.first(where: { $0[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier && $0[kCGWindowLayer as String] as? Int == 0 }),
           let bounds = window[kCGWindowBounds as String], var frame = CGRect(dictionaryRepresentation: bounds as! CFDictionary) {
            // Window bounds count down from the top of the first display, screens count up from its bottom.
            frame.origin.y = screens[0].frame.maxY - frame.maxY
            func overlap(_ screen: NSScreen) -> CGFloat {
                let shared = screen.frame.intersection(frame)
                return shared.isNull ? 0 : shared.width * shared.height
            }
            if let screen = screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 { return screen }
        }
        return screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main!
    }

    private func hide() {
        resultToken += 1
        isShown = false
        panel.ignoresMouseEvents = true
        follower?.invalidate()
        follower = nil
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
    // `next` says what to show once the note has been up long enough. With `onClick` the pill can be clicked, and it
    // stays while the mouse is over it, up to ten seconds in case the mouse was just left there.
    func showResult(icon: NSImage?, text: String, seconds: TimeInterval, onClick: (() -> Void)?, next: @escaping () -> PillView.Mode) {
        show(.result)
        pill.result = (icon, text)
        pill.onClick = onClick
        panel.ignoresMouseEvents = onClick == nil
        resize(to: pill.resultWidth)
        expire(resultToken, after: seconds, latest: Date(timeIntervalSinceNow: 10), next: next)
    }

    private func expire(_ token: Int, after seconds: TimeInterval, latest: Date, next: @escaping () -> PillView.Mode) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
            guard token == resultToken else { return }
            if pill.onClick != nil, Date() < latest, panel.frame.contains(NSEvent.mouseLocation) {
                return expire(token, after: 0.5, latest: latest, next: next)
            }
            show(next())
        }
    }
}

final class PillView: NSView {
    enum Mode { case hidden, listening, working, result }

    var result: (icon: NSImage?, text: String) = (nil, "") { didSet { needsDisplay = true } }

    var onClick: (() -> Void)? { didSet { needsDisplay = true } }

    // VVin is never the app in front, and without this the first click would only bring it there.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if mode == .result { onClick?() }
    }

    var mode = Mode.hidden {
        didSet {
            if mode != .result { onClick = nil }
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

    // Marks a pill that opens Feedback when clicked; the same symbol as Feedback… in the menu.
    private static let feedbackSymbol = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "Feedback")!
        .withSymbolConfiguration(.init(pointSize: 12, weight: .medium).applying(.init(paletteColors: [.secondaryLabelColor])))!
    private static let feedbackSpacing: CGFloat = 10

    private var resultContentWidth: CGFloat {
        (result.icon == nil ? 0 : Self.iconSide + Self.iconSpacing) + ceil(resultText.size().width)
            + (onClick == nil ? 0 : Self.feedbackSpacing + Self.feedbackSymbol.size.width)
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
        if onClick != nil {
            let symbol = Self.feedbackSymbol
            x += ceil(text.size().width) + Self.feedbackSpacing
            symbol.draw(in: NSRect(x: x, y: bounds.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
        }
    }
}
