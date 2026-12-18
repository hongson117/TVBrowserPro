import Foundation
import TVBrowserCore
import UIKit

enum CursorHoverKind: String {
    case `default`
    case pointer
    case text
}

struct SpatialNavResult {
    let found: Bool
    let scrolled: Bool
    let targetPoint: CGPoint
    let highlightRect: CGRect?
    let hoverKind: CursorHoverKind
}

enum SpatialDirection: String {
    case up, down, left, right
}

struct WebTapResult {
    let isTextInput: Bool
    let isVideo: Bool
    let inputState: ActiveInputState?
}

struct VideoExtractionResult {
    let hasVideoElement: Bool
    let candidates: [MediaCandidate]
}

/// Engine-agnostic adapter interface (Sprint 0 architecture).
/// Currently backed by `WebKitEngineAdapter` (local private WKWebView on tvOS);
/// designed so a future local Blink or optional Remote Chromium LAN adapter can conform without changing UI/Tab/Remote code.
@MainActor
protocol BrowserEngineAdapter: AnyObject {
    var engineName: String { get }
    var hostView: UIView { get }
    var isReady: Bool { get }
    var currentURL: URL? { get }
    var currentTitle: String { get }
    var isLoading: Bool { get }
    var estimatedProgress: Double { get }
    var canGoBack: Bool { get }
    var canGoForward: Bool { get }

    func load(url: URL)
    func reload()
    func stopLoading()
    func goBack()
    func goForward()
    func setUserAgent(_ ua: String)
    func setPageZoom(percent: Int)
    func setAdBlockCosmeticEnabled(_ enabled: Bool)
    func setTikTokAutoNextEnabled(_ enabled: Bool)

    func hoverAt(point: CGPoint, completion: @escaping (CursorHoverKind) -> Void)
    func tapAt(point: CGPoint, completion: @escaping (WebTapResult) -> Void)
    func spatialNavigate(direction: SpatialDirection, from point: CGPoint, completion: @escaping (SpatialNavResult) -> Void)
    func scrollBy(dx: CGFloat, dy: CGFloat, at point: CGPoint?)
    func setInputValue(_ text: String, fieldID: String?, submit: Bool, completion: ((Bool) -> Void)?)

    func extractActiveVideo(at point: CGPoint?, completion: @escaping (VideoExtractionResult) -> Void)
    func pauseAllVideosForNativeHandover()
    func resumePageVideoAfterNativeDismiss(at seconds: Double?)
    func enterInlineVideoFullscreen(completion: ((String) -> Void)?)
    func exitInlineVideoFullscreen()
    func controlInlineVideo(action: String)

    func teardown()
}

@MainActor
protocol BrowserEngineAdapterDelegate: AnyObject {
    func engine(_ engine: BrowserEngineAdapter, shouldAllowNavigationTo url: URL, isMainFrame: Bool) -> Bool
    func engine(_ engine: BrowserEngineAdapter, didRequestNewTabWith url: URL)
    func engine(_ engine: BrowserEngineAdapter, didUpdateNavigationState url: URL?, title: String?, progress: Double, isLoading: Bool, canGoBack: Bool, canGoForward: Bool)
    func engine(_ engine: BrowserEngineAdapter, didFinishLoad url: URL?, title: String?)
    func engine(_ engine: BrowserEngineAdapter, didFailLoad error: Error, isProvisional: Bool)
    func engineWebContentProcessDidTerminate(_ engine: BrowserEngineAdapter)
    func engine(_ engine: BrowserEngineAdapter, didCaptureMedia candidate: MediaCandidate)
    func engine(_ engine: BrowserEngineAdapter, didRequestVideoFullscreen candidate: MediaCandidate)
    func engine(_ engine: BrowserEngineAdapter, didUpdateFocusedInput state: ActiveInputState)
    func engine(_ engine: BrowserEngineAdapter, didReceiveJSLog level: LogLevel, message: String, url: String)
    func engine(_ engine: BrowserEngineAdapter, didRequestJSAlert message: String, completion: @escaping () -> Void)
    func engine(_ engine: BrowserEngineAdapter, didRequestJSConfirm message: String, completion: @escaping (Bool) -> Void)
}

@MainActor
final class WebKitEngineAdapter: NSObject, BrowserEngineAdapter {
    let engineName = "Local WebKit (Private tvOS WKWebView)"
    weak var delegate: BrowserEngineAdapterDelegate?

    private let webView: TVBPWebKitView
    private var adBlockCosmeticEnabled: Bool
    private var lastHoverTimestamp: TimeInterval = 0

