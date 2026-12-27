import Foundation

// Quiets whatever is playing while he dictates: pauses it or mutes the Mac, his choice. He switches the mode
// himself, e.g. to Do Nothing for music he wants to keep going.
final class Quieter {
    enum Mode: String, CaseIterable {
        case pause, mute, nothing
    }

    private static let modeKey = "whileDictating"
    private static let legacyMuteKey = "muteWhileRecording"

    private let muter = Muter()
    private var session = 0
    private var active = false
    private var pausedApp: String?
    // A plain-words record of what happened, saved with feedback.
    private(set) var lastAction = "nothing yet"
    // What was playing when the dictation started, whatever the mode, so its effect on accuracy can be checked.
    private(set) var playing: String?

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
        // Muting doesn't ask Now Playing, which reports one player at a time and missed music playing next to
        // a paused Safari video (2026-12-27). Muting a silent Mac costs nothing; one he muted himself stays muted.
        if mode == .mute {
            muter.mute()
            lastAction = playing.map { "muted for \($0)" } ?? "muted"
            return
        }
        switch state {
        case .unavailable:
            // If macOS ever closes the Now Playing route, muting still works.
            muter.mute()
            lastAction = "muted (Now Playing unavailable)"
        case .nothing, .media(_, _, false):
            lastAction = "nothing was playing"
        case let .media(bundleID, name, true):
            if mode == .pause {
                NowPlaying.pause()
                pausedApp = bundleID
                lastAction = "paused \(name)"
            } else {
                muter.mute()
                lastAction = "muted for \(name)"
            }
        }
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
