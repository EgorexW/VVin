import Foundation

// What macOS's "Now Playing" reports, and play/pause for it. Since macOS 15.4 only Apple-signed programs may use
// that system service, so this goes through Apple's own /usr/bin/perl with the vendored mediaremote-adapter bridge.
enum NowPlaying {
    enum State {
        case media(bundleID: String, name: String, isPlaying: Bool)
        case nothing
        case unavailable
    }

    private static let script = Bundle.main.path(forResource: "run", ofType: "pl")
    private static let library = Bundle.main.privateFrameworksPath.map { $0 + "/libMediaRemoteAdapter.dylib" }
    private static let queue = DispatchQueue(label: "vvin.nowplaying", qos: .userInitiated)

    private struct Message: Decodable {
        struct Payload: Decodable {
            let bundleIdentifier: String?
            let applicationName: String?
            let isPlaying: Bool?
        }
        let payload: Payload
    }

    // Calls back on the main queue.
    static func current(_ done: @escaping (State) -> Void) {
        queue.async {
            let state: State
            if let output = run(["get"]) {
                let line = output.split(separator: "\n").first.map(String.init) ?? ""
                if line == "NIL" || line.isEmpty {
                    state = .nothing
                } else if let message = try? JSONDecoder().decode(Message.self, from: Data(line.utf8)), let bundleID = message.payload.bundleIdentifier {
                    state = .media(bundleID: bundleID, name: message.payload.applicationName ?? bundleID, isPlaying: message.payload.isPlaying ?? false)
                } else {
                    state = .nothing
                }
            } else {
                state = .unavailable
            }
            DispatchQueue.main.async { done(state) }
        }
    }

    static func pause() {
        queue.async { _ = run(["pause"]) }
    }

    static func play() {
        queue.async { _ = run(["play"]) }
    }

    // Nil when the bridge itself failed, which is how a future macOS closing this route would show up.
    private static func run(_ arguments: [String]) -> String? {
        guard let script, let library else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [script, library] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
