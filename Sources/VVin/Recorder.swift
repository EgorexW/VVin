import AVFoundation

let whisperFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

final class Recorder {
    var onLevel: ((Float) -> Void)?
    // Called after the audio devices change mid-recording, with the error if recording couldn't go on.
    var onDeviceChange: ((Error?) -> Void)?

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var recording = false
    private var silencedSamples = 0

    init() {
        // Plugging in headphones or switching the output stops the engine without a word, which left a dictation
        // silently recording nothing. Restarting it on the new devices keeps what was already recorded.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [unowned self] _ in
            guard recording else { return }
            engine.inputNode.removeTap(onBus: 0)
            do {
                try startEngine()
                onDeviceChange?(nil)
            } catch {
                onDeviceChange?(error)
            }
        }
    }

    // The first `silencing` seconds are recorded as silence, so the start sound doesn't reach Whisper. Tested on
    // his recordings: speech never starts that early, while a loud start sound changed the first word of 3 in 7.
    func start(silencing: TimeInterval) throws {
        silencedSamples = Int(silencing * whisperFormat.sampleRate)
        lock.withLock { samples.removeAll(keepingCapacity: true) }
        try startEngine()
        recording = true
    }

    private func startEngine() throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        let converter = AVAudioConverter(from: inputFormat, to: whisperFormat)!
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [unowned self] buffer, _ in
            let chunk = convert(buffer, with: converter)
            lock.withLock { samples.append(contentsOf: chunk) }
            let rms = sqrt(chunk.reduce(0) { $0 + $1 * $1 } / Float(max(chunk.count, 1)))
            DispatchQueue.main.async { self.onLevel?(rms) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            // A tap left installed makes the next installTap abort the app.
            input.removeTap(onBus: 0)
            throw error
        }
    }

    func stop() -> [Float] {
        recording = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        var recorded = lock.withLock { samples }
        for i in 0..<min(silencedSamples, recorded.count) { recorded[i] = 0 }
        return recorded
    }
}

// How loud the background and the voice were, in dB: the quietest and loudest tenth of 20 ms frames. The gap
// between them shows whether music or noise was competing with his voice.
struct AudioLevels {
    let backgroundDB: Double
    let speechDB: Double

    init?(_ samples: [Float]) {
        let frame = 320
        var rms: [Double] = []
        for start in stride(from: 0, to: samples.count - frame, by: frame) {
            var sum = 0.0
            for sample in samples[start..<start + frame] { sum += Double(sample * sample) }
            if sum > 0 { rms.append((sum / Double(frame)).squareRoot()) }
        }
        rms.sort()
        guard rms.count >= 20 else { return nil }
        backgroundDB = 20 * log10(rms[rms.count / 10])
        speechDB = 20 * log10(rms[rms.count * 9 / 10])
    }
}

func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> [Float] {
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * whisperFormat.sampleRate / buffer.format.sampleRate) + 64
    let output = AVAudioPCMBuffer(pcmFormat: whisperFormat, frameCapacity: capacity)!
    var consumed = false
    converter.convert(to: output, error: nil) { _, status in
        if consumed {
            status.pointee = .noDataNow
            return nil
        }
        consumed = true
        status.pointee = .haveData
        return buffer
    }
    return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
}

func loadSamples(from url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return convert(buffer, with: AVAudioConverter(from: file.processingFormat, to: whisperFormat)!)
}
