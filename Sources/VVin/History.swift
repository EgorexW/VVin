import AVFoundation

// Every dictation's text is kept for good, one JSON line each; its audio is kept for 30 days, like VoiceInk.
enum History {
    struct Entry: Codable {
        let id: String
        let date: Date
        let text: String
        let raw: String
        let language: String
        let audioSeconds: Double
        let transcriptionSeconds: Double
        let app: String?
        let recording: String?
        // Added 2026-12-17, so older entries don't have them.
        let playing: String?
        let confidence: Float?
        let unsureWords: [String]?
        let backgroundDB: Double?
        let speechDB: Double?
        let microphone: String?
        // Added 2027-01-01.
        let output: String?
        let outputVolume: Float?
        let whileDictating: String?

        var recordingURL: URL? {
            recording.map { History.recordings.appendingPathComponent($0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
    }

    static let folder = Paths.support.appendingPathComponent("History")
    static let recordings = folder.appendingPathComponent("Recordings")
    private static let log = folder.appendingPathComponent("transcripts.jsonl")
    private static let recordingDays = 30.0

    // Serial, so lines from two quick dictations never interleave.
    private static let queue = DispatchQueue(label: "vvin.history", qos: .utility)

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static func add(_ dictation: Dictation, then: @escaping () -> Void = {}) {
        // A dictation that came out empty is kept too, with its recording, when it lasted long enough to have held
        // speech: two of his came out empty on 2026-12-21 and there was nothing left to find out why. Shorter
        // ones are usually a mistaken tap.
        guard !dictation.result.text.isEmpty || dictation.samples.count >= Int(whisperFormat.sampleRate) else { return }
        queue.async {
            try! FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyy-MM-dd HH-mm-ss-SSS"
            let id = stamp.string(from: dictation.recordedAt)
            let recording = "\(id).m4a"
            let saved = writeAAC(dictation.samples, to: recordings.appendingPathComponent(recording))
            let levels = dictation.levels
            let entry = Entry(
                id: id, date: dictation.recordedAt, text: dictation.result.text, raw: dictation.result.raw, language: dictation.result.language,
                audioSeconds: Double(dictation.samples.count) / whisperFormat.sampleRate, transcriptionSeconds: dictation.transcriptionSeconds,
                app: dictation.targetApp, recording: saved ? recording : nil,
                playing: dictation.playing, confidence: dictation.result.confidence, unsureWords: dictation.result.unsureWords,
                backgroundDB: levels?.backgroundDB, speechDB: levels?.speechDB, microphone: dictation.microphone,
                output: dictation.output?.device, outputVolume: dictation.output?.volume, whileDictating: dictation.whileDictating
            )
            var line = try! encoder.encode(entry)
            line.append(0x0A)
            if let handle = try? FileHandle(forWritingTo: log) {
                handle.seekToEndOfFile()
                handle.write(line)
                try! handle.close()
            } else {
                try! line.write(to: log)
            }
            DispatchQueue.main.async(execute: then)
        }
    }

    // Newest first.
    static func entries() -> [Entry] {
        queue.sync {
            guard let data = try? Data(contentsOf: log) else { return [] }
            return data.split(separator: 0x0A).compactMap { try? decoder.decode(Entry.self, from: $0) }.reversed()
        }
    }

    static func pruneRecordings() {
        queue.async {
            let cutoff = Date().addingTimeInterval(-recordingDays * 86_400)
            let files = (try? FileManager.default.contentsOfDirectory(at: recordings, includingPropertiesForKeys: [.creationDateKey])) ?? []
            for file in files where ((try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()) < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    // AAC at the dictation's 16 kHz is about a tenth the size of plain WAV, which matters at hundreds of dictations a month.
    private static func writeAAC(_ samples: [Float], to url: URL) -> Bool {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: whisperFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        guard let file = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false) else { return false }
        let buffer = AVAudioPCMBuffer(pcmFormat: whisperFormat, frameCapacity: AVAudioFrameCount(max(samples.count, 1)))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        return (try? file.write(from: buffer)) != nil
    }
}