    var hostView: UIView { webView }
    var isReady: Bool { webView.isWebKitReady }
    var currentURL: URL? { webView.currentURL }
    var currentTitle: String { webView.currentTitle ?? "" }
    var isLoading: Bool { webView.isLoading }
    var estimatedProgress: Double { webView.estimatedProgress }
    var canGoBack: Bool { webView.canGoBack }
    var canGoForward: Bool { webView.canGoForward }

    init(userAgent: String, adBlockEnabled: Bool, pageZoomPercent: Int) {
        self.adBlockCosmeticEnabled = adBlockEnabled
        self.webView = TVBPWebKitView(
            userAgent: userAgent,
            documentStartScripts: [TVBPInjectedScripts.documentStartScript],
            documentEndScripts: [TVBPInjectedScripts.adBlockCSSScript(enabled: adBlockEnabled)],
            messageChannels: TVBPInjectedScripts.messageChannels
        )
        super.init()
        self.webView.delegate = self
        self.webView.setPageZoomFactor(Double(pageZoomPercent) / 100.0)
    }

    func load(url: URL) {
        var req = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 30)
        req.setValue(webView.customUserAgent, forHTTPHeaderField: "User-Agent")
        webView.loadURLRequest(req)
    }

    func reload() { webView.reloadPage() }
    func stopLoading() { webView.stopLoadingPage() }
    func goBack() { webView.goBackPage() }
    func goForward() { webView.goForwardPage() }

    func setUserAgent(_ ua: String) {
        webView.customUserAgent = ua
    }

    func setPageZoom(percent: Int) {
        webView.setPageZoomFactor(Double(percent) / 100.0)
    }

    func setAdBlockCosmeticEnabled(_ enabled: Bool) {
        adBlockCosmeticEnabled = enabled
        webView.evaluateJavaScript(TVBPInjectedScripts.adBlockCSSScript(enabled: enabled), completion: nil)
    }

    func setTikTokAutoNextEnabled(_ enabled: Bool) {
        webView.evaluateJavaScript(TVBPInjectedScripts.tikTokAutoNextScript(enabled: enabled), completion: nil)
    }

    func hoverAt(point: CGPoint, completion: @escaping (CursorHoverKind) -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastHoverTimestamp >= 0.08 else { return }
        lastHoverTimestamp = now

        webView.evaluateJavaScript(TVBPInjectedScripts.hoverAtPointScript(x: Double(point.x), y: Double(point.y))) { result, _ in
            guard let json = result as? String,
                  let data = json.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let kindRaw = dict["kind"] as? String,
                  let kind = CursorHoverKind(rawValue: kindRaw) else {
                completion(.default)
                return
            }
            completion(kind)
        }
    }

    func tapAt(point: CGPoint, completion: @escaping (WebTapResult) -> Void) {
        webView.evaluateJavaScript(TVBPInjectedScripts.tapAtPointScript(x: Double(point.x), y: Double(point.y))) { result, _ in
            guard let json = result as? String,
                  let data = json.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(WebTapResult(isTextInput: false, isVideo: false, inputState: nil))
                return
            }
            let isText = (dict["isTextInput"] as? Bool) ?? false
            let isVideo = (dict["isVideo"] as? Bool) ?? false
            let state: ActiveInputState? = isText ? ActiveInputState(
                fieldID: (dict["fieldID"] as? String) ?? "",
                value: (dict["value"] as? String) ?? "",
                placeholder: (dict["placeholder"] as? String) ?? "",
                inputType: (dict["inputType"] as? String) ?? "text",
                isFocused: true
            ) : nil
            completion(WebTapResult(isTextInput: isText, isVideo: isVideo, inputState: state))
        }
    }

    func spatialNavigate(direction: SpatialDirection, from point: CGPoint, completion: @escaping (SpatialNavResult) -> Void) {
        let js = TVBPInjectedScripts.spatialNavigateScript(
            direction: direction.rawValue,
            x: Double(point.x),
            y: Double(point.y),
            scrollStep: 320
        )
        webView.evaluateJavaScript(js) { result, _ in
            guard let json = result as? String,
                  let data = json.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(SpatialNavResult(found: false, scrolled: false, targetPoint: point, highlightRect: nil, hoverKind: .default))
                return
            }
            let found = (dict["found"] as? Bool) ?? false
            let scrolled = (dict["scrolled"] as? Bool) ?? false
            let x = (dict["x"] as? Double) ?? Double(point.x)
            let y = (dict["y"] as? Double) ?? Double(point.y)
            let kindRaw = (dict["kind"] as? String) ?? "default"
            let kind = CursorHoverKind(rawValue: kindRaw) ?? .default

            var rect: CGRect?
            if found,
               let l = dict["left"] as? Double,
               let t = dict["top"] as? Double,
               let w = dict["width"] as? Double,
               let h = dict["height"] as? Double {
                rect = CGRect(x: l, y: t, width: w, height: h)
            }
            completion(SpatialNavResult(
                found: found,
                scrolled: scrolled,
                targetPoint: CGPoint(x: x, y: y),
                highlightRect: rect,
                hoverKind: kind
            ))
        }
    }

    func scrollBy(dx: CGFloat, dy: CGFloat, at point: CGPoint?) {
        let px = Double(point?.x ?? 960)
        let py = Double(point?.y ?? 540)
        webView.evaluateJavaScript(TVBPInjectedScripts.smartScrollScript(x: px, y: py, dx: Double(dx), dy: Double(dy))) { [weak self] res, _ in
            guard let status = res as? String, status == "none",
                  let sv = self?.webView.webScrollView else { return }
            let maxX = max(0, sv.contentSize.width - sv.bounds.width)
            let maxY = max(0, sv.contentSize.height - sv.bounds.height)
            if maxY > 2 || maxX > 2 {
                let target = CGPoint(
                    x: min(max(0, sv.contentOffset.x + dx), maxX),
                    y: min(max(0, sv.contentOffset.y + dy), maxY)
                )
                sv.setContentOffset(target, animated: false)
            }
        }
    }

    func setInputValue(_ text: String, fieldID: String?, submit: Bool, completion: ((Bool) -> Void)?) {
        let js = TVBPInjectedScripts.setInputValueScript(text: text, fieldID: fieldID, submit: submit)
        webView.evaluateJavaScript(js) { result, _ in
            if let str = result as? String,
               let data = str.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ok = dict["ok"] as? Bool {
                completion?(ok)
            } else {
                completion?(false)
            }
        }
    }

    func extractActiveVideo(at point: CGPoint?, completion: @escaping (VideoExtractionResult) -> Void) {
        let js = TVBPInjectedScripts.extractActiveVideoScript(
            atX: point.map { Double($0.x) },
            y: point.map { Double($0.y) }
        )
        webView.evaluateJavaScript(js) { result, _ in
            guard let str = result as? String,
                  let data = str.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(VideoExtractionResult(hasVideoElement: false, candidates: []))
                return
            }
            let hasEl = (dict["hasVideoElement"] as? Bool) ?? false
            let rawCandidates = (dict["candidates"] as? [[String: Any]]) ?? []
            let candidates = rawCandidates.compactMap { Self.parseMediaCandidate($0) }
            completion(VideoExtractionResult(hasVideoElement: hasEl, candidates: candidates))
        }
    }

    func pauseAllVideosForNativeHandover() {
        webView.evaluateJavaScript(TVBPInjectedScripts.pauseAllVideosScript, completion: nil)
    }

    func resumePageVideoAfterNativeDismiss(at seconds: Double?) {
        webView.evaluateJavaScript(TVBPInjectedScripts.resumePageVideoScript(seekTo: seconds), completion: nil)
    }

    func enterInlineVideoFullscreen(completion: ((String) -> Void)? = nil) {
        webView.evaluateJavaScript(TVBPInjectedScripts.enterCSSVideoFullscreenScript) { result, _ in
            completion?((result as? String) ?? "none")
        }
    }

    func exitInlineVideoFullscreen() {
        webView.evaluateJavaScript(TVBPInjectedScripts.exitCSSVideoFullscreenScript, completion: nil)
    }

    func controlInlineVideo(action: String) {
        webView.evaluateJavaScript(TVBPInjectedScripts.controlInlineVideoScript(action: action), completion: nil)
    }

    func teardown() {
        webView.delegate = nil
        webView.teardown()
    }

    private static func parseMediaCandidate(_ dict: [String: Any]) -> MediaCandidate? {
        let urlString = (dict["urlString"] as? String) ?? ""
        let pageURL = (dict["pageURLString"] as? String) ?? ""
        let source = (dict["source"] as? String) ?? "dom"
        let duration = (dict["durationSeconds"] as? Double) ?? 0
        let current = (dict["currentTimeSeconds"] as? Double) ?? 0
        let rawTracks = (dict["subtitleTracks"] as? [[String: Any]]) ?? []
        let tracks: [SubtitleTrackCandidate] = rawTracks.compactMap { t in
            guard let tURL = t["urlString"] as? String, !tURL.isEmpty else { return nil }
            return SubtitleTrackCandidate(
                urlString: tURL,
                label: (t["label"] as? String) ?? "Subtitle",
                language: (t["language"] as? String) ?? "",
                isDefault: (t["isDefault"] as? Bool) ?? false
            )
        }
        return MediaCandidate(
            urlString: urlString,
            pageURLString: pageURL,
            kind: MediaStreamClassifier.classifyKind(urlString: urlString),
            source: source,
            durationSeconds: duration,
            currentTimeSeconds: current,
            subtitleTracks: tracks
        )
    }
}

