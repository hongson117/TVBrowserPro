import Foundation

public final class PersistenceStore {
    public let baseDirectory: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let maxHistoryCount: Int

    public init(baseDirectory: URL, maxHistoryCount: Int = 500, fileManager: FileManager = .default) {
        self.baseDirectory = baseDirectory
        self.maxHistoryCount = max(50, maxHistoryCount)
        self.fileManager = fileManager

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }

    public func loadBookmarks() -> [BookmarkItem] {
        guard let items: [BookmarkItem] = readJSON(fileName: "bookmarks.json"), !items.isEmpty else {
            return BookmarkItem.defaults
        }
        return items
    }

    public func saveBookmarks(_ bookmarks: [BookmarkItem]) {
        writeJSON(bookmarks, fileName: "bookmarks.json")
    }

    public func loadHistory() -> [HistoryEntry] {
        readJSON(fileName: "history.json") ?? []
    }

    public func saveHistory(_ history: [HistoryEntry]) {
        let bounded = Array(history.prefix(maxHistoryCount))
        writeJSON(bounded, fileName: "history.json")
    }

    public func recordVisit(title: String, urlString: String, existing: [HistoryEntry]) -> [HistoryEntry] {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, trimmedURL != "about:blank" else { return existing }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? URLResolver.displayAddress(for: trimmedURL)
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        var updated = existing.filter { $0.urlString.caseInsensitiveCompare(trimmedURL) != .orderedSame }
        updated.insert(HistoryEntry(title: cleanTitle, urlString: trimmedURL, visitedAt: Date()), at: 0)
        if updated.count > maxHistoryCount {
            updated = Array(updated.prefix(maxHistoryCount))
        }
        saveHistory(updated)
        return updated
    }

    public func loadSettings() -> BrowserSettings {
        readJSON(fileName: "settings.json") ?? BrowserSettings()
    }

    public func saveSettings(_ settings: BrowserSettings) {
        writeJSON(settings, fileName: "settings.json")
    }

    public func loadSession() -> SessionSnapshot? {
        readJSON(fileName: "session.json")
    }

    public func saveSession(_ snapshot: SessionSnapshot) {
        writeJSON(snapshot, fileName: "session.json")
    }

    private func readJSON<T: Decodable>(fileName: String) -> T? {
        let url = baseDirectory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    private func writeJSON<T: Encodable>(_ value: T, fileName: String) {
        try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        let url = baseDirectory.appendingPathComponent(fileName)
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
