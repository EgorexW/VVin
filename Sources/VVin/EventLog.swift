import Foundation

// A plain record of key presses and dictation steps, so a dictation that cuts off or a hotkey that stops
// responding can be traced afterwards. Kept small: past 1 MB only the newer half is kept.
enum EventLog {
    private static let url = Paths.support.appendingPathComponent("events.log")
    private static let queue = DispatchQueue(label: "VVin.EventLog")
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static func write(_ event: String) {
        let line = "\(stamp.string(from: Date())) \(event)\n"
        queue.async {
            guard let handle = try? FileHandle(forWritingTo: url) else {
                try? line.write(to: url, atomically: false, encoding: .utf8)
                return
            }
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        }
    }

    static func trim() {
        queue.async {
            guard let data = try? Data(contentsOf: url), data.count > 1_000_000 else { return }
            let half = data.suffix(500_000)
            let start = half.firstIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? half.startIndex
            try? half[start...].write(to: url)
        }
    }
}