extension WebKitEngineAdapter: TVBPWebKitViewDelegate {
    nonisolated func tvbpWebView(_ webView: TVBPWebKitView, shouldAllowNavigationTo url: URL, isMainFrame: Bool) -> Bool {
        MainActor.assumeIsolated {
            delegate?.engine(self, shouldAllowNavigationTo: url, isMainFrame: isMainFrame) ?? true
        }
    }

    nonisolated func tvbpWebView(_ webView: TVBPWebKitView, didRequestNewTabWith url: URL) {
        Task { @MainActor in
            delegate?.engine(self, didRequestNewTabWith: url)
        }
    }

    nonisolated func tvbpWebView(_ webView: TVBPWebKitView, didStartNavigationWith url: URL?) {
        Task { @MainActor in
            delegate?.engine(self, didUpdateNavigationState: url, title: webView.currentTitle, progress: webView.estimatedProgress, isLoading: true, canGoBack: webView.canGoBack, canGoForward: webView.canGoForward)
        }
    }

    nonisolated func tvbpWebView(_ webView: TVBPWebKitView, didCommitNavigationWith url: URL?) {
        Task { @MainActor in
            delegate?.engine(self, didUpdateNavigationState: url, title: webView.currentTitle, progress: webView.estimatedProgress, isLoading: webView.isLoading, canGoBack: webView.canGoBack, canGoForward: webView.canGoForward)
        }
    }

