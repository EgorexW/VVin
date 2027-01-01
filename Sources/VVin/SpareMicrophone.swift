import AppKit
import AVFoundation
import CoreAudio

// While another app is in a call, macOS can hand AVAudioEngine pure zeros from the same microphone: two dictations
// during a Discord call came out empty on 2027-01-01. So during a call the microphone is also recorded in other
// ways, used only where the engine got nothing.
final class SpareMicrophone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    enum Route: String, CaseIterable { case device = "Core Audio", session = "capture session" }

    let route: Route
    private let onChunk: ([Float]) -> Void
    private let queue = DispatchQueue(label: "vvin.spare-microphone")
    // Starting and stopping the session happen here in order, so a quick tap can't stop it before it has started.
    private let control = DispatchQueue(label: "vvin.spare-microphone.control")
    private var device = AudioDeviceID(0)
    private var procedure: AudioDeviceIOProcID?
    private var session: AVCaptureSession?

    // Chunks arrive on a background queue, as 16 kHz mono.
    init?(_ route: Route, onChunk: @escaping ([Float]) -> Void) {
        self.route = route
        self.onChunk = onChunk
        super.init()
        guard route == .device ? openDevice() : openSession() else { return nil }
    }

    func close() {
        if let procedure {
            AudioDeviceStop(device, procedure)
            AudioDeviceDestroyIOProcID(device, procedure)
        }
        procedure = nil
        if let session { control.sync { session.stopRunning() } }
        session = nil
        // Waits for a chunk being handled, so none arrives after this.
        queue.sync {}
    }

    private func openDevice() -> Bool {
        device = AudioRoute.defaultInputDevice()
        let rate = AudioRoute.sampleRate(device)
        guard rate > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: whisperFormat) else { return false }
        let status = AudioDeviceCreateIOProcIDWithBlock(&procedure, device, queue) { [unowned self] _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let first = buffers.first(where: { $0.mData != nil && $0.mNumberChannels > 0 }) else { return }
            // The MacBook's microphone has three channels; one is enough for speech.
            let stride = Int(first.mNumberChannels)
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / stride
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
            let source = first.mData!.assumingMemoryBound(to: Float.self)
            buffer.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames { buffer.floatChannelData![0][i] = source[i * stride] }
            onChunk(convert(buffer, with: converter))
        }
        guard status == noErr, let procedure else { return false }
        guard AudioDeviceStart(device, procedure) == noErr else {
            AudioDeviceDestroyIOProcID(device, procedure)
            self.procedure = nil
            return false
        }
        return true
    }

    private func openSession() -> Bool {
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        guard let microphone = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: microphone),
              session.canAddInput(input), session.canAddOutput(output) else { return false }
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: whisperFormat.sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        session.addInput(input)
        session.addOutput(output)
        self.session = session
        // Takes a few hundred milliseconds, which would hold up the key and the pill.
        control.async { session.startRunning() }
        return true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var chunk = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size)
        let status = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        if status == kCMBlockBufferNoErr { onChunk(chunk) }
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
