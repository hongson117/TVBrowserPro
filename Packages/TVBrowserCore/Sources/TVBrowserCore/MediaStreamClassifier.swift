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
        if kind == "hls" || kind == "mp4" {
            return true
        }
        // Active HTML5 <video> streams on WebKit/tvOS (e.g. embed1.streamc.xyz/<base64-token>)
        // frequently omit .m3u8/.mp4 extensions while playing directly via AVFoundation.
        let isDirectVideoSource = (candidate.source == "dom" || candidate.source == "iframe-dom" || candidate.source == "fullscreen")
        if isDirectVideoSource && kind != "blob" && kind != "dash" && kind != "webm" {
            return true
        }
        return false
    }

    /// Selects the highest-priority stream suitable for native AVPlayer playback,
    /// strongly preferring active long-form video / explicit fullscreen targets over short pre-roll ads.
    public static func pickBestNativeCandidate(from candidates: [MediaCandidate]) -> MediaCandidate? {
        let playable = candidates.filter { isAVPlayerDirectPlayable($0) }
        return playable.max { lhs, rhs in
            score(lhs) < score(rhs)
        }
    }

    private static func score(_ c: MediaCandidate) -> Int {
        let kind = c.kind == "unknown" ? classifyKind(urlString: c.urlString) : c.kind
        var total = 0
        if kind == "hls" {
            total += 100
        } else if kind == "mp4" {
            total += 80
        } else {
            // Extensionless active <video> stream (often tokenized HLS manifest on streaming embeds)
            total += 90
        }

        if c.source == "fullscreen" {
            total += 220
        } else if c.source == "dom" || c.source == "iframe-dom" {
            total += 40
        }

        if c.durationSeconds >= 300 {
            total += 260
        } else if c.durationSeconds >= 60 {
            total += 120
        } else if c.durationSeconds >= 45 {
            total += 40
        } else if c.durationSeconds > 0 {
            // Short 1s-45s clips are almost always pre-roll / mid-roll ads
            total -= 220
        }

        if c.currentTimeSeconds >= 5 {
            total += 50
        }
        if !c.subtitleTracks.isEmpty {
            total += 15
        }
        return total
    }

    /// Detects HLS playlists whose media segments are disguised with image extensions (.png/.jpg/.gif/.webp)
    /// and fake image headers that require JS/MSE stripping (e.g. streamvsmov.com) and stall native AVPlayer.
    public static func isHLSManifestImageCloaked(_ manifestText: String) -> Bool {
        guard manifestText.contains("#EXTM3U") else { return false }
        let imageExts = [".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".ico"]
        var segmentLinesChecked = 0
        var cloakedCount = 0
        for rawLine in manifestText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let pathPart = line.split(separator: "?", maxSplits: 1).first.map(String.init) ?? line
            let lower = pathPart.lowercased()
            segmentLinesChecked += 1
            if imageExts.contains(where: { lower.hasSuffix($0) }) {
                cloakedCount += 1
            }
            if segmentLinesChecked >= 8 { break }
        }
        return cloakedCount >= 2 || (segmentLinesChecked > 0 && cloakedCount == segmentLinesChecked)
    }
}