    nonisolated func tvbpWebView(_ webView: TVBPWebKitView, didFinishNavigationWith url: URL?, title: String?) {
        Task { @MainActor in
            if adBlockCosmeticEnabled {
                webView.evaluateJavaScript(TVBPInjectedScripts.adBlockCSSScript(enabled: true), completion: nil)
            }
            delegate?.engine(self, didFinishLoad: url, title: title)
        }
    }

    nonisolated func tvbpWebView(_ webView: TVBPWebKitView, didFailNavigationWithError error: Error, isProvisional: Bool) {
        Task { @MainActor in
            delegate?.engine(self, didFailLoad: error, isProvisional: isProvisional)
        }
    }

    nonisolated func tvbpWebViewWebContentProcessDidTerminate(_ webView: TVBPWebKitView) {
        Task { @MainActor in
            delegate?.engineWebContentProcessDidTerminate(self)
        }
    }

    nonisolated func tvbpWebView(_ webView: TVBPWebKitView, didUpdateProgress progress: Double, loading: Bool, canGoBack: Bool, canGoForward: Bool, url: URL?, title: String?) {
        Task { @MainActor in
            delegate?.engine(self, didUpdateNavigationState: url, title: title, progress: progress, isLoading: loading, canGoBack: canGoBack, canGoForward: canGoForward)
        }
    }

    nonisolated func tvbpWebView(_ webView: TVBPWebKitView, didReceiveScriptMessage channelName: String, body: Any) {
        guard let dict = body as? [String: Any] else { return }
        Task { @MainActor in
            switch channelName {
            case "tvbpLog":
                let rawLevel = (dict["level"] as? String) ?? "INFO"
                let level = LogLevel(rawValue: rawLevel) ?? .info
                let msg = (dict["message"] as? String) ?? ""
                let url = (dict["url"] as? String) ?? ""
                delegate?.engine(self, didReceiveJSLog: level, message: msg, url: url)
            case "tvbpMedia":
                if let candidate = Self.parseMediaCandidate(dict) {
                    delegate?.engine(self, didCaptureMedia: candidate)
                }
            case "tvbpFullscreen":
                if let candidate = Self.parseMediaCandidate(dict) {
                    delegate?.engine(self, didRequestVideoFullscreen: candidate)
                }
            case "tvbpInput":
                let state = ActiveInputState(
                    fieldID: (dict["fieldID"] as? String) ?? "",
                    value: (dict["value"] as? String) ?? "",
                    placeholder: (dict["placeholder"] as? String) ?? "",
                    inputType: (dict["inputType"] as? String) ?? "text",
                    isFocused: (dict["isFocused"] as? Bool) ?? false
                )
                delegate?.engine(self, didUpdateFocusedInput: state)
            default:
                break
            }
        }
    }

    nonisolated func tvbpWebView(_ webView: TVBPWebKitView, didRequestJavaScriptAlert message: String, completion: @escaping () -> Void) {
        Task { @MainActor in
            if let delegate {
                delegate.engine(self, didRequestJSAlert: message, completion: completion)
            } else {
                completion()
            }
        }
    }

    nonisolated func tvbpWebView(_ webView: TVBPWebKitView, didRequestJavaScriptConfirm message: String, completion: @escaping (Bool) -> Void) {
        Task { @MainActor in
            if let delegate {
                delegate.engine(self, didRequestJSConfirm: message, completion: completion)
            } else {
                completion(false)
            }
        }
    }
}
