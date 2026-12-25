import AppKit

// Everything VVin keeps lives in its Application Support folder, like any Mac app's data.
enum Paths {
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VVin")
    private static let models = support.appendingPathComponent("Models")
    static let model = models.appendingPathComponent("ggml-large-v3-turbo-q5_0.bin").path
    static let vadModel = models.appendingPathComponent("ggml-silero-v5.1.2.bin").path
    static let modelName = "Whisper Large v3 Turbo"
    // check.sh points this at a fixed copy, so the reference doesn't move whenever his own list changes.
    static let dictionary = ProcessInfo.processInfo.environment["VVIN_DICTIONARY"].map { URL(fileURLWithPath: $0) }
        ?? support.appendingPathComponent("Dictionary.txt")
    static let notes = support.appendingPathComponent("Notes.json")
}

func memoryFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return Double(info.phys_footprint) / 1_048_576
}

// `VVin --transcribe a.wav b.wav` runs the same engine on files, for testing without a microphone.
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--transcribe" {
    var clock = Date()
    let transcriber = Transcriber(modelPath: Paths.model, vadModelPath: Paths.vadModel)
    print(String(format: "model loaded in %.2fs, memory %.0f MB", Date().timeIntervalSince(clock), memoryFootprintMB()))
    for path in CommandLine.arguments.dropFirst(2) {
        let samples = try loadSamples(from: URL(fileURLWithPath: path))
        clock = Date()
        let result = transcriber.transcribe(samples)
        print(String(format: "\n%@ (%.1fs audio, %@, transcribed in %.2fs, memory %.0f MB):\n%@", path, Double(samples.count) / 16_000, result.language + (result.switchedLanguage ? " after a switch" : ""), Date().timeIntervalSince(clock), memoryFootprintMB(), result.text))
        let checked = Date()
        if transcriber.switchedToPolish(samples, from: result.language), let fixed = transcriber.transcribeByLanguage(samples) {
            print(String(format: "switched language partway (checked in %.2fs), as %@:\n%@", Date().timeIntervalSince(checked), fixed.language, fixed.text))
        } else if result.language == "en" {
            print(String(format: "no switch (checked in %.2fs)", Date().timeIntervalSince(checked)))
        }
        if let confidence = result.confidence { print(String(format: "confidence %.2f, unsure: %@", confidence, result.unsureWords.joined(separator: " "))) }
    }
    transcriber.close()
    exit(0)
}

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
// A menu bar app has no menu bar of its own, so without this ⌘V, ⌘C, ⌘A and ⌘Z do nothing in its text fields.
let editMenu = NSMenu(title: "Edit")
editMenu.items = [
    NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
    NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"),
    NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
    NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
    NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
    NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
]
let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
editItem.submenu = editMenu
app.mainMenu = NSMenu()
app.mainMenu!.addItem(editItem)
// A plain kill (build.sh, logout) goes through the normal quit, so the Mac gets unmuted and the mic key handed back.
signal(SIGTERM, SIG_IGN)
let terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminationSignal.setEventHandler { app.terminate(nil) }
terminationSignal.resume()
app.run()
