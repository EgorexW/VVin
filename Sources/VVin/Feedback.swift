import AppKit
import AVFoundation

struct Dictation {
    let samples: [Float]
    let result: Transcriber.Transcription
    let recordedAt: Date
    let transcriptionSeconds: Double
    let heldKey: Bool
    let targetApp: String?
    let muteWhileRecording: Bool
}

// Each saved feedback is a folder with a JSON file and, when there was a dictation, its audio,
// so anything that felt off can be replayed and compared later.
enum Feedback {
    enum Kind: String {
        case right, wrong, general
        // Written by the app itself when its health check finds a problem.
        case issue

        var question: String {
            switch self {
            case .right: "What felt right?"
            case .wrong: "What felt wrong?"
            case .general, .issue: "Feedback"
            }
        }
    }

    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Claude/VVin/Feedback")

    static func ask(_ kind: Kind, about dictation: Dictation?, from anchor: NSView) {
        let quote: String? = switch dictation?.result.text {
        case nil: nil
        case "": "Last dictation pasted nothing."
        case let text?: "“\(text.prefix(300))”"
        }
        let placeholder = kind == .general ? "Your note (dictating works too)" : "Optional note (dictating works too)"
        FeedbackPopover.show(from: anchor, title: kind.question, quote: quote, placeholder: placeholder, requiresNote: kind == .general) { note in
            save(kind, note: note, dictation: dictation)
        }
    }

    private struct Entry: Encodable {
        let kind: String
        let note: String
        let savedAt: Date
        let lastDictation: DictationContext?
    }

    private struct DictationContext: Encodable {
        let pastedText: String
        let rawText: String
        let language: String
        let languageScores: [String: Float]
        let recordedAt: Date
        let audioSeconds: Double
        let transcriptionSeconds: Double
        let recordingMode: String
        let targetApp: String?
        let muteWhileRecording: Bool
        let model: String
    }

    static func save(_ kind: Kind, note: String, dictation: Dictation?) {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let entryFolder = folder.appendingPathComponent("\(stamp.string(from: Date())) \(kind.rawValue)")
        try! FileManager.default.createDirectory(at: entryFolder, withIntermediateDirectories: true)

        if let dictation { writeWAV(dictation.samples, to: entryFolder.appendingPathComponent("audio.wav")) }

        let entry = Entry(kind: kind.rawValue, note: note, savedAt: Date(), lastDictation: dictation.map {
            DictationContext(
                pastedText: $0.result.text,
                rawText: $0.result.raw,
                language: $0.result.language,
                languageScores: $0.result.languageScores,
                recordedAt: $0.recordedAt,
                audioSeconds: Double($0.samples.count) / whisperFormat.sampleRate,
                transcriptionSeconds: $0.transcriptionSeconds,
                recordingMode: $0.heldKey ? "hold" : "tap",
                targetApp: $0.targetApp,
                muteWhileRecording: $0.muteWhileRecording,
                model: (Paths.model as NSString).lastPathComponent
            )
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        try! encoder.encode(entry).write(to: entryFolder.appendingPathComponent("feedback.json"))
    }

    private static func writeWAV(_ samples: [Float], to url: URL) {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: whisperFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ]
        let file = try! AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: whisperFormat, frameCapacity: AVAudioFrameCount(max(samples.count, 1)))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try! file.write(from: buffer)
    }
}
