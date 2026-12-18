import Foundation

public enum SearchEngine: String, Codable, CaseIterable, Sendable {
    case google
    case duckDuckGo
    case bing

    public var displayName: String {
        switch self {
        case .google: return "Google"
        case .duckDuckGo: return "DuckDuckGo"
        case .bing: return "Bing"
        }
    }

    public func searchURL(for query: String) -> URL {
        var components: URLComponents
        switch self {
        case .google:
            components = URLComponents(string: "https://www.google.com/search")!
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        case .duckDuckGo:
            components = URLComponents(string: "https://duckduckgo.com/")!
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        case .bing:
            components = URLComponents(string: "https://www.bing.com/search")!
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        }
        return components.url ?? URL(string: "https://www.google.com")!
    }
}

public enum UserAgentProfile: String, Codable, CaseIterable, Sendable {
    case desktopSafari
    case ipadSafari
    case mobileSafari

    public var displayName: String {
        switch self {
        case .desktopSafari: return "Desktop (macOS Safari)"
        case .ipadSafari: return "Tablet (iPadOS Safari)"
        case .mobileSafari: return "Mobile (iOS Safari)"
        }
    }

    public var userAgentString: String {
        switch self {
        case .desktopSafari:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15"
        case .ipadSafari:
            return "Mozilla/5.0 (iPad; CPU OS 18_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Mobile/15E148 Safari/604.1"
        case .mobileSafari:
            return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Mobile/15E148 Safari/604.1"
        }
    }
}

public enum CursorMode: String, Codable, CaseIterable, Sendable {
    case smart
    case cursor
    case scroll

    public var displayName: String {
        switch self {
        case .smart: return "Smart D-Pad"
        case .cursor: return "Chuột tự do"
        case .scroll: return "Cuộn trang"
        }
    }

    public var nextMode: CursorMode {
        switch self {
        case .smart: return .cursor
        case .cursor: return .scroll
        case .scroll: return .smart
        }
    }
}

public struct TabRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var urlString: String
    public var isHome: Bool
    public var lastAccessedAt: Date

    public init(
        id: UUID = UUID(),
        title: String = "Home",
        urlString: String = "",
        isHome: Bool = true,
        lastAccessedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.isHome = isHome
        self.lastAccessedAt = lastAccessedAt
    }
}

public struct BookmarkItem: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var urlString: String
    public var accentHex: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        urlString: String,
        accentHex: String = "#3B82F6",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.accentHex = accentHex
        self.createdAt = createdAt
    }

    public var hostDisplay: String {
        URL(string: urlString)?.host?.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression) ?? urlString
    }

    public var badgeGlyph: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "W" }
        return String(first).uppercased()
    }

    public static var defaults: [BookmarkItem] {
        [
            BookmarkItem(title: "Google", urlString: "https://www.google.com", accentHex: "#4285F4"),
            BookmarkItem(title: "YouTube", urlString: "https://www.youtube.com", accentHex: "#FF0033"),
            BookmarkItem(title: "NguonC Phim Lẻ", urlString: "https://phim.nguonc.com/danh-sach/phim-le", accentHex: "#F97316"),
            BookmarkItem(title: "TikTok", urlString: "https://www.tiktok.com", accentHex: "#EE1D52"),
            BookmarkItem(title: "GitHub", urlString: "https://github.com", accentHex: "#6E40C9"),
            BookmarkItem(title: "VnExpress", urlString: "https://vnexpress.net", accentHex: "#9F224E"),
            BookmarkItem(title: "Wikipedia", urlString: "https://www.wikipedia.org", accentHex: "#475569"),
            BookmarkItem(title: "Vimeo", urlString: "https://vimeo.com", accentHex: "#1AB7EA")
        ]
    }
}

public struct HistoryEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var urlString: String
    public var visitedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        urlString: String,
        visitedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.visitedAt = visitedAt
    }

    public var hostDisplay: String {
        URL(string: urlString)?.host?.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression) ?? urlString
    }
}

public struct BrowserSettings: Codable, Equatable, Sendable {
    public var searchEngine: SearchEngine
    public var userAgentProfile: UserAgentProfile
    public var adBlockerEnabled: Bool
    public var adBlockWhitelistedHosts: [String]
    public var preferNativeVideoPlayer: Bool
    public var tikTokAutoNextEnabled: Bool
    public var pageZoomPercent: Int
    public var cursorSensitivity: Double
    public var remoteServerEnabled: Bool
    public var diagnosticLogServerEnabled: Bool

