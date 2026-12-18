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

    public func shouldBlock(url: URL, isMainFrame: Bool) -> Bool {
        // Never block top-level user navigation to avoid breaking links/logins.
        if isMainFrame { return false }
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

    public static let cosmeticHideCSS: String = """
    ins.adsbygoogle,
    iframe[src*="doubleclick.net"],
    iframe[src*="googlesyndication.com"],
    iframe[src*="adnxs.com"],
    iframe[src*="taboola.com"],
    iframe[src*="outbrain.com"],
    div[id^="google_ads_iframe"],
    div[class*="ad-banner"],
    div[class*="sponsored-ad"],
    .ad-slot,
    .ad-container {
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
