import Foundation

struct DictationEntry: Identifiable, Equatable {
    let id: UUID
    let text: String
    let date: Date

    init(id: UUID = UUID(), text: String, date: Date = Date()) {
        self.id = id
        self.text = text
        self.date = date
    }

    var preview: String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ")
        if oneLine.count <= 50 { return oneLine }
        return String(oneLine.prefix(49)) + "…"
    }
}

/// Keeps the most recent dictations in memory (never written to disk).
final class HistoryStore {
    private(set) var entries: [DictationEntry] = []
    private let limit: Int

    init(limit: Int = 10) {
        self.limit = limit
    }

    func add(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        entries.insert(DictationEntry(text: trimmed), at: 0)
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
    }

    func clear() {
        entries.removeAll()
    }
}
