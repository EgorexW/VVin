import Foundation

// Dictations kept instead of pasted, so he can dictate several thoughts while reading and paste them together
// later. Saved on every change, so a restart or an update in between doesn't lose any.
enum Notes {
    struct Note: Codable {
        let recordedAt: Date
        var text: String
    }

    private(set) static var all: [Note] = load()

    static var joined: String { all.map(\.text).joined(separator: "\n\n") }

    static func add(_ text: String, recordedAt: Date) {
        all.append(Note(recordedAt: recordedAt, text: text))
        save()
    }

    // A language fix replaces the note it belongs to rather than adding a second version of it.
    static func replace(recordedAt: Date, with text: String) -> Bool {
        guard let index = all.firstIndex(where: { $0.recordedAt == recordedAt }) else { return false }
        all[index].text = text
        save()
        return true
    }

    static func clear() {
        all = []
        save()
    }

    private static func load() -> [Note] {
        guard let data = try? Data(contentsOf: Paths.notes) else { return [] }
        return (try? JSONDecoder().decode([Note].self, from: data)) ?? []
    }

    private static func save() {
        if all.isEmpty {
            try? FileManager.default.removeItem(at: Paths.notes)
        } else if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: Paths.notes, options: .atomic)
        }
    }
}
