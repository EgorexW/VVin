import AppKit
import AVFoundation
import ServiceManagement

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum State { case idle, recording, transcribing }

    private static let holdThreshold: TimeInterval = 0.5

    private var state = State.idle { didSet { updateIcon() } }
    private var pressStartedAt: Date?
    private var recordingStartedAt = Date()
    private var recordingTargetApp: String?
    private var lastDictation: Dictation?
    private var issue: String? { didSet { updateIcon() } }
    private var modelReady = false
    // Set when a quit arrives mid-dictation; the quit goes ahead once the text is pasted.
    private var quitWaiting = false
    // Bumped by every cancel, so a transcription finishing after ⌘Esc knows not to paste.
    private var dictationID = 0

    // Loaded model plus a dictation sits around 900 MB; well past that means something is leaking.
    private static let memoryWarningMB = 1_500.0
    // Dictations take 1–2 s on this Mac whatever their length.
    private static let slowTranscriptionSeconds = 5.0

    private let recorder = Recorder()
    private let quieter = Quieter()
    private let overlay = Overlay()
    private let hotkeys = Hotkeys()
    // The model loads and every transcription runs on this one queue, so a dictation started
    // while the model is still loading simply waits for it.
    private let transcriptionQueue = DispatchQueue(label: "vvin.transcription", qos: .userInitiated)
    private var transcriber: Transcriber!

    private var statusItem: NSStatusItem!
    private let header = MenuHeader()
    private let accessibilityItem = NSMenuItem(title: "Allow Accessibility Access…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
    private let microphoneItem = NSMenuItem(title: "Allow Microphone Access…", action: #selector(openMicrophoneSettings), keyEquivalent: "")
    private let dismissItem = NSMenuItem(title: "Dismiss Warning", action: #selector(dismissIssue), keyEquivalent: "")
    private let historyItem = NSMenuItem(title: "History…", action: #selector(showHistory), keyEquivalent: "")
    private let pasteLastItem = NSMenuItem(title: "Paste Last Dictation", action: #selector(pasteLastFromMenu), keyEquivalent: "v")
    private let modeItems: [(Quieter.Mode, NSMenuItem)] = [
        (.pause, NSMenuItem(title: "Pause Media", action: #selector(chooseMode), keyEquivalent: "")),
        (.mute, NSMenuItem(title: "Mute Sound", action: #selector(chooseMode), keyEquivalent: "")),
        (.nothing, NSMenuItem(title: "Do Nothing", action: #selector(chooseMode), keyEquivalent: "")),
    ]
    private let keepPlayingItem = NSMenuItem(title: "Keep Playing", action: nil, keyEquivalent: "")
    // Shows the F5 shortcut in the menu so the key can be discovered; clicking it works like a tap of the key.
    private let dictateItem = NSMenuItem(title: "Start Dictation", action: #selector(dictateFromMenu), keyEquivalent: String(Character(UnicodeScalar(NSF5FunctionKey)!)))
    private let cancelItem = NSMenuItem(title: "Cancel Dictation", action: #selector(cancelFromMenu), keyEquivalent: "\u{1b}")
    private let rightItem = NSMenuItem(title: "Last Dictation Felt Right…", action: #selector(feedbackRight), keyEquivalent: "")
    private let wrongItem = NSMenuItem(title: "Last Dictation Felt Wrong…", action: #selector(feedbackWrong), keyEquivalent: "")
    private let generalItem = NSMenuItem(title: "General Feedback…", action: #selector(feedbackGeneral), keyEquivalent: "")


    private var microphoneAllowed: Bool { AVCaptureDevice.authorizationStatus(for: .audio) != .denied && AVCaptureDevice.authorizationStatus(for: .audio) != .restricted }

    // What needs the user's attention, most blocking first.
    private var attention: String? {
        if !AXIsProcessTrusted() { return "Needs Accessibility access" }
        if !microphoneAllowed { return "Needs microphone access" }
        return issue
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        transcriptionQueue.async {
            self.transcriber = Transcriber(modelPath: Paths.model, vadModelPath: Paths.vadModel)
            DispatchQueue.main.async { self.modelReady = true }
        }
        buildStatusItem()
        openAtLogin()
        MicKey.remapToF5()
        AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.updateIcon() } }

        recorder.onLevel = { [unowned self] in overlay.push(level: $0) }
        hotkeys.onDictationKey = { [unowned self] in dictationKey(isDown: $0) }
        hotkeys.onEscape = { [unowned self] in cancel() }
        hotkeys.onPasteLast = { [unowned self] in pasteLast() }
        startHotkeysOnceTrusted()
        History.pruneRecordings()

        let memoryCheck = Timer(timeInterval: 60, repeats: true) { [unowned self] _ in
            let memory = memoryFootprintMB()
            if Calendar.current.component(.minute, from: Date()) == 0 { History.pruneRecordings() }
            if memory > Self.memoryWarningMB { raise(String(format: "Using %.1f GB of memory", memory / 1024)) }
        }
        RunLoop.main.add(memoryCheck, forMode: .common)
    }

    // Shows a warning in the menu bar and saves it next to the feedback, with the last dictation as context.
    // One warning at a time, so a lasting problem isn't recorded every minute.
    private func raise(_ message: String) {
        guard issue == nil else { return }
        issue = message
        Feedback.save(.issue, note: message + String(format: " (memory %.0f MB)", memoryFootprintMB()), dictation: lastDictation)
    }

    // A quit (from the menu, a rebuild or logout) never throws away a dictation: it waits until the text is pasted.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard state != .idle else { return .terminateNow }
        quitWaiting = true
        return .terminateLater
    }

    private func quitIfWaiting() {
        guard quitWaiting, state == .idle else { return }
        quitWaiting = false
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        MicKey.restore()
        transcriptionQueue.sync { transcriber.close() }
    }

    // The keyboard tap needs Accessibility access; ask once, then wait for the user to grant it.
    private func startHotkeysOnceTrusted() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options), hotkeys.start() { return }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [unowned self] timer in
            if AXIsProcessTrusted(), hotkeys.start() {
                timer.invalidate()
                updateIcon()
            }
        }
    }

    // Tap toggles hands-free recording; holding for half a second or more records until release.
    private func dictationKey(isDown: Bool) {
        if isDown {
            switch state {
            case .idle:
                pressStartedAt = Date()
                startRecording()
            case .recording:
                pressStartedAt = nil
                finishRecording(heldKey: false)
            case .transcribing:
                break
            }
        } else if let started = pressStartedAt {
            pressStartedAt = nil
            if state == .recording, Date().timeIntervalSince(started) >= Self.holdThreshold { finishRecording(heldKey: true) }
        }
    }

    private func startRecording() {
        guard microphoneAllowed else {
            updateIcon()
            statusItem.button!.performClick(nil)
            return
        }
        quieter.begin()
        do {
            try recorder.start()
        } catch {
            quieter.end()
            raise("Couldn't start recording: \(error.localizedDescription)")
            return
        }
        recordingStartedAt = Date()
        recordingTargetApp = NSWorkspace.shared.frontmostApplication?.localizedName
        state = .recording
        overlay.show(.listening)
    }

    private func finishRecording(heldKey: Bool) {
        let samples = recorder.stop()
        quieter.end()
        state = .transcribing
        overlay.show(.working)
        let recordedAt = recordingStartedAt
        let targetApp = recordingTargetApp
        let whileDictating = quieter.lastAction
        let id = dictationID
        transcriptionQueue.async { [unowned self] in
            let started = Date()
            let result = transcriber.transcribe(samples)
            let dictation = Dictation(
                samples: samples, result: result, recordedAt: recordedAt, transcriptionSeconds: Date().timeIntervalSince(started),
                heldKey: heldKey, targetApp: targetApp, whileDictating: whileDictating
            )
            DispatchQueue.main.async { [unowned self] in
                lastDictation = dictation
                guard id == dictationID else { return }
                History.add(dictation) { HistoryWindow.reloadIfOpen() }
                overlay.hide()
                state = .idle
                if !result.text.isEmpty { Paster.paste(result.text + " ") }
                // After the paste and its clipboard restore have had time to run.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [unowned self] in quitIfWaiting() }
                if result.engineStatus != 0 { raise("Speech engine failed (code \(result.engineStatus))") }
                if dictation.transcriptionSeconds > Self.slowTranscriptionSeconds {
                    raise(String(format: "Transcribing took %.1f s", dictation.transcriptionSeconds))
                }
            }
        }
    }

    // ⌘Esc drops the dictation: while recording it stops listening, while transcribing it skips the paste.
    private func cancel() -> Bool {
        switch state {
        case .idle:
            return false
        case .recording:
            _ = recorder.stop()
            quieter.end()
            pressStartedAt = nil
        case .transcribing:
            dictationID += 1
        }
        overlay.hide()
        state = .idle
        quitIfWaiting()
        return true
    }

    private func pasteLast() -> Bool {
        guard let text = lastDictation?.result.text, !text.isEmpty else { return false }
        Paster.paste(text + " ")
        return true
    }

    // MARK: Menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        pasteLastItem.keyEquivalentModifierMask = [.command, .shift]
        cancelItem.keyEquivalentModifierMask = [.command]
        dictateItem.keyEquivalentModifierMask = []
        let symbols: [(NSMenuItem, String)] = [
            (accessibilityItem, "hand.raised"), (microphoneItem, "mic.slash"), (dismissItem, "xmark.circle"),
            (pasteLastItem, "doc.on.clipboard"), (historyItem, "clock.arrow.circlepath"), (dictateItem, "mic"), (cancelItem, "xmark"),
            (rightItem, "hand.thumbsup"), (wrongItem, "hand.thumbsdown"), (generalItem, "text.bubble"),
        ]
        for (_, item) in modeItems { item.target = self }
        keepPlayingItem.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
        for (item, symbol) in symbols {
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        let headerItem = NSMenuItem()
        headerItem.view = header
        for item in [
            headerItem, accessibilityItem, microphoneItem, dismissItem, .separator(),
            // historyItem stays out of the menu until he asks for a history window; the history itself is still saved.
            dictateItem, cancelItem, pasteLastItem, .separator(),
            .sectionHeader(title: "While Dictating"), modeItems[0].1, modeItems[1].1, modeItems[2].1, keepPlayingItem, .separator(),
            .sectionHeader(title: "Feedback"), rightItem, wrongItem, generalItem, .separator(),
            NSMenuItem(title: "Quit VVin", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ] { menu.addItem(item) }
        statusItem.menu = menu
        updateIcon()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let trusted = AXIsProcessTrusted()
        accessibilityItem.isHidden = trusted
        microphoneItem.isHidden = !trusted || microphoneAllowed
        dismissItem.isHidden = issue == nil
        pasteLastItem.isEnabled = !(lastDictation?.result.text.isEmpty ?? true)
        for (mode, item) in modeItems { item.state = quieter.mode == mode ? .on : .off }
        keepPlayingItem.isEnabled = quieter.mode != .nothing
        keepPlayingItem.submenu = keepPlayingMenu()
        cancelItem.isEnabled = state != .idle
        dictateItem.title = state == .recording ? "Stop Dictation" : "Start Dictation"
        dictateItem.isEnabled = state != .transcribing
        rightItem.isEnabled = lastDictation != nil
        wrongItem.isEnabled = lastDictation != nil

        let status = if let attention { attention } else {
            switch state {
            case .idle: modelReady ? "Ready · press the mic key" : "Loading model…"
            case .recording: "Listening…"
            case .transcribing: "Transcribing…"
            }
        }
        header.update(status: status, warning: attention != nil, detail: String(format: "%@ · %.0f MB", Paths.modelName, memoryFootprintMB()))
    }

    private func updateIcon() {
        let recording = state == .recording
        let heights = state == .transcribing ? Style.markHeights.map { $0 * 0.6 } : Style.markHeights
        let flagged = state == .idle && attention != nil
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let bars = Style.barsPath(in: rect.insetBy(dx: 0, dy: 3), heights: heights, barWidth: 2, gap: 1.6)
            // Coloured only while recording, so the live state stands out among the monochrome menu bar icons.
            (recording ? Style.violet : NSColor.black).setFill()
            bars.fill()
            if flagged { NSBezierPath(ovalIn: NSRect(x: 13, y: 12, width: 5, height: 5)).fill() }
            return true
        }
        image.isTemplate = !recording
        image.accessibilityDescription = switch state {
        case .idle where flagged: "VVin, needs attention"
        case .idle: "VVin"
        case .recording: "VVin, listening"
        case .transcribing: "VVin, transcribing"
        }
        statusItem.button!.image = image
    }

    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func openMicrophoneSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
    }

    @objc private func showHistory() {
        HistoryWindow.show()
    }

    @objc private func pasteLastFromMenu() {
        _ = pasteLast()
    }

    @objc private func chooseMode(_ sender: NSMenuItem) {
        quieter.mode = modeItems.first { $0.1 === sender }!.0
    }

    // Apps VVin has seen playing; ticked ones are left alone while dictating.
    private func keepPlayingMenu() -> NSMenu {
        let menu = NSMenu()
        let keep = quieter.keepPlaying
        for (bundleID, name) in quieter.seenPlayers.sorted(by: { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }) {
            let item = NSMenuItem(title: name, action: #selector(toggleKeepPlaying), keyEquivalent: "")
            item.target = self
            item.representedObject = bundleID
            item.state = keep.contains(bundleID) ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let hint = NSMenuItem(title: "Apps appear here once VVin sees them play", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        return menu
    }

    @objc private func toggleKeepPlaying(_ sender: NSMenuItem) {
        let bundleID = sender.representedObject as! String
        if quieter.keepPlaying.contains(bundleID) { quieter.keepPlaying.remove(bundleID) } else { quieter.keepPlaying.insert(bundleID) }
    }

    @objc private func feedbackRight() {
        Feedback.ask(.right, about: lastDictation, from: statusItem.button!)
    }

    @objc private func feedbackWrong() {
        Feedback.ask(.wrong, about: lastDictation, from: statusItem.button!)
    }

    @objc private func feedbackGeneral() {
        Feedback.ask(.general, about: lastDictation, from: statusItem.button!)
    }

    @objc private func dismissIssue() {
        issue = nil
    }

    @objc private func dictateFromMenu() {
        dictationKey(isDown: true)
        dictationKey(isDown: false)
    }

    @objc private func cancelFromMenu() {
        _ = cancel()
    }

    // Always on; there is no setting for it.
    private func openAtLogin() {
        guard SMAppService.mainApp.status != .enabled else { return }
        do {
            try SMAppService.mainApp.register()
        } catch {
            NSLog("VVin: open at login failed: \(error)")
        }
    }
}

// The menu's top row: the app mark, what VVin is doing now, and which model it runs with how much memory.
final class MenuHeader: NSView {
    private let status = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 62))
        let mark = NSImageView(image: Style.icon(size: 36))
        mark.frame = NSRect(x: 12, y: 13, width: 36, height: 36)
        let title = NSTextField(labelWithString: "VVin")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.frame = NSRect(x: 56, y: 38, width: 190, height: 17)
        status.font = .systemFont(ofSize: 11)
        status.frame = NSRect(x: 56, y: 23, width: 190, height: 14)
        status.lineBreakMode = .byTruncatingTail
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detail.textColor = .tertiaryLabelColor
        detail.frame = NSRect(x: 56, y: 8, width: 190, height: 14)
        for view in [mark, title, status, detail] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(status: String, warning: Bool, detail: String) {
        self.status.stringValue = status
        self.status.textColor = warning ? .systemOrange : .secondaryLabelColor
        self.status.toolTip = status
        self.detail.stringValue = detail
    }
}
