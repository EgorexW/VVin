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
// volume, so each element that has one is lowered and put back to exactly what it was. Both ways are faded,
// since the jump back up was jarring (2026-12-28): quickly down, so it's quiet before he speaks, gently up.
final class Lowerer {
    static let decibels: Float32 = 15
    private static let downSeconds = 0.15
    private static let upSeconds = 0.6
    private static let step = 0.02

    // The level each element had before VVin touched it, kept until it is fully back there.
    private var original: [(AudioDeviceID, UInt32, Float32)] = []
    private var fade: Timer?

    func lower() {
        fade?.invalidate()
        if original.isEmpty {
            let device = Self.defaultOutputDevice()
            for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
                guard Self.isSettable(device, element), let value = Self.volume(device, element) else { continue }
                original.append((device, element, value))
                // A main volume covers every channel; going on would lower them twice.
                if element == kAudioObjectPropertyElementMain { break }
            }
        }
        fadeTo(offset: -Self.decibels, over: Self.downSeconds, then: nil)
    }

    func restore() {
        guard !original.isEmpty else { return }
        fadeTo(offset: 0, over: Self.upSeconds) { [self] in original = [] }
    }

    // Moves every element from where it is now to its original level plus the offset, in small steps.
    private func fadeTo(offset: Float32, over seconds: TimeInterval, then: (() -> Void)?) {
        fade?.invalidate()
        let targets = original.map { ($0.0, $0.1, $0.2 + offset) }
        let starts = targets.map { Self.volume($0.0, $0.1) ?? $0.2 }
        let steps = max(1, Int(seconds / Self.step))
        var done = 0
        fade = Timer.scheduledTimer(withTimeInterval: Self.step, repeats: true) { [self] timer in
            done += 1
            let progress = Float32(done) / Float32(steps)
            for (index, (device, element, target)) in targets.enumerated() {
                Self.setVolume(device, element, starts[index] + (target - starts[index]) * progress)
            }
            if done >= steps {
                timer.invalidate()
                fade = nil
                then?()
            }
        }
    }

    private static func address(_ element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeDecibels, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    private static func isSettable(_ device: AudioDeviceID, _ element: UInt32) -> Bool {
        var address = address(element)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &address) && AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private static func volume(_ device: AudioDeviceID, _ element: UInt32) -> Float32? {
        var address = address(element)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func setVolume(_ device: AudioDeviceID, _ element: UInt32, _ value: Float32) {
        var address = address(element)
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
