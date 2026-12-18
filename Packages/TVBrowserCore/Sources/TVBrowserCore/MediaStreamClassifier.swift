import Foundation

public enum MediaStreamClassifier {
    public static func classifyKind(urlString: String) -> String {
        let lower = urlString.lowercased()
        if lower.hasPrefix("blob:") { return "blob" }
        if lower.contains(".m3u8") || lower.contains("format=m3u8") || lower.contains("application/vnd.apple.mpegurl") {
            return "hls"
        }
        if lower.contains(".mp4") || lower.contains(".m4v") || lower.contains(".mov") {
            return "mp4"
        }
        if lower.contains(".mpd") { return "dash" }
        if lower.contains(".webm") { return "webm" }
        return "unknown"
    }

    public static func isLikelyAdvertOrSegment(_ urlString: String) -> Bool {
        let lower = urlString.lowercased()
        let rejectTokens = [
            "doubleclick.net",
            "googlesyndication.com",
            "imasdk.googleapis.com",
            "vast",
            "vmap",
            "/ad/",
            "/ads/",
            "preroll",
            "midroll",
            "pixel",
            ".ts?",
            ".m4s"
        ]
        if lower.hasSuffix(".ts") || lower.hasSuffix(".m4s") {
            return true
        }
        return rejectTokens.contains(where: { lower.contains($0) })
    }

    public static func isAVPlayerDirectPlayable(_ candidate: MediaCandidate) -> Bool {
        guard let url = URL(string: candidate.urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }
        if isLikelyAdvertOrSegment(candidate.urlString) {
            return false
        }
        let kind = candidate.kind == "unknown" ? classifyKind(urlString: candidate.urlString) : candidate.kind
        return kind == "hls" || kind == "mp4"
    }

    /// Selects the highest-priority stream suitable for native AVPlayer playback (HLS > MP4, longer duration preferred).
    public static func pickBestNativeCandidate(from candidates: [MediaCandidate]) -> MediaCandidate? {
        let playable = candidates.filter { isAVPlayerDirectPlayable($0) }
        return playable.max { lhs, rhs in
            score(lhs) < score(rhs)
        }
    }

    private static func score(_ c: MediaCandidate) -> Int {
        let kind = c.kind == "unknown" ? classifyKind(urlString: c.urlString) : c.kind
        var total = 0
        if kind == "hls" { total += 100 }
        if kind == "mp4" { total += 80 }
        if c.source == "dom" { total += 25 }
        if c.durationSeconds >= 30 { total += 40 }
        if c.durationSeconds > 0 && c.durationSeconds < 15 { total -= 35 }
        if !c.subtitleTracks.isEmpty { total += 15 }
        return total
    }
}
