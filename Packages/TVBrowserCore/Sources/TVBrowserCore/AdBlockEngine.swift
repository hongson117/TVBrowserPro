import Foundation

public struct AdBlockEngine: Sendable {
    public let blockedDomains: Set<String>

    public init(extraDomains: [String] = []) {
        var domains = Self.defaultBlockedDomains
        for domain in extraDomains {
            let normalized = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !normalized.isEmpty {
                domains.insert(normalized)
            }
        }
        self.blockedDomains = domains
    }

    public static func normalizeSiteHost(_ rawURLOrHost: String) -> String {
        let host: String
        if let url = URL(string: rawURLOrHost), let h = url.host {
            host = h
        } else {
            host = rawURLOrHost
        }
        var clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean.hasPrefix("www.") { clean = String(clean.dropFirst(4)) }
        if clean.hasPrefix("m.") { clean = String(clean.dropFirst(2)) }
        return clean
    }

    public static func isHost(_ rawHost: String, whitelistedIn list: [String]) -> Bool {
        let normalized = normalizeSiteHost(rawHost)
        guard !normalized.isEmpty else { return false }
        for item in list {
            let entry = normalizeSiteHost(item)
            if entry.isEmpty { continue }
            if normalized == entry || normalized.hasSuffix(".\(entry)") {
                return true
            }
        }
        return false
    }

    public func shouldBlock(url: URL, isMainFrame: Bool, pageHost: String? = nil, whitelistedHosts: [String] = []) -> Bool {
        // Never block top-level user navigation to avoid breaking links/logins.
        if isMainFrame { return false }
        if let pageHost, Self.isHost(pageHost, whitelistedIn: whitelistedHosts) {
            return false
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return isBlockedHost(host)
    }

    public func isBlockedHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else { return false }
        if blockedDomains.contains(host) { return true }

        // Check parent domain suffixes (e.g. a.b.doubleclick.net -> doubleclick.net)
        var remainder = host[...]
        while let dotIndex = remainder.firstIndex(of: ".") {
            remainder = remainder[remainder.index(after: dotIndex)...]
            if remainder.contains(".") && blockedDomains.contains(String(remainder)) {
                return true
            }
        }
        return false
    }

    /// Dedicated YouTube cosmetic CSS: removes feed/masthead/watch-page ad slots without touching general sites.
    public static let youtubeCosmeticHideCSS: String = """
    ytd-ad-slot-renderer,
    ytd-in-feed-ad-layout-renderer,
    ytd-promoted-sparkles-web-renderer,
    ytd-promoted-sparkles-text-search-renderer,
    ytd-display-ad-renderer,
    ytd-companion-slot-renderer,
    ytd-player-legacy-desktop-watch-ads-renderer,
    ytd-banner-promo-renderer,
    ytd-statement-banner-renderer,
    ytd-action-companion-ad-renderer,
    ytm-promoted-sparkles-web-renderer,
    #masthead-ad,
    #player-ads,
    .ytp-ad-overlay-container,
    .ytp-ad-text-overlay,
    .ytd-merch-shelf-renderer {
        display: none !important;
    }
    """

    /// Anti-adblock-safe cosmetic CSS for general websites: ONLY targets third-party ad network iframes,
    /// deliberately avoiding generic bait selectors (.ad-container, .ad-banner, .ad-slot, ins.adsbygoogle)
    /// that trigger anti-adblock lockouts on movie streaming sites (e.g. nguonc.com / streamc.xyz).
    public static let cosmeticHideCSS: String = """
    iframe[src*="doubleclick.net"],
    iframe[src*="googlesyndication.com"],
    iframe[src*="adnxs.com"],
    iframe[src*="taboola.com"],
    iframe[src*="outbrain.com"],
    iframe[src*="mgid.com"],
    iframe[src*="exoclick.com"],
    iframe[src*="popads.net"] {
        display: none !important;
        visibility: hidden !important;
        pointer-events: none !important;
    }
    """

    public static let defaultBlockedDomains: Set<String> = [
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "adservice.google.com",
        "pagead2.googlesyndication.com",
        "tpc.googlesyndication.com",
        "adnxs.com",
        "adsrvr.org",
        "advertising.com",
        "amazon-adsystem.com",
        "casalemedia.com",
        "criteo.com",
        "criteo.net",
        "exoclick.com",
        "exosrv.com",
        "juicyads.com",
        "mgid.com",
        "moatads.com",
        "openx.net",
        "outbrain.com",
        "popads.net",
        "popcash.net",
        "propellerads.com",
        "pubmatic.com",
        "quantserve.com",
        "revcontent.com",
        "rubiconproject.com",
        "scorecardresearch.com",
        "smartadserver.com",
        "taboola.com",
        "tapad.com",
        "trafficjunky.net",
        "zedo.com",
        "adcolony.com",
        "adform.net",
        "adroll.com",
        "bidswitch.net",
        "bluekai.com",
        "chartbeat.com",
        "demdex.net",
        "hotjar.com",
        "krxd.net",
        "omtrdc.net",
        "rlcdn.com",
        "sharethrough.com",
        "teads.tv",
        "triplelift.com",
        "yieldmo.com"
    ]
}
