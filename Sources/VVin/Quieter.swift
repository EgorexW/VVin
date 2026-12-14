import Foundation

// Quiets whatever is playing while he dictates: pauses it or mutes the Mac, his choice, and only when something
// is actually playing that isn't on his "keep playing" list (Brain.fm by default).
final class Quieter {
    enum Mode: String, CaseIterable {
        case pause, mute, nothing
    }

    private static let modeKey = "whileDictating"
    private static let keepKey = "keepPlaying"
    private static let seenKey = "seenPlayers"
    private static let legacyMuteKey = "muteWhileRecording"
    private static let brainFM = "com.electron.brain.fm"

    private let muter = Muter()
    private var session = 0
    private var active = false
    private var pausedApp: String?
    // A plain-words record of what happened, saved with feedback.
    private(set) var lastAction = "nothing yet"

    var mode: Mode {
        get {
            if let raw = UserDefaults.standard.string(forKey: Self.modeKey), let mode = Mode(rawValue: raw) { return mode }
            // Before this setting existed there was only the mute checkmark, which defaulted to on.
            return UserDefaults.standard.object(forKey: Self.legacyMuteKey) as? Bool == false ? .nothing : .mute
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.modeKey) }
    }

    var keepPlaying: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.keepKey) ?? [Self.brainFM]) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: Self.keepKey) }
    }

    // Every app seen playing, bundle ID to name, so the menu can offer it in the "keep playing" list.
    var seenPlayers: [String: String] {
        get { (UserDefaults.standard.dictionary(forKey: Self.seenKey) as? [String: String]) ?? [Self.brainFM: "Brain.fm"] }
        set { UserDefaults.standard.set(newValue, forKey: Self.seenKey) }
    }

    func begin() {
        session += 1
        active = true
        let mode = mode
        guard mode != .nothing else {
            lastAction = "set to do nothing"
            return
        }
        let current = session
        NowPlaying.current { [self] state in
            // The dictation may already be over (a short tap); quieting it now would outlast it.
            guard active, current == session else { return }
            switch state {
            case .unavailable:
                // If macOS ever closes the Now Playing route, muting still works.
                muter.mute()
                lastAction = "muted (Now Playing unavailable)"
            case .nothing, .media(_, _, false):
                lastAction = "nothing was playing"
            case let .media(bundleID, name, true):
                seenPlayers[bundleID] = name
                if keepPlaying.contains(bundleID) {
                    lastAction = "kept \(name) playing"
                } else if mode == .pause {
                    NowPlaying.pause()
                    pausedApp = bundleID
                    lastAction = "paused \(name)"
                } else {
                    muter.mute()
                    lastAction = "muted for \(name)"
                }
            }
        }
    }

    func end() {
        active = false
        muter.restore()
        guard let app = pausedApp else { return }
        pausedApp = nil
        NowPlaying.current { state in
            // Resume only what VVin paused, and only if it's still the paused player: if he resumed it himself
            // or started something else meanwhile, a play would be wrong.
            guard case .media(app, _, false) = state else { return }
            NowPlaying.play()
        }
    }
}