    public init(
        searchEngine: SearchEngine = .google,
        userAgentProfile: UserAgentProfile = .desktopSafari,
        adBlockerEnabled: Bool = true,
        adBlockWhitelistedHosts: [String] = [],
        preferNativeVideoPlayer: Bool = true,
        tikTokAutoNextEnabled: Bool = true,
        pageZoomPercent: Int = 100,
        cursorSensitivity: Double = 1.0,
        remoteServerEnabled: Bool = true,
        diagnosticLogServerEnabled: Bool = true
    ) {
        self.searchEngine = searchEngine
        self.userAgentProfile = userAgentProfile
        self.adBlockerEnabled = adBlockerEnabled
        self.adBlockWhitelistedHosts = adBlockWhitelistedHosts
        self.preferNativeVideoPlayer = preferNativeVideoPlayer
        self.tikTokAutoNextEnabled = tikTokAutoNextEnabled
        self.pageZoomPercent = min(max(pageZoomPercent, 75), 150)
        self.cursorSensitivity = min(max(cursorSensitivity, 0.3), 2.0)
        self.remoteServerEnabled = remoteServerEnabled
        self.diagnosticLogServerEnabled = diagnosticLogServerEnabled
    }

    enum CodingKeys: String, CodingKey {
        case searchEngine, userAgentProfile, adBlockerEnabled, adBlockWhitelistedHosts
        case preferNativeVideoPlayer, tikTokAutoNextEnabled, pageZoomPercent, cursorSensitivity
        case remoteServerEnabled, diagnosticLogServerEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.searchEngine = try c.decodeIfPresent(SearchEngine.self, forKey: .searchEngine) ?? .google
        self.userAgentProfile = try c.decodeIfPresent(UserAgentProfile.self, forKey: .userAgentProfile) ?? .desktopSafari
        self.adBlockerEnabled = try c.decodeIfPresent(Bool.self, forKey: .adBlockerEnabled) ?? true
        self.adBlockWhitelistedHosts = try c.decodeIfPresent([String].self, forKey: .adBlockWhitelistedHosts) ?? []
        self.preferNativeVideoPlayer = try c.decodeIfPresent(Bool.self, forKey: .preferNativeVideoPlayer) ?? true
        self.tikTokAutoNextEnabled = try c.decodeIfPresent(Bool.self, forKey: .tikTokAutoNextEnabled) ?? true
        let zoom = try c.decodeIfPresent(Int.self, forKey: .pageZoomPercent) ?? 100
        self.pageZoomPercent = min(max(zoom, 75), 150)
        let sens = try c.decodeIfPresent(Double.self, forKey: .cursorSensitivity) ?? 1.0
        self.cursorSensitivity = min(max(sens, 0.3), 2.0)
        self.remoteServerEnabled = try c.decodeIfPresent(Bool.self, forKey: .remoteServerEnabled) ?? true
        self.diagnosticLogServerEnabled = try c.decodeIfPresent(Bool.self, forKey: .diagnosticLogServerEnabled) ?? true
    }
}

public struct SessionSnapshot: Codable, Equatable, Sendable {
    public var tabs: [TabRecord]
    public var activeTabID: UUID?

    public init(tabs: [TabRecord], activeTabID: UUID?) {
        self.tabs = tabs
        self.activeTabID = activeTabID
    }
}

public struct ActiveInputState: Codable, Equatable, Sendable {
    public var fieldID: String
    public var value: String
    public var placeholder: String
    public var inputType: String
    public var isFocused: Bool

    public init(
        fieldID: String = "",
        value: String = "",
        placeholder: String = "",
        inputType: String = "text",
        isFocused: Bool = false
    ) {
        self.fieldID = fieldID
        self.value = value
        self.placeholder = placeholder
        self.inputType = inputType
        self.isFocused = isFocused
    }
}

public struct SubtitleTrackCandidate: Codable, Equatable, Sendable {
    public let urlString: String
    public let label: String
    public let language: String
    public let isDefault: Bool

    public init(urlString: String, label: String, language: String, isDefault: Bool) {
        self.urlString = urlString
        self.label = label
        self.language = language
        self.isDefault = isDefault
    }
}

public struct MediaCandidate: Codable, Equatable, Sendable {
    public let urlString: String
    public let pageURLString: String
    public let kind: String
    public let source: String
    public let durationSeconds: Double
    public let currentTimeSeconds: Double
    public let subtitleTracks: [SubtitleTrackCandidate]

    public init(
        urlString: String,
        pageURLString: String = "",
        kind: String = "unknown",
        source: String = "dom",
        durationSeconds: Double = 0,
        currentTimeSeconds: Double = 0,
        subtitleTracks: [SubtitleTrackCandidate] = []
    ) {
        self.urlString = urlString
        self.pageURLString = pageURLString
        self.kind = kind
        self.source = source
        self.durationSeconds = durationSeconds
        self.currentTimeSeconds = currentTimeSeconds
        self.subtitleTracks = subtitleTracks
    }
}
