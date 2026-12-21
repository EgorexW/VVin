import CoreAudio
import Foundation

enum AudioRoute {
    // While a Bluetooth headset's microphone is open, the headset drops into its call mode and its output runs at
    // 16 kHz. It takes about two seconds after the microphone closes to come back, and music resumed before that
    // plays in call quality. The output's sample rate shows when it's back.
    static func whenOutputAtFullQuality(_ then: @escaping () -> Void) {
        let started = Date()
        func check() {
            let device = defaultOutputDevice()
            let waited = Date().timeIntervalSince(started)
            guard isBluetooth(device), sampleRate(device) < 44_100, waited < 4 else {
                if waited > 0 { EventLog.write(String(format: "headphones back to full quality after %.1f s", waited)) }
                // The switch is heard a moment after the rate changes.
                DispatchQueue.main.asyncAfter(deadline: .now() + (waited > 0 ? 0.3 : 0), execute: then)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: check)
        }
        check()
    }

    private static func defaultOutputDevice() -> AudioDeviceID {
        property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0))
    }

    private static func isBluetooth(_ device: AudioDeviceID) -> Bool {
        let transport = property(device, kAudioDevicePropertyTransportType, UInt32(0))
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func sampleRate(_ device: AudioDeviceID) -> Float64 {
        property(device, kAudioDevicePropertyNominalSampleRate, Float64(0))
    }

    private static func property<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ fallback: T) -> T {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : fallback
    }
}
