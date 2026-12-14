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
