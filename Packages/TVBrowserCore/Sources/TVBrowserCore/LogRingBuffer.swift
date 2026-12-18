import Foundation

public enum LogLevel: String, Codable, CaseIterable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"

    public var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warn: return 2
        case .error: return 3
        }
    }
}

public struct LogEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UInt64
    public let timestamp: String
    public let level: LogLevel
    public let category: String
    public let message: String

    public init(id: UInt64, timestamp: String, level: LogLevel, category: String, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }

    public var plainLine: String {
        "[\(timestamp)] [\(level.rawValue)] [\(category)] \(message)"
    }
}

public final class LogRingBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var entries: [LogEntry] = []
    private var nextID: UInt64 = 1

    public init(capacity: Int = 2000) {
        self.capacity = max(50, capacity)
        self.entries.reserveCapacity(min(capacity, 512))
    }

    @discardableResult
    public func append(level: LogLevel, category: String, message: String, date: Date = Date()) -> LogEntry {
        let cleanCategory = category.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let sanitizedMessage = message
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " | ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let ts = Self.formatTimestamp(date)

        lock.lock()
        defer { lock.unlock() }

        let entry = LogEntry(
            id: nextID,
            timestamp: ts,
            level: level,
            category: cleanCategory.isEmpty ? "APP" : cleanCategory,
            message: sanitizedMessage
        )
        nextID &+= 1
        entries.append(entry)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        return entry
    }

    public func snapshot(
        minLevel: LogLevel? = nil,
        category: String? = nil,
        contains query: String? = nil,
        limit: Int? = nil
    ) -> [LogEntry] {
        lock.lock()
        let copy = entries
        lock.unlock()

        let normalizedCategory = category?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let normalizedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var filtered = copy.filter { entry in
            if let minLevel, entry.level.rank < minLevel.rank {
                return false
            }
            if let normalizedCategory, !normalizedCategory.isEmpty, entry.category != normalizedCategory {
                return false
            }
            if let normalizedQuery, !normalizedQuery.isEmpty {
                let hay = "\(entry.category) \(entry.message)".lowercased()
                if !hay.contains(normalizedQuery) {
                    return false
                }
            }
            return true
        }

        if let limit, limit > 0, filtered.count > limit {
            filtered = Array(filtered.suffix(limit))
        }
        return filtered
    }

    public func clear() {
        lock.lock()
        entries.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }

    public static func sseFrame(for entry: LogEntry) -> Data {
        let encoder = JSONEncoder()
        let jsonString: String
        if let data = try? encoder.encode(entry), let s = String(data: data, encoding: .utf8) {
            jsonString = s
        } else {
            jsonString = "{\"id\":\(entry.id),\"level\":\"\(entry.level.rawValue)\",\"category\":\"\(entry.category)\",\"message\":\"\"}"
        }
        let payload = "id: \(entry.id)\nevent: log\ndata: \(jsonString)\n\n"
        return Data(payload.utf8)
    }

    public static func formatTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
