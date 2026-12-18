import Foundation

public enum URLResolutionResult: Equatable, Sendable {
    case navigate(URL)
    case search(URL, query: String)
    case invalid
}

public enum URLResolver {
    private static let allowedSchemes: Set<String> = ["http", "https", "about"]

    public static func resolve(_ rawInput: String, searchEngine: SearchEngine = .google) -> URLResolutionResult {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .invalid }

        let lowered = trimmed.lowercased()
        if lowered.hasPrefix("javascript:") || lowered.hasPrefix("data:") || lowered.hasPrefix("file:") {
            return .invalid
        }

        // Explicit scheme (e.g. https://github.com, http://192.168.1.5:8080, about:blank)
        if let schemeRange = trimmed.range(of: "://") {
            let scheme = String(trimmed[..<schemeRange.lowerBound]).lowercased()
            if allowedSchemes.contains(scheme), !trimmed.contains(" "), let url = URL(string: trimmed), url.host != nil {
                return .navigate(url)
            }
            return .invalid
        }

        if trimmed.lowercased() == "about:blank", let url = URL(string: "about:blank") {
            return .navigate(url)
        }

        // Bare host, localhost, or IPv4 without scheme (no spaces)
        if !trimmed.contains(" ") && looksLikeHostOrIP(trimmed) {
            let preferredScheme = isLocalAddress(trimmed) ? "http" : "https"
            if let url = URL(string: "\(preferredScheme)://\(trimmed)"), url.host != nil {
                return .navigate(url)
            }
        }

        return .search(searchEngine.searchURL(for: trimmed), query: trimmed)
    }

    public static func isAllowedNavigationScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return allowedSchemes.contains(scheme) || scheme == "blob"
    }

    public static func displayAddress(for urlString: String) -> String {
        guard let url = URL(string: urlString), let host = url.host else {
            return urlString
        }
        let cleanHost = host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        if url.path.isEmpty || url.path == "/" {
            return cleanHost
        }
        return "\(cleanHost)\(url.path)"
    }

    private static func looksLikeHostOrIP(_ candidate: String) -> Bool {
        let hostPart = candidate.split(separator: "/", maxSplits: 1).first.map(String.init) ?? candidate
        let hostWithoutPort = hostPart.split(separator: ":", maxSplits: 1).first.map(String.init) ?? hostPart

        if hostWithoutPort.lowercased() == "localhost" {
            return true
        }
        if isIPv4(hostWithoutPort) {
            return true
        }

        guard hostWithoutPort.contains(".") else { return false }
        let labels = hostWithoutPort.split(separator: ".")
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2, tld.count <= 24 else {
            return false
        }
        let tldIsLetters = tld.allSatisfy { $0.isLetter }
        guard tldIsLetters else { return false }

        return labels.allSatisfy { label in
            !label.isEmpty && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }

    private static func isLocalAddress(_ candidate: String) -> Bool {
        let hostPart = candidate.split(separator: "/", maxSplits: 1).first.map(String.init) ?? candidate
        let host = hostPart.split(separator: ":", maxSplits: 1).first.map(String.init)?.lowercased() ?? ""
        return host == "localhost"
            || host.hasSuffix(".local")
            || host.hasPrefix("127.")
            || host.hasPrefix("192.168.")
            || host.hasPrefix("10.")
            || isIPv4(host)
    }

    private static func isIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        return octets.allSatisfy { part in
            guard let val = Int(part), val >= 0, val <= 255 else { return false }
            return String(val) == String(part)
        }
    }
}
