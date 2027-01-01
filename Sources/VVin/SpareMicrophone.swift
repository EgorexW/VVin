import AppKit
import AVFoundation
import CoreAudio

// While another app is in a call, macOS can hand AVAudioEngine pure zeros from the same microphone: two dictations
// during a Discord call came out empty on 2027-01-01. Reading the device through Core Audio still works then, so
// during a call it is recorded that way too, and used only where the engine got nothing.
final class SpareMicrophone {
    // Without the processing the engine applies, the MacBook's microphone is about 30 dB quieter (his voice at -56 dB
    // instead of -27, 2027-01-01): too quiet to move the waveform. Other microphones come at their own level.
    private static let builtInGain: Float = 32

    private let queue = DispatchQueue(label: "vvin.spare-microphone")
    private let device = AudioRoute.defaultInputDevice()
    private var procedure: AudioDeviceIOProcID?

    // Chunks arrive on a background queue, as 16 kHz mono.
    init?(onChunk: @escaping ([Float]) -> Void) {
        let rate = AudioRoute.sampleRate(device)
        guard rate > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: whisperFormat) else { return nil }
        let gain = AudioRoute.isBuiltIn(device) ? Self.builtInGain : 1
        let status = AudioDeviceCreateIOProcIDWithBlock(&procedure, device, queue) { _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let first = buffers.first(where: { $0.mData != nil && $0.mNumberChannels > 0 }) else { return }
            // The MacBook's microphone has three channels; one is enough for speech.
            let stride = Int(first.mNumberChannels)
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / stride
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
            let source = first.mData!.assumingMemoryBound(to: Float.self)
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { buffer.floatChannelData![0][i] = min(max(source[i * stride] * gain, -1), 1) }
            onChunk(convert(buffer, with: converter))
        }
        guard status == noErr, let procedure else { return nil }
        guard AudioDeviceStart(device, procedure) == noErr else {
            AudioDeviceDestroyIOProcID(device, procedure)
            return nil
        }
    }

    func close() {
        guard let procedure else { return }
        AudioDeviceStop(device, procedure)
        AudioDeviceDestroyIOProcID(device, procedure)
        self.procedure = nil
        // Waits for a chunk being handled, so none arrives after this.
        queue.sync {}
    }

    // The name of another app recording right now, e.g. Discord in a call.
    static func otherAppRecording() -> String? {
        for process in AudioRoute.audioProcesses() where AudioRoute.isRecording(process) {
            guard let pid = AudioRoute.pid(process), pid != getpid() else { continue }
            guard let name = NSRunningApplication(processIdentifier: pid)?.localizedName else { return "another app" }
            // Web-based apps record from a helper: "Discord Graphics and Media", "Google Chrome Helper".
            return [" Graphics and Media", " Helper"].reduce(name) { $0.components(separatedBy: $1)[0] }
        }
        return nil
    }

    // What the engine recorded, with the spare put in where the engine got only zeros up to the end. Zeros alone
    // are normal, since Voice Isolation blanks pauses (up to 3 s on his recordings), so a short run is left alone
    // unless there is nothing else in the recording.
    static func fill(_ recorded: [Float], from spare: [Float]) -> [Float]? {
        let heard = (recorded.lastIndex { $0 != 0 } ?? -1) + 1
        let missing = recorded.count - heard
        guard missing > 0, heard == 0 || Double(missing) > 4 * whisperFormat.sampleRate, spare.count > heard,
              spare[heard...].contains(where: { $0 != 0 }) else { return nil }
        return Array(recorded[..<heard]) + Array(spare[heard...])
    }
}
