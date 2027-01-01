import CoreAudio
import Foundation

// Where sound was coming out and how loud when a dictation started, to learn how loud music gets at the microphone.
struct AudioOutput {
    let device: String
    // The macOS volume slider, 0 to 1, before VVin changed it; nil when this output has none.
    let volume: Float?
}

enum AudioRoute {
    // While a Bluetooth headset's microphone is open, the headset drops into its call mode and its output runs at
    // 16 kHz. It takes about two seconds after the microphone closes to come back, and music resumed before that
    // plays in call quality. The output's sample rate shows when it's back.
    static func whenOutputAtFullQuality(_ then: @escaping () -> Void) {
        let started = Date()
        func waiting() -> Bool {
            let device = defaultOutputDevice()
            return isBluetooth(device) && sampleRate(device) < 44_100 && Date().timeIntervalSince(started) < 4
        }
        guard waiting() else { return then() }
        func check() {
            guard waiting() else {
                EventLog.write(String(format: "headphones back to full quality after %.1f s", Date().timeIntervalSince(started)))
                // The switch is heard a moment after the rate changes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: then)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: check)
        }
        check()
    }

    static func defaultOutputDevice() -> AudioDeviceID {
        property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0))
    }

    static func defaultInputDevice() -> AudioDeviceID {
        property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, AudioDeviceID(0))
    }

    // Every process that has opened audio, as Core Audio objects.
    static func audioProcesses() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return [] }
        return Array(processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func isRecording(_ process: AudioObjectID) -> Bool {
        property(process, kAudioProcessPropertyIsRunningInput, UInt32(0)) != 0
    }

    static func pid(_ process: AudioObjectID) -> pid_t? {
        let pid = property(process, kAudioProcessPropertyPID, pid_t(-1))
        return pid > 0 ? pid : nil
    }

    static func name(_ device: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let name else { return "unknown output" }
        return name.takeRetainedValue() as String
    }

    static func isBuiltIn(_ device: AudioDeviceID) -> Bool {
        property(device, kAudioDevicePropertyTransportType, UInt32(0)) == kAudioDeviceTransportTypeBuiltIn
    }

    private static func isBluetooth(_ device: AudioDeviceID) -> Bool {
        let transport = property(device, kAudioDevicePropertyTransportType, UInt32(0))
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    static func sampleRate(_ device: AudioDeviceID) -> Float64 {
        property(device, kAudioDevicePropertyNominalSampleRate, Float64(0))
    }

    private static func property<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ fallback: T) -> T {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : fallback
    }
}
