import Foundation
import TVBrowserCore

enum AppUpdateStatus: Equatable {
    case idle
    case checking
    case upToDate(AppReleaseInfo)
    case updateAvailable(AppReleaseInfo)
    case failed(String)
}

@MainActor
final class AppUpdateService: ObservableObject {
    static let repoOwner = "hongson117"
    static let repoName = "TVBrowserPro"

    @Published private(set) var status: AppUpdateStatus = .idle
    @Published private(set) var lastCheckedAt: Date?

    let currentVersionString: String
    let currentBuildNumber: Int

    init() {
        self.currentVersionString = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        let rawBuild = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
        self.currentBuildNumber = Int(rawBuild) ?? 1
    }

    var currentSemanticVersion: SemanticVersion {
        SemanticVersion.parse(currentVersionString, buildNumber: currentBuildNumber)
            ?? SemanticVersion(major: 1, minor: 0, patch: 0, build: currentBuildNumber)
    }

    var isUpdateAvailable: Bool {
        if case .updateAvailable = status { return true }
        return false
    }

    var latestRelease: AppReleaseInfo? {
        switch status {
        case .upToDate(let info), .updateAvailable(let info):
            return info
        default:
            return nil
        }
    }

    var latestReleaseURL: URL {
        URL(string: "https://github.com/\(Self.repoOwner)/\(Self.repoName)/releases/latest")!
    }

    var statusSummary: String {
        switch status {
        case .idle:
            return "Chưa kiểm tra (hiện tại v\(currentVersionString))"
        case .checking:
            return "Đang kiểm tra GitHub Releases..."
        case .upToDate(let info):
            return "Đang dùng bản mới nhất (\(info.tagName))"
        case .updateAvailable(let info):
            return "Có bản mới \(info.tagName) (\(info.formattedSize.isEmpty ? "IPA" : info.formattedSize))"
        case .failed(let msg):
            return "Lỗi kiểm tra: \(msg)"
        }
    }

    var remoteDictionary: [String: Any] {
        var dict: [String: Any] = [
            "currentVersion": currentVersionString,
            "currentBuild": currentBuildNumber,
            "updateAvailable": isUpdateAvailable,
            "statusText": statusSummary,
            "releasesPageURL": latestReleaseURL.absoluteString
        ]
        if let rel = latestRelease {
            dict["latestTag"] = rel.tagName
            dict["latestTitle"] = rel.title
            dict["notes"] = rel.notes
            dict["releaseURL"] = rel.releasePageURL.absoluteString
            dict["ipaDownloadURL"] = rel.ipaDownloadURL?.absoluteString ?? rel.releasePageURL.absoluteString
            dict["ipaSize"] = rel.formattedSize
        }
        return dict
    }

    func checkForUpdates(silent: Bool = false) {
        if case .checking = status { return }
        status = .checking
        let apiURL = GitHubReleaseParser.latestReleaseAPIURL(owner: Self.repoOwner, repo: Self.repoName)
        TVBPLogger.shared.info("UPDATE", "Checking GitHub Releases at \(apiURL.absoluteString) (current v\(currentVersionString) build \(currentBuildNumber))")

        var req = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("TVBrowserPro-tvOS/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

        Task { [weak self] in
            guard let self else { return }
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    let msg = "GitHub API HTTP \(http.statusCode)"
                    self.status = .failed(msg)
                    self.lastCheckedAt = Date()
                    TVBPLogger.shared.warn("UPDATE", msg)
                    return
                }

                let eval = GitHubReleaseParser.evaluate(
                    jsonData: data,
                    currentVersionString: self.currentVersionString,
                    currentBuildNumber: self.currentBuildNumber
                )
                self.lastCheckedAt = Date()
                switch eval {
                case .updateAvailable(_, let latest):
                    self.status = .updateAvailable(latest)
                    TVBPLogger.shared.info("UPDATE", "New GitHub release available: \(latest.tagName) ipa=\(latest.ipaDownloadURL?.absoluteString ?? "none")")
                case .upToDate(_, let latest):
                    self.status = .upToDate(latest)
                    if !silent {
                        TVBPLogger.shared.info("UPDATE", "App is up to date (\(latest.tagName))")
                    }
                case .invalidPayload(let reason):
                    self.status = .failed(reason)
                    TVBPLogger.shared.warn("UPDATE", "Release payload invalid: \(reason)")
                }
            } catch {
                self.lastCheckedAt = Date()
                self.status = .failed(error.localizedDescription)
                TVBPLogger.shared.warn("UPDATE", "Update check failed: \(error.localizedDescription)")
            }
        }
    }
}
