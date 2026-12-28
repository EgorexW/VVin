import AppKit

// One keyboard tap for all the shortcuts. ⌘Esc and ⌘⇧V are only swallowed when they did something,
// so they keep working everywhere else.
final class Hotkeys {
    static let dictationKey: Int64 = 96  // F5, which the MacBook mic key is remapped to
    private static let escapeKey: Int64 = 53
    private static let vKey: Int64 = 9

    // The time is when the key actually moved, in seconds since startup, which can be well before the
    // callback runs if the app was busy.
    var onDictationKey: (_ isDown: Bool, _ asNote: Bool, _ time: TimeInterval) -> Void = { _, _, _ in }
    var onEscape: () -> Bool = { false }
    var onPasteLast: () -> Bool = { false }

    private var tap: CFMachPort?

    func start() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                Unmanaged<Hotkeys>.fromOpaque(refcon!).takeUnretainedValue().handle(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            CGEvent.tapEnable(tap: tap!, enable: true)
            EventLog.write(type == .tapDisabledByTimeout ? "key tap re-enabled after timeout" : "key tap re-enabled after user input")
            return Unmanaged.passUnretained(event)
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        let isDown = type == .keyDown

        switch key {
        // A release counts whatever modifiers are held by then, or push-to-talk would stay on after a stray ⌘.
        // ⇧ with the key, when starting or ending, keeps the dictation as a note instead of pasting it.
        case Self.dictationKey where modifiers.isEmpty || modifiers == .maskShift || !isDown:
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                onDictationKey(isDown, modifiers == .maskShift, NSEvent(cgEvent: event)?.timestamp ?? ProcessInfo.processInfo.systemUptime)
            }
            return nil
        case Self.escapeKey where isDown && modifiers == .maskCommand:
            if onEscape() { return nil }
        case Self.vKey where isDown && modifiers == [.maskCommand, .maskShift]:
            if onPasteLast() { return nil }
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }
}

enum MicKey {
    // The MacBook mic key sends a consumer-page code that apps can't bind; this turns it into plain F5.
    // hidutil mappings reset on reboot, so the app reapplies it at every launch, and removes it on quit so the
    // key goes back to system dictation. Other remappings already set are kept.
    private static let micKey: UInt64 = 0xC000000CF
    private static let f5: UInt64 = 0x70000003E

    static func remapToF5() {
        set(otherMappings() + [(micKey, f5)])
    }

    static func restore() {
        set(otherMappings())
    }

    private static func otherMappings() -> [(UInt64, UInt64)] {
        let output = hidutil(["property", "--get", "UserKeyMapping"])
        let pairs = output.matches(of: #/Dst = (\d+);\s*HIDKeyboardModifierMappingSrc = (\d+);/#).map { (UInt64($0.output.2)!, UInt64($0.output.1)!) }
        var seen = Set<UInt64>()
        return pairs.filter { $0.0 != micKey && seen.insert($0.0).inserted }
    }

    private static func set(_ mappings: [(UInt64, UInt64)]) {
        let entries = mappings.map { #"{"HIDKeyboardModifierMappingSrc":\#($0.0),"HIDKeyboardModifierMappingDst":\#($0.1)}"# }
        _ = hidutil(["property", "--set", #"{"UserKeyMapping":[\#(entries.joined(separator: ","))]}"#])
    }

    private static func hidutil(_ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try! process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if process.terminationStatus != 0 { NSLog("VVin: hidutil \(arguments) failed with status \(process.terminationStatus)") }
        return output
    }
}
