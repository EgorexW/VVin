import Foundation

// Quiets whatever is playing while he dictates: pauses it or mutes the Mac, his choice. He switches the mode
// himself, e.g. to Do Nothing for music he wants to keep going.
final class Quieter {
    enum Mode: String, CaseIterable {
        case pause, mute, lower, nothing
    }

    private static let modeKey = "whileDictating"
    private static let legacyMuteKey = "muteWhileRecording"

    private let muter = Muter()
    private let lowerer = Lowerer()
    private var session = 0
    private var active = false
    private var pausedApp: String?
    // A plain-words record of what happened, saved with feedback.
    private(set) var lastAction = "nothing yet"
    // What was playing when the dictation started, whatever the mode, so its effect on accuracy can be checked.
    private(set) var playing: String?
    private(set) var output: AudioOutput?

    var mode: Mode {
        get {
            if let raw = UserDefaults.standard.string(forKey: Self.modeKey), let mode = Mode(rawValue: raw) { return mode }
            // Before this setting existed there was only the mute checkmark, which defaulted to on.
            return UserDefaults.standard.object(forKey: Self.legacyMuteKey) as? Bool == false ? .nothing : .mute
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.modeKey) }
    }

    func begin() {
        session += 1
        active = true
        playing = nil
        output = lowerer.output
        let mode = mode
        lastAction = mode == .nothing ? "set to do nothing" : "nothing was playing"
        let current = session
        // After the start sound, so muting doesn't cut it off.
        DispatchQueue.main.asyncAfter(deadline: .now() + Chime.duration) { [self] in
            NowPlaying.current { [self] state in
                // The dictation may already be over (a short tap); quieting it now would outlast it.
                guard active, current == session else { return }
                if case let .media(_, name, true) = state { playing = name }
                guard mode != .nothing else {
                    lastAction = playing.map { "left \($0) playing" } ?? "set to do nothing"
                    return
                }
                quiet(state, mode: mode)
            }
        }
    }

    private func quiet(_ state: NowPlaying.State, mode: Mode) {
        // Lower Sound keeps the music going, just quieter, for whoever prefers that to silence.
        if mode == .lower {
            lastAction = (lowerer.lower().map { String(format: "lowered from %.0f%% to %.0f%%", $0.from * 100, $0.to * 100) } ?? "couldn't lower this output")
                + (playing.map { " for \($0)" } ?? "")
            return
        }
        // Both modes mute every time without asking Now Playing, which reports one player at a time and missed
        // music next to a paused Safari video (2026-12-27); muting a silent Mac costs nothing, and one he muted
        // himself stays muted. Pause Media also pauses the reported player, so a video or podcast keeps its place.
        muter.mute()
        guard mode == .pause, case let .media(bundleID, name, true) = state else {
            lastAction = playing.map { "muted for \($0)" } ?? "muted"
            return
        }
        NowPlaying.pause()
        pausedApp = bundleID
        lastAction = "paused and muted \(name)"
    }

    func end() {
        active = false
        let current = session
        AudioRoute.whenOutputAtFullQuality { [self] in
            // A new dictation that started meanwhile keeps the music quiet and ends it itself.
            guard !active, current == session else { return }
            restore()
        }
    }

    private func restore() {
        muter.restore()
        lowerer.restore()
        guard let app = pausedApp else { return }
        pausedApp = nil
        resume(app, retriesLeft: 1)
    }

    // Resume only what VVin paused, and only if it's still the paused player: if he resumed it himself or
    // started something else meanwhile, a play would be wrong. A player can take a moment to report its pause
    // (Brain.fm once wasn't resumed at all), so an unclear answer is asked again once.
    private func resume(_ app: String, retriesLeft: Int) {
        NowPlaying.current { [self] state in
            guard !active else { return }
            switch state {
            case .media(app, _, false):
                NowPlaying.play()
                EventLog.write("resumed \(app)")
            case .media(app, _, true):
                EventLog.write("\(app) was already playing again")
            default:
                if retriesLeft > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in resume(app, retriesLeft: retriesLeft - 1) }
                } else {
                    EventLog.write("didn't resume \(app): Now Playing reports \(state)")
                }
            }
        }
    }
}
