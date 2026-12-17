import AVFoundation

// Two soft notes, rising when VVin starts listening and falling when it stops, so he knows without looking.
// Played like any app sound: silent when the Mac is muted, at whatever volume he has set.
enum Chime {
    static let duration = 0.2

    private static let low = 587.33  // D5
    private static let high = 880.0  // A5
    private static let startPlayer = player(first: low, second: high)
    private static let stopPlayer = player(first: high, second: low)

    static func start() { play(startPlayer) }
    static func stop() { play(stopPlayer) }

    private static func play(_ player: AVAudioPlayer?) {
        player?.currentTime = 0
        player?.play()
    }

    private static func player(first: Double, second: Double) -> AVAudioPlayer? {
        let rate = 44_100.0
        var samples = [Float](repeating: 0, count: Int(rate * duration))
        for (frequency, onset) in [(first, 0.0), (second, 0.075)] {
            for i in Int(onset * rate)..<samples.count {
                let t = Double(i) / rate - onset
                // A few milliseconds of fade-in avoids a click; the quick decay makes it a tap rather than a beep.
                let envelope = min(1, t / 0.004) * exp(-t * 28)
                let tone = sin(2 * .pi * frequency * t) + 0.25 * sin(4 * .pi * frequency * t)
                samples[i] += Float(0.22 * envelope * tone)
            }
        }
        return try? AVAudioPlayer(data: wav(samples, rate: Int(rate)))
    }

    private static func wav(_ samples: [Float], rate: Int) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + bytes))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(bytes))
        for sample in samples { append(Int16(max(-1, min(1, sample)) * Float(Int16.max))) }
        return data
    }
}
