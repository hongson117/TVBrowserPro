import Foundation

public struct SemanticVersion: Comparable, Equatable, Codable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let build: Int

    public init(major: Int, minor: Int, patch: Int, build: Int = 0) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
        self.build = max(0, build)
    }

    public static func parse(_ raw: String, buildNumber: Int = 0) -> SemanticVersion? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        // Split optional +build suffix (e.g. "1.0.2+14" or "1.0.2-build.14")
        var parsedBuild = buildNumber
        var corePart = trimmed
        if let plusIdx = trimmed.firstIndex(of: "+") {
            let suffix = String(trimmed[trimmed.index(after: plusIdx)...])
            if let b = Int(suffix) { parsedBuild = b }
            corePart = String(trimmed[..<plusIdx])
        } else if let dashIdx = trimmed.firstIndex(of: "-") {
            let suffix = String(trimmed[trimmed.index(after: dashIdx)...])
            let digits = suffix.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            if parsedBuild == 0, let b = Int(digits) { parsedBuild = b }
            corePart = String(trimmed[..<dashIdx])
        }

        let comps = corePart.split(separator: ".")
        guard !comps.isEmpty, comps.count <= 4 else { return nil }
        var nums: [Int] = []
        for c in comps {
            guard let n = Int(c), n >= 0 else { return nil }
            nums.append(n)
        }
        let maj = nums[0]
        let min = nums.count > 1 ? nums[1] : 0
        let pat = nums.count > 2 ? nums[2] : 0
        let fourth = nums.count > 3 ? nums[3] : parsedBuild
        return SemanticVersion(major: maj, minor: min, patch: pat, build: fourth)
    }

    public var description: String {
        if build > 0 {
            return "\(major).\(minor).\(patch) (\(build))"
        }
        return "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        return lhs.build < rhs.build
    }
}

public struct GitHubReleaseAsset: Codable, Equatable, Sendable {
    public let name: String
    public let size: Int64
    public let browserDownloadURL: String

    enum CodingKeys: String, CodingKey {
        case name
        case size
        case browserDownloadURL = "browser_download_url"
    }

    public init(name: String, size: Int64, browserDownloadURL: String) {
        self.name = name
        self.size = size
        self.browserDownloadURL = browserDownloadURL
    }
}

public struct GitHubReleasePayload: Codable, Equatable, Sendable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: String
    public let publishedAt: String?
    public let prerelease: Bool?
    public let draft: Bool?
    public let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case prerelease
        case draft
        case assets
    }
}

public struct AppReleaseInfo: Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let title: String
    public let notes: String
    public let releasePageURL: URL
    public let ipaDownloadURL: URL?
    public let ipaFileName: String?
    public let ipaSizeBytes: Int64
    public let publishedAt: String

    public init(
        version: SemanticVersion,
        tagName: String,
        title: String,
        notes: String,
        releasePageURL: URL,
        ipaDownloadURL: URL?,
        ipaFileName: String?,
        ipaSizeBytes: Int64,
        publishedAt: String
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.notes = notes
        self.releasePageURL = releasePageURL
        self.ipaDownloadURL = ipaDownloadURL
        self.ipaFileName = ipaFileName
        self.ipaSizeBytes = ipaSizeBytes
        self.publishedAt = publishedAt
    }

    public var formattedSize: String {
        guard ipaSizeBytes > 0 else { return "" }
        let mb = Double(ipaSizeBytes) / (1024.0 * 1024.0)
        return String(format: "%.2f MB", mb)
    }
}

public enum UpdateEvaluation: Equatable, Sendable {
    case upToDate(current: SemanticVersion, latest: AppReleaseInfo)
    case updateAvailable(current: SemanticVersion, latest: AppReleaseInfo)
    case invalidPayload(String)
}

public enum GitHubReleaseParser {
    public static func latestReleaseAPIURL(owner: String, repo: String) -> URL {
        URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest")!
    }

    public static func evaluate(
        jsonData: Data,
        currentVersionString: String,
        currentBuildNumber: Int
    ) -> UpdateEvaluation {
        let current = SemanticVersion.parse(currentVersionString, buildNumber: currentBuildNumber)
            ?? SemanticVersion(major: 1, minor: 0, patch: 0, build: currentBuildNumber)

        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: jsonData)
        } catch {
            return .invalidPayload("JSON decode error: \(error.localizedDescription)")
        }

        if payload.draft == true {
            return .invalidPayload("Latest release is a draft")
        }

        guard let latestVersion = SemanticVersion.parse(payload.tagName) else {
            return .invalidPayload("Unparseable tag_name: \(payload.tagName)")
        }

        guard let pageURL = URL(string: payload.htmlURL) else {
            return .invalidPayload("Invalid html_url: \(payload.htmlURL)")
        }

        let ipaAsset = payload.assets.first { $0.name.lowercased().hasSuffix(".ipa") }
        let ipaURL = ipaAsset.flatMap { URL(string: $0.browserDownloadURL) }

        let info = AppReleaseInfo(
            version: latestVersion,
            tagName: payload.tagName,
            title: (payload.name?.isEmpty == false) ? payload.name! : payload.tagName,
            notes: (payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            releasePageURL: pageURL,
            ipaDownloadURL: ipaURL,
            ipaFileName: ipaAsset?.name,
            ipaSizeBytes: ipaAsset?.size ?? 0,
            publishedAt: payload.publishedAt ?? ""
        )

        if latestVersion > current {
            return .updateAvailable(current: current, latest: info)
        }
        return .upToDate(current: current, latest: info)
    }
}
