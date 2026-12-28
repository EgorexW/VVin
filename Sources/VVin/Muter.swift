import AudioToolbox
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

// Turns the output down to a share of its current volume while dictating, for music he wants to keep hearing, and back
// to exactly where it was afterwards. Uses the same value as the macOS volume slider: some outputs report a
// fixed 0 dB whatever the slider says (his Katana, 2026-12-28), which made the volume land on one level and
// then jump to full. Both ways are faded: quickly down, so it's quiet before he speaks, gently up.
final class Lowerer {
    // On his Katana at full volume this lands on the level he heard on 2026-12-28 and found right (16 dB down). A
    // fixed 60% did nothing on the MacBook's speakers, whose slider he keeps lower; there this share is 13 dB
    // down from half volume, which is about what a dictation with music came out short of.
    private static let share: Float32 = 0.6
    private static let downSeconds = 0.15
    private static let upSeconds = 0.6
    private static let step = 0.02

    private var original: (device: AudioDeviceID, volume: Float32)?
    private var fade: Timer?

    // Returns the volume before and during the dictation, or nil if this output's volume can't be set.
    func lower() -> (from: Float32, to: Float32)? {
        fade?.invalidate()
        if original == nil {
            let device = Self.defaultOutputDevice()
            guard let volume = Self.volume(device) else { return nil }
            original = (device, volume)
        }
        guard let original else { return nil }
        let target = original.volume * Self.share
        fadeTo(target, over: Self.downSeconds, then: nil)
        return (original.volume, target)
    }

    func restore() {
        guard let original else { return }
        fadeTo(original.volume, over: Self.upSeconds) { [self] in self.original = nil }
    }

    private func fadeTo(_ target: Float32, over seconds: TimeInterval, then: (() -> Void)?) {
        fade?.invalidate()
        guard let device = original?.device, let start = Self.volume(device) else { return }
        let steps = max(1, Int(seconds / Self.step))
        var done = 0
        fade = Timer.scheduledTimer(withTimeInterval: Self.step, repeats: true) { [self] timer in
            done += 1
            Self.setVolume(device, start + (target - start) * Float32(done) / Float32(steps))
            if done >= steps {
                timer.invalidate()
                fade = nil
                then?()
            }
        }
    }

    private static var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain
    )

    private static func volume(_ device: AudioDeviceID) -> Float32? {
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(device, &address),
              AudioObjectIsPropertySettable(device, &address, &settable) == noErr, settable.boolValue,
              AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func setVolume(_ device: AudioDeviceID, _ value: Float32) {
        var value = value
        _ = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    private static func defaultOutputDevice() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }
}
