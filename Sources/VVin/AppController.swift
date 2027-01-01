import AppKit
import AVFoundation
import os
import ServiceManagement

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum State { case idle, recording, transcribing }

    private static let holdThreshold: TimeInterval = 0.5

    // A new dictation can start while earlier ones are still being written out; they're pasted in order.
    private var isRecording = false { didSet { updateIcon() } }
    private var beingWritten = 0 { didSet { updateIcon() } }
    private var state: State { isRecording ? .recording : beingWritten > 0 ? .transcribing : .idle }
    private var pressStartedAt: TimeInterval?
    private var recordingStartedAt = Date()
    private var recordingTargetApp: String?
    private var recordingMicrophone: String?
    private var recordingAsNote = false
    // Read from the transcription queue, so behind a lock.
    private let recordingsStarted = OSAllocatedUnfairLock(initialState: 0)
    private var lastDictation: Dictation?
    private var issue: String? { didSet { updateIcon() } }
    private var modelReady = false
    // Bumped by every cancel, so a transcription finishing after ⌘Esc knows not to paste.
    private var dictationID = 0

    // Loaded model plus a dictation sits around 900 MB; well past that means something is leaking.
    private static let memoryWarningMB = 1_500.0
    // Short dictations take about a second and long ones run about 50× faster than speech, so this leaves
    // plenty of room before calling one slow.
    private static func isSlow(_ dictation: Dictation) -> Bool {
        dictation.transcriptionSeconds > 5 + Double(dictation.samples.count) / 16_000 / 20
    }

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
    // Mostly there to show ⇧F5; the key itself is handled by the tap, as the menu is closed while dictating.
    private let noteItem = NSMenuItem(title: "Dictate a Note", action: #selector(noteFromMenu), keyEquivalent: String(UnicodeScalar(NSF5FunctionKey)!))
    private let pasteNotesItem = NSMenuItem(title: "Paste Notes", action: #selector(pasteNotesFromMenu), keyEquivalent: "")
    private let discardNotesItem = NSMenuItem(title: "Discard Notes", action: #selector(discardNotes), keyEquivalent: "")
    private let modeItems: [(Quieter.Mode, NSMenuItem)] = [
        (.pause, NSMenuItem(title: "Pause Media", action: #selector(chooseMode), keyEquivalent: "")),
        (.mute, NSMenuItem(title: "Mute Sound", action: #selector(chooseMode), keyEquivalent: "")),
        (.lower, NSMenuItem(title: "Lower Sound", action: #selector(chooseMode), keyEquivalent: "")),
        (.nothing, NSMenuItem(title: "Do Nothing", action: #selector(chooseMode), keyEquivalent: "")),
    ]
    private let cancelItem = NSMenuItem(title: "Cancel Dictation", action: #selector(cancelFromMenu), keyEquivalent: "\u{1b}")
    private let feedbackItem = NSMenuItem(title: "Feedback…", action: #selector(giveFeedback), keyEquivalent: "")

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
        recorder.onDeviceChange = { [unowned self] error in
            if let error {
                EventLog.write("audio devices changed, recording stopped: \(error.localizedDescription)")
                raise("Recording stopped when the audio devices changed")
                if state == .recording { finishRecording(heldKey: false) }
            } else {
                EventLog.write("audio devices changed, recording continued")
            }
        }
        recorder.onSilence = { [unowned self] app in showResult(text: "Mic is silent, \(app) is using it", seconds: 4) }
        hotkeys.onDictationKey = { [unowned self] in dictationKey(isDown: $0, asNote: $1, at: $2) }
        hotkeys.onEscape = { [unowned self] in cancel() }
        hotkeys.onPasteLast = { [unowned self] in pasteLast() }
        startHotkeysOnceTrusted()
        History.pruneRecordings()
        EventLog.trim()
        EventLog.write("launched")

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
        EventLog.write("warning: \(message)")
        guard issue == nil else { return }
        issue = message
        Feedback.save(.issue, note: message + String(format: " (memory %.0f MB)", memoryFootprintMB()), dictation: lastDictation)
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

    // Tap toggles hands-free recording; holding for half a second or more records until release. ⇧ at any of
    // those moments keeps the dictation as a note, since where it should go is often decided while speaking.
    // Timed from the key events themselves: opening the microphone can hold the app for half a second, and a
    // quick tap measured by when its release got handled then looked like a hold (2026-12-28).
    private func dictationKey(isDown: Bool, asNote: Bool, at time: TimeInterval) {
        EventLog.write("key \(isDown ? "down" : "up")\(asNote ? " with shift" : "") while \(state)")
        if asNote, state == .recording { recordingAsNote = true }
        if isDown {
            switch state {
            case .idle, .transcribing:
                pressStartedAt = time
                recordingAsNote = asNote
                startRecording()
            case .recording:
                pressStartedAt = nil
                finishRecording(heldKey: false)
            }
        } else if let started = pressStartedAt {
            pressStartedAt = nil
            if state == .recording, time - started >= Self.holdThreshold { finishRecording(heldKey: true) }
        }
    }

    private func startRecording() {
        guard microphoneAllowed else {
            EventLog.write("recording not started: no microphone access")
            updateIcon()
            statusItem.button!.performClick(nil)
            return
        }
        Chime.start()
        // Shown before the microphone opens, since a Bluetooth headset can take a moment to switch to it.
        overlay.show(.listening)
        quieter.begin()
        do {
            try recorder.start(silencing: Chime.duration)
        } catch {
            quieter.end()
            overlay.show(pillAtRest)
            raise("Couldn't start recording: \(error.localizedDescription)")
            return
        }
        recordingStartedAt = Date()
        recordingsStarted.withLock { $0 += 1 }
        recordingTargetApp = NSWorkspace.shared.frontmostApplication?.localizedName
        recordingMicrophone = AVCaptureDevice.default(for: .audio)?.localizedName
        isRecording = true
        EventLog.write("recording started in \(recordingTargetApp ?? "unknown app") with \(recordingMicrophone ?? "unknown microphone")")
    }

    private func finishRecording(heldKey: Bool) {
        // Voice Isolation, chosen in Control Center, cuts quiet speech as well as noise, so a missing part can be traced.
        let isolation = AVCaptureDevice.activeMicrophoneMode == .voiceIsolation ? ", voice isolation on" : ""
        let samples = recorder.stop()
        quieter.end()
        Chime.stop()
        EventLog.write(String(format: "recording stopped (%@), %.1f s of audio%@", heldKey ? "key released" : "key pressed again", Double(samples.count) / 16_000, isolation))
        isRecording = false
        beingWritten += 1
        overlay.show(.working)
        let recordedAt = recordingStartedAt
        let targetApp = recordingTargetApp
        let whileDictating = quieter.lastAction
        let playing = quieter.playing
        let output = quieter.output
        let microphone = recordingMicrophone
        let asNote = recordingAsNote
        let id = dictationID
        let recentLanguage = lastDictation.flatMap { Date().timeIntervalSince($0.recordedAt) < 600 ? $0.result.language : nil }
        transcriptionQueue.async { [unowned self] in
            let started = Date()
            let result = transcriber.transcribe(samples, recentLanguage: recentLanguage)
            let dictation = Dictation(
                samples: samples, result: result, recordedAt: recordedAt, transcriptionSeconds: Date().timeIntervalSince(started),
                heldKey: heldKey, targetApp: targetApp, whileDictating: whileDictating, playing: playing, output: output, microphone: microphone
            )
            DispatchQueue.main.async { [unowned self] in
                lastDictation = dictation
                EventLog.write(String(format: "transcribed in %.1f s, %d characters%@", dictation.transcriptionSeconds, result.text.count, id == dictationID ? "" : ", cancelled so not pasted"))
                guard id == dictationID else { return }
                History.add(dictation) { HistoryWindow.reloadIfOpen() }
                beingWritten -= 1
                let app = NSWorkspace.shared.frontmostApplication
                if result.text.isEmpty {
                    showResult(text: "Nothing heard")
                } else if asNote {
                    Notes.add(result.text, recordedAt: recordedAt)
                    EventLog.write("kept as note \(Notes.all.count)")
                    showResult(text: noteSummary)
                    fixIfSwitchedToPolish(dictation)
                } else {
                    let (notText, focus) = Paster.focusIsClearlyNotText()
                    EventLog.write("focus in \(app?.localizedName ?? "unknown app"): \(focus)\(notText ? ", so kept as a note" : "")")
                    if notText {
                        Notes.add(result.text, recordedAt: recordedAt)
                        showResult(text: Notes.all.count == 1 ? "No text field, ⌘⇧V pastes it" : "No text field, " + noteSummary)
                    } else {
                        Paster.paste(result.text + " ")
                        // A reminder, so notes set aside earlier aren't forgotten and pasted somewhere unexpected later.
                        let waiting = Notes.all.isEmpty ? "" : " · \(Notes.all.count) \(Notes.all.count == 1 ? "note" : "notes") waiting"
                        showResult(icon: app?.icon, text: (app?.localizedName ?? "Pasted") + waiting, seconds: waiting.isEmpty ? 1.1 : 2)
                    }
                    fixIfSwitchedToPolish(dictation)
                }
                if result.engineStatus != 0 { raise("Speech engine failed (code \(result.engineStatus))") }
                if Self.isSlow(dictation) { raise("Transcription was unusually slow") }
            }
        }
    }

    // Checked after pasting, so it never delays the text. A fixed version goes to ⌘⇧V rather than replacing
    // what was pasted, which he may already have edited.
    private func fixIfSwitchedToPolish(_ dictation: Dictation) {
        // The next dictation, already under way, shouldn't wait behind a fix of this one.
        guard state == .idle else { return }
        let id = dictationID
        let started = recordingsStarted.withLock { $0 }
        transcriptionQueue.async { [unowned self] in
            let stop = { [unowned self] in self.recordingsStarted.withLock { $0 } != started }
            guard !stop(), transcriber.switchedToPolish(dictation.samples, from: dictation.result.language),
                  let fixed = transcriber.transcribeByLanguage(dictation.samples, stop: stop) else { return }
            DispatchQueue.main.async { [unowned self] in
                EventLog.write("switched language partway, written out again as \(fixed.language)")
                guard id == dictationID, lastDictation?.recordedAt == dictation.recordedAt, !fixed.text.isEmpty else { return }
                lastDictation = Dictation(
                    samples: dictation.samples, result: fixed, recordedAt: dictation.recordedAt, transcriptionSeconds: dictation.transcriptionSeconds,
                    heldKey: dictation.heldKey, targetApp: dictation.targetApp, whileDictating: dictation.whileDictating, playing: dictation.playing,
                    output: dictation.output, microphone: dictation.microphone
                )
                let inNotes = Notes.replace(recordedAt: dictation.recordedAt, with: fixed.text)
                guard state == .idle else { return }
                showResult(text: inNotes ? "Language switched, note fixed" : "Language switched, ⌘⇧V pastes it fixed", seconds: inNotes ? 1.5 : 3)
            }
        }
    }

    // What the pill goes back to once it has shown a result.
    private var pillAtRest: PillView.Mode {
        switch state {
        case .idle: .hidden
        case .recording: .listening
        case .transcribing: .working
        }
    }

    private func showResult(icon: NSImage? = nil, text: String, seconds: TimeInterval = 1.1) {
        // Clicking the pill opens Feedback, so it stays long enough to reach. Not over the next dictation's waveform,
        // and not for a note dictated into the feedback box itself.
        let clickable = state == .idle && NSWorkspace.shared.frontmostApplication != .current
        overlay.showResult(icon: icon, text: text, seconds: clickable ? max(seconds, 2.5) : seconds, onClick: clickable ? { [unowned self] in
            overlay.show(pillAtRest)
            // Mostly used when something came out wrong, so that is chosen already.
            Feedback.ask(about: lastDictation, from: statusItem.button!, verdict: .wrong)
        } : nil) { [unowned self] in pillAtRest }
    }

    // ⌘Esc drops the dictation: while recording it stops listening, and earlier ones still being written out are
    // pasted as usual; while transcribing it skips the paste.
    private func cancel() -> Bool {
        switch state {
        case .idle:
            return false
        case .recording:
            EventLog.write("recording cancelled")
            _ = recorder.stop()
            quieter.end()
            Chime.stop()
            pressStartedAt = nil
            isRecording = false
        case .transcribing:
            dictationID += 1
            beingWritten = 0
        }
        overlay.show(pillAtRest)
        return true
    }

    private var noteSummary: String {
        Notes.all.count == 1 ? "Note kept, ⌘⇧V pastes it" : "\(Notes.all.count) notes kept, ⌘⇧V pastes all"
    }

    // ⌘⇧V repeats whatever came last: the notes if the latest dictation was kept as one, otherwise the latest
    // dictation, so one pasted into the wrong place can still be recovered while notes wait.
    private var notesComeLast: Bool {
        guard let note = Notes.all.last else { return false }
        guard let last = lastDictation, !last.result.text.isEmpty else { return true }
        return note.recordedAt >= last.recordedAt
    }

    private func pasteLast() -> Bool {
        if notesComeLast { return pasteNotes() }
        guard let text = lastDictation?.result.text, !text.isEmpty else { return false }
        EventLog.write("pasted the last dictation again")
        Paster.paste(text + " ")
        return true
    }

    private func pasteNotes() -> Bool {
        guard !Notes.all.isEmpty else { return false }
        EventLog.write("pasted \(Notes.all.count) notes")
        Paster.paste(Notes.joined + " ")
        Notes.clear()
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
        noteItem.keyEquivalentModifierMask = [.shift]
        let symbols: [(NSMenuItem, String)] = [
            (accessibilityItem, "hand.raised"), (microphoneItem, "mic.slash"), (dismissItem, "xmark.circle"),
            (noteItem, "note.text.badge.plus"), (pasteLastItem, "doc.on.clipboard"), (pasteNotesItem, "note.text"), (discardNotesItem, "trash"), (historyItem, "clock.arrow.circlepath"), (cancelItem, "xmark"),
            (feedbackItem, "text.bubble"),
        ]
        for (_, item) in modeItems { item.target = self }
        for (item, symbol) in symbols {
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        let headerItem = NSMenuItem()
        headerItem.view = header
        for item in [
            headerItem, accessibilityItem, microphoneItem, dismissItem, .separator(),
            // historyItem stays out of the menu until he asks for a history window; the history itself is still saved.
            noteItem, cancelItem, pasteLastItem, pasteNotesItem, discardNotesItem, .separator(),
            // Straight in the menu rather than a submenu, so the current mode shows as soon as the menu opens.
            .sectionHeader(title: "While Dictating"), modeItems[0].1, modeItems[1].1, modeItems[2].1, modeItems[3].1, .separator(),
            feedbackItem, .separator(),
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
        let notes = Notes.all.count
        let notesFirst = notesComeLast
        pasteLastItem.isEnabled = !(lastDictation?.result.text.isEmpty ?? true)
        pasteNotesItem.title = notes == 1 ? "Paste Note" : "Paste \(notes) Notes"
        pasteNotesItem.isHidden = notes == 0
        discardNotesItem.isHidden = notes == 0
        // The ⌘⇧V shown sits next to whichever of the two it will paste.
        (notesFirst ? pasteNotesItem : pasteLastItem).keyEquivalent = "v"
        (notesFirst ? pasteNotesItem : pasteLastItem).keyEquivalentModifierMask = [.command, .shift]
        (notesFirst ? pasteLastItem : pasteNotesItem).keyEquivalent = ""
        for (mode, item) in modeItems { item.state = quieter.mode == mode ? .on : .off }
        cancelItem.isEnabled = state != .idle
        noteItem.title = state == .recording ? "Keep as a Note" : "Dictate a Note"

        let status = if let attention { attention } else {
            switch state {
            case .idle: modelReady ? "Ready · press the mic key (F5)" : "Loading model…"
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

    @objc private func pasteNotesFromMenu() {
        _ = pasteNotes()
    }

    @objc private func noteFromMenu() {
        dictationKey(isDown: true, asNote: true, at: ProcessInfo.processInfo.systemUptime)
        pressStartedAt = nil
    }

    @objc private func discardNotes() {
        EventLog.write("discarded \(Notes.all.count) notes")
        Notes.clear()
    }

    @objc private func chooseMode(_ sender: NSMenuItem) {
        quieter.mode = modeItems.first { $0.1 === sender }!.0
    }

    @objc private func giveFeedback() {
        Feedback.ask(about: lastDictation, from: statusItem.button!)
    }

    @objc private func dismissIssue() {
        issue = nil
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
