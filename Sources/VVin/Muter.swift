import CoreAudio

// Mutes the output while dictating and unmutes afterwards, but only if it was this app that muted it:
// a Mac that was already muted stays muted.
final class Muter {
    private var mutedDevice: AudioDeviceID?

    func mute() {
        let device = defaultOutputDevice()
        guard isMuted(device) == false else { return }
        if setMuted(true, device) { mutedDevice = device }
    }

    func restore() {
        guard let device = mutedDevice else { return }
        mutedDevice = nil
        _ = setMuted(false, device)
    }

    private func defaultOutputDevice() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }

    // Nil when the device has no mute switch (some HDMI and USB outputs).
    private func isMuted(_ device: AudioDeviceID) -> Bool? {
        var address = muteAddress
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private func setMuted(_ muted: Bool, _ device: AudioDeviceID) -> Bool {
        var address = muteAddress
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private var muteAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
}

// Turns the output down by a fixed amount while dictating and back up afterwards, for music he wants to keep
// hearing. Works in decibels, so the step sounds the same at any volume; many outputs only have per-channel
// volume, so each element that has one is lowered and put back to exactly what it was.
final class Lowerer {
    static let decibels: Float32 = 15
    private var lowered: [(AudioDeviceID, UInt32, Float32)] = []

    func lower() {
        guard lowered.isEmpty else { return }
        let device = Self.defaultOutputDevice()
        for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
            var address = Self.volumeAddress(element)
            var settable: DarwinBoolean = false
            guard AudioObjectHasProperty(device, &address),
                  AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue else { continue }
            var value: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { continue }
            var quieter = value - Self.decibels
            if AudioObjectSetPropertyData(device, &address, 0, nil, size, &quieter) == noErr {
                lowered.append((device, element, value))
            }
            // A main volume covers every channel; going on would lower them twice.
            if element == kAudioObjectPropertyElementMain, !lowered.isEmpty { break }
        }
    }

    func restore() {
        for (device, element, value) in lowered {
            var address = Self.volumeAddress(element)
            var original = value
            _ = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &original)
        }
        lowered = []
    }

    private static func volumeAddress(_ element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeDecibels, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    private static func defaultOutputDevice() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }
}
