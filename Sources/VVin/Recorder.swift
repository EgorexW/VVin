import AVFoundation

let whisperFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

final class Recorder {
    var onLevel: ((Float) -> Void)?
    // Called after the audio devices change mid-recording, with the error if recording couldn't go on.
    var onDeviceChange: ((Error?) -> Void)?

    enum Failure: LocalizedError {
        case noMicrophone
        var errorDescription: String? { "No microphone is available" }
    }

    private var engine: AVAudioEngine?
    private var deviceObserver: NSObjectProtocol?
    private let lock = NSLock()
    private var samples: [Float] = []
    private var silencedSamples = 0
    private var restarts = 0
    private var lastAudio = Date()
    private var watchdog: Timer?

    // The first `silencing` seconds are recorded as silence, so the start sound doesn't reach Whisper. Tested on
    // his recordings: speech never starts that early, while a loud start sound changed the first word of 3 in 7.
    func start(silencing: TimeInterval) throws {
        silencedSamples = Int(silencing * whisperFormat.sampleRate)
        lock.withLock { samples.removeAll(keepingCapacity: true) }
        restarts = 0
        try startEngine()
    }

    func stop() -> [Float] {
        stopEngine()
        var recorded = lock.withLock { samples }
        for i in 0..<min(silencedSamples, recorded.count) { recorded[i] = 0 }
        return recorded
    }

    // A new engine for every recording, dropped when it ends. One kept engine went stale when headphones came or
    // went between dictations, and every later start failed until VVin was restarted. A fresh one always opens the
    // current microphone, and between dictations no microphone is held open, so Bluetooth headphones can go back
    // to their high-quality mode.
    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        // A format with no sample rate or channels makes installTap throw an Objective-C exception, which Swift
        // can't catch.
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: whisperFormat) else { throw Failure.noMicrophone }
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [unowned self] buffer, _ in
            let chunk = convert(buffer, with: converter)
            lock.withLock {
                samples.append(contentsOf: chunk)
                lastAudio = Date()
            }
            reportLevels(of: chunk)
        }
        // Plugging in or taking off headphones, or a Bluetooth headset switching to its microphone mode, stops the
        // engine without a word. Recording carries on in a new engine on the new devices.
        deviceObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [unowned self] _ in
            restartEngine()
        }
        lock.withLock { lastAudio = Date() }
        // Switching off Bluetooth headphones mid-dictation stopped the audio without any change notice, and the
        // rest of the dictation was lost. Audio that stops coming is treated as a device change too.
        let watchdog = Timer(timeInterval: 0.5, repeats: true) { [unowned self] _ in
            guard Date().timeIntervalSince(lock.withLock { lastAudio }) > 2 else { return }
            EventLog.write("no audio for 2 s, reopening the microphone")
            restartEngine()
        }
        RunLoop.main.add(watchdog, forMode: .common)
        self.watchdog = watchdog
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            stopWatching()
            throw error
        }
        self.engine = engine
    }

    private func restartEngine() {
        guard self.engine != nil else { return }
        stopEngine()
        // If every new engine set off another change, this would restart forever.
        restarts += 1
        guard restarts <= 5 else {
            onDeviceChange?(Failure.noMicrophone)
            return
        }
        do {
            try startEngine()
            onDeviceChange?(nil)
        } catch {
            onDeviceChange?(error)
        }
    }

    private func stopWatching() {
        if let deviceObserver { NotificationCenter.default.removeObserver(deviceObserver) }
        deviceObserver = nil
        watchdog?.invalidate()
        watchdog = nil
    }

    private func stopEngine() {
        stopWatching()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    // Microphones deliver audio in blocks of up to a quarter second (Bluetooth headsets the longest), which made
    // the waveform lag. Each block is split into 50 ms levels, handed out at the pace they were spoken.
    private func reportLevels(of chunk: [Float]) {
        let slice = Int(whisperFormat.sampleRate * 0.05)
        for (index, start) in stride(from: 0, to: chunk.count, by: slice).enumerated() {
            let part = chunk[start..<min(start + slice, chunk.count)]
            let rms = sqrt(part.reduce(0) { $0 + $1 * $1 } / Float(part.count))
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 0.05) { [weak self] in self?.onLevel?(rms) }
        }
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
