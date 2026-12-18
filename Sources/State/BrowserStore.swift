import CoreGraphics
import Foundation
import SwiftUI
import TVBrowserCore
import UIKit

enum BrowserOverlay: Equatable {
    case none
    case omnibox
    case tabOverview
    case bookmarksHistory
    case settings
    case diagnostics
    case remoteQR
    case webTextInput
    case appUpdate
}

final class NativePlaybackProgressBox {
    var lastValidSeconds: Double?
    var didAdvancePlayback: Bool = false

    func resolvedResumeSeconds() -> Double? {
        guard didAdvancePlayback, let sec = lastValidSeconds, sec.isFinite, sec >= 1.0 else {
            return nil
        }
        return sec
    }
}

struct NativeVideoSession: Identifiable {
    let id = UUID()
    let tabID: UUID
    let streamURL: URL
    let pageURL: URL?
    let userAgent: String
    let cookies: [HTTPCookie]
    let startTimeSeconds: Double
    let subtitleTracks: [SubtitleTrackCandidate]
    let progressBox = NativePlaybackProgressBox()
}

struct JSDialogRequest: Identifiable {
    let id = UUID()
    let message: String
    let isConfirm: Bool
    let onAlertComplete: (() -> Void)?
    let onConfirmComplete: ((Bool) -> Void)?
}

@MainActor
final class LiveBrowserTab: Identifiable, ObservableObject {
    let id: UUID
    @Published var title: String
    @Published var urlString: String
    @Published var isHome: Bool
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var lastErrorMessage: String?
    @Published var hasPlayableVideo: Bool = false

    var capturedMedia: [MediaCandidate] = []
    let engine: WebKitEngineAdapter

    init(record: TabRecord, userAgent: String, adBlockEnabled: Bool, pageZoomPercent: Int) {
        self.id = record.id
        self.title = record.title
        self.urlString = record.urlString
        self.isHome = record.isHome
        self.engine = WebKitEngineAdapter(
            userAgent: userAgent,
            adBlockEnabled: adBlockEnabled,
            pageZoomPercent: pageZoomPercent
        )
    }

    var record: TabRecord {
        TabRecord(
            id: id,
            title: title,
            urlString: urlString,
            isHome: isHome,
            lastAccessedAt: Date()
        )
    }
}

@MainActor
final class BrowserStore: ObservableObject {
    static let maxTabs = 12

    @Published var tabs: [LiveBrowserTab] = []
    @Published var activeTabID: UUID?
    @Published var bookmarks: [BookmarkItem] = []
    @Published var history: [HistoryEntry] = []
    @Published var settings: BrowserSettings = BrowserSettings()

    @Published var cursorMode: CursorMode = .smart
    @Published var cursorPosition: CursorPoint = CursorPoint(x: 960, y: 540)
    @Published var cursorHighlightRect: CGRect?
    @Published var cursorHoverKind: CursorHoverKind = .default
    @Published var cursorClickPulse: Int = 0
    @Published var isToolbarFocused: Bool = false
    @Published var showTopBar: Bool = true
    @Published var focusRecoveryToken: Int = 0

    @Published var activeOverlay: BrowserOverlay = .none
    @Published var activeInputState: ActiveInputState = ActiveInputState()
    @Published var activeVideoSession: NativeVideoSession?
    @Published var isInlineVideoFullscreen: Bool = false
    @Published var showInlineVideoHUD: Bool = false
    @Published var activeJSDialog: JSDialogRequest?
    @Published var statusToast: String?
    @Published var updateAvailableTag: String?

    private var inlineHUDHideTask: Task<Void, Never>?
    private var isProbingVideoFullscreen: Bool = false
    private var cloakedHLSURLCache: Set<String> = []

    let updateService = AppUpdateService()
    var viewportSize: CGSize = CGSize(width: 1920, height: 1080)

    private let persistence: PersistenceStore
    private let telemetryCache = TelemetrySnapshotCache()
    private var adBlocker = AdBlockEngine()
    private var toastClearTask: Task<Void, Never>?
    private var lastUserClickUptime: TimeInterval = 0
    private var suppressFocusinKeyboardUntil: TimeInterval = 0

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dataDir = appSupport.appendingPathComponent("TVBrowserPro", isDirectory: true)
        self.persistence = PersistenceStore(baseDirectory: dataDir)

        self.settings = persistence.loadSettings()
        self.bookmarks = persistence.loadBookmarks()
        self.history = persistence.loadHistory()

        restoreSessionOrCreateHomeTab()
        registerTelemetry()
        scheduleStartupUpdateCheck()
    }

    private func scheduleStartupUpdateCheck() {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self else { return }
            self.updateService.checkForUpdates(silent: true)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if case .updateAvailable(let info) = self.updateService.status {
                self.updateAvailableTag = info.tagName
                self.showToast("Có bản cập nhật mới \(info.tagName) trên GitHub")
            }
        }
    }

    func checkForUpdatesNow() {
        updateService.checkForUpdates(silent: false)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard let self else { return }
            if case .updateAvailable(let info) = self.updateService.status {
                self.updateAvailableTag = info.tagName
            } else {
                self.updateAvailableTag = nil
            }
        }
    }

    var activeTab: LiveBrowserTab? {
        if let activeTabID, let match = tabs.first(where: { $0.id == activeTabID }) {
            return match
        }
        return tabs.first
    }

    var isCurrentPageBookmarked: Bool {
        guard let url = activeTab?.urlString, !url.isEmpty else { return false }
        return bookmarks.contains { $0.urlString.caseInsensitiveCompare(url) == .orderedSame }
    }

    // MARK: - Session & Tabs

    private func restoreSessionOrCreateHomeTab() {
        if let snapshot = persistence.loadSession(), !snapshot.tabs.isEmpty {
            let restored = snapshot.tabs.prefix(Self.maxTabs).map { makeLiveTab(from: $0) }
            self.tabs = Array(restored)
            if let wantedID = snapshot.activeTabID, tabs.contains(where: { $0.id == wantedID }) {
                self.activeTabID = wantedID
            } else {
                self.activeTabID = tabs.first?.id
            }
            for tab in tabs where !tab.isHome && !tab.urlString.isEmpty {
                if let url = URL(string: tab.urlString) {
                    tab.engine.load(url: url)
                }
            }
            TVBPLogger.shared.info("TABS", "Restored \(tabs.count) tab(s) from saved session")
        } else {
            let homeTab = makeLiveTab(from: TabRecord())
            self.tabs = [homeTab]
            self.activeTabID = homeTab.id
            TVBPLogger.shared.info("TABS", "Initialized fresh Home tab")
        }
    }

    private func makeLiveTab(from record: TabRecord) -> LiveBrowserTab {
        let tab = LiveBrowserTab(
            record: record,
            userAgent: settings.userAgentProfile.userAgentString,
            adBlockEnabled: settings.adBlockerEnabled,
            pageZoomPercent: settings.pageZoomPercent
        )
        tab.engine.delegate = self
        return tab
    }

    func persistSession() {
        let snap = SessionSnapshot(tabs: tabs.map(\.record), activeTabID: activeTabID)
        persistence.saveSession(snap)
        syncTelemetrySnapshot()
    }

    @discardableResult
    func createNewTab(urlString: String? = nil, switchToNew: Bool = true) -> LiveBrowserTab {
        if tabs.count >= Self.maxTabs, let oldest = tabs.first(where: { $0.id != activeTabID }) {
            closeTab(id: oldest.id)
        }

        let record = TabRecord(
            title: urlString == nil ? "Home" : URLResolver.displayAddress(for: urlString ?? ""),
            urlString: urlString ?? "",
            isHome: urlString == nil
        )
        let tab = makeLiveTab(from: record)
        tabs.append(tab)
        if switchToNew {
            activeTabID = tab.id
            isToolbarFocused = false
        }
        if let urlString, let url = URL(string: urlString) {
            tab.isHome = false
            tab.engine.load(url: url)
        }
        persistSession()
        TVBPLogger.shared.info("TABS", "Created tab \(tab.id.uuidString.prefix(6)) total=\(tabs.count)")
        return tab
    }

    func selectTab(id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        activeTabID = id
        activeOverlay = .none
        isToolbarFocused = false
        cursorHighlightRect = nil
        persistSession()
    }

    func closeTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removed = tabs.remove(at: idx)
        removed.engine.teardown()
        TVBPLogger.shared.info("TABS", "Closed tab \(id.uuidString.prefix(6)) remaining=\(tabs.count)")

        if tabs.isEmpty {
            let fresh = makeLiveTab(from: TabRecord())
            tabs = [fresh]
            activeTabID = fresh.id
        } else if activeTabID == id {
            let nextIdx = min(idx, tabs.count - 1)
            activeTabID = tabs[nextIdx].id
        }
        persistSession()
    }

    // MARK: - Navigation

    func openInput(_ rawInput: String, inNewTab: Bool = false) {
        let resolution = URLResolver.resolve(rawInput, searchEngine: settings.searchEngine)
        let targetURL: URL
        switch resolution {
        case .navigate(let url):
            targetURL = url
        case .search(let url, _):
            targetURL = url
        case .invalid:
            showToast("URL không hợp lệ")
            TVBPLogger.shared.warn("NAV", "Rejected invalid omnibox input: \(rawInput)")
            return
        }

        activeOverlay = .none
        isToolbarFocused = false
        isInlineVideoFullscreen = false
        cursorHighlightRect = nil
        cursorPosition = CursorPoint(x: Double(viewportSize.width) * 0.5, y: 200)

        let targetTab: LiveBrowserTab
        if inNewTab {
            targetTab = createNewTab(urlString: targetURL.absoluteString, switchToNew: true)
            return
        } else if let current = activeTab {
            targetTab = current
        } else {
            targetTab = createNewTab(urlString: targetURL.absoluteString, switchToNew: true)
            return
        }

        targetTab.isHome = false
        targetTab.urlString = targetURL.absoluteString
        targetTab.title = URLResolver.displayAddress(for: targetURL.absoluteString)
        targetTab.lastErrorMessage = nil
        targetTab.capturedMedia.removeAll()
        targetTab.engine.load(url: targetURL)
        persistSession()
        TVBPLogger.shared.info("NAV", "Loading \(targetURL.absoluteString)")
    }

    func goHome() {
        guard let tab = activeTab else { return }
        exitInlineVideoIfNeeded()
        tab.engine.stopLoading()
        tab.isHome = true
        tab.title = "Home"
        tab.isLoading = false
        tab.estimatedProgress = 0
        activeOverlay = .none
        isToolbarFocused = false
        persistSession()
    }

    func goBack() {
        guard let tab = activeTab, !tab.isHome else { return }
        if isInlineVideoFullscreen {
            exitInlineVideoIfNeeded()
            return
        }
        if tab.canGoBack {
            cursorHighlightRect = nil
            tab.engine.goBack()
        } else {
            goHome()
        }
    }

    func goForward() {
        guard let tab = activeTab, !tab.isHome, tab.canGoForward else { return }
        cursorHighlightRect = nil
        tab.engine.goForward()
    }

    func reloadOrStop() {
        guard let tab = activeTab, !tab.isHome else { return }
        if tab.isLoading {
            tab.engine.stopLoading()
        } else {
            tab.engine.reload()
        }
    }

    // MARK: - Bookmarks & History

    func toggleBookmarkForCurrentPage() {
        guard let tab = activeTab, !tab.isHome, !tab.urlString.isEmpty else {
            showToast("Hãy mở một trang web để lưu Bookmark")
            return
        }
        if let idx = bookmarks.firstIndex(where: { $0.urlString.caseInsensitiveCompare(tab.urlString) == .orderedSame }) {
            let removed = bookmarks.remove(at: idx)
            persistence.saveBookmarks(bookmarks)
            showToast("Đã bỏ lưu: \(removed.title)")
        } else {
            let palette = ["#38BDF8", "#6366F1", "#10B981", "#F59E0B", "#EC4899", "#8B5CF6"]
            let color = palette[bookmarks.count % palette.count]
            let title = tab.title.isEmpty ? URLResolver.displayAddress(for: tab.urlString) : tab.title
            let item = BookmarkItem(title: title, urlString: tab.urlString, accentHex: color)
            bookmarks.insert(item, at: 0)
            persistence.saveBookmarks(bookmarks)
            showToast("Đã lưu Bookmark: \(title)")
        }
    }

    func removeBookmark(id: UUID) {
        bookmarks.removeAll { $0.id == id }
        persistence.saveBookmarks(bookmarks)
    }

    func removeHistoryEntry(id: UUID) {
        history.removeAll { $0.id == id }
        persistence.saveHistory(history)
    }

    func clearHistory() {
        history.removeAll()
        persistence.saveHistory([])
        showToast("Đã xóa toàn bộ lịch sử")
    }

    var isCurrentSiteAdBlockWhitelisted: Bool {
        guard let url = activeTab?.urlString, !url.isEmpty else { return false }
        return AdBlockEngine.isHost(url, whitelistedIn: settings.adBlockWhitelistedHosts)
    }

    var isAdBlockActiveForCurrentSite: Bool {
        settings.adBlockerEnabled && !isCurrentSiteAdBlockWhitelisted
    }

    func toggleAdBlockForCurrentSite() {
        guard let tab = activeTab, !tab.isHome, !tab.urlString.isEmpty else { return }
        let host = AdBlockEngine.normalizeSiteHost(tab.urlString)
        guard !host.isEmpty else { return }

        if AdBlockEngine.isHost(host, whitelistedIn: settings.adBlockWhitelistedHosts) {
            updateSettings { s in
                s.adBlockWhitelistedHosts.removeAll { AdBlockEngine.normalizeSiteHost($0) == host || host.hasSuffix(".\(AdBlockEngine.normalizeSiteHost($0))") }
            }
            tab.engine.setAdBlockCosmeticEnabled(settings.adBlockerEnabled)
            showToast("Đã BẬT chặn quảng cáo cho \(host)")
            TVBPLogger.shared.info("ADBLOCK", "Removed \(host) from AdBlock whitelist")
        } else {
            updateSettings { s in
                s.adBlockWhitelistedHosts.append(host)
            }
            tab.engine.setAdBlockCosmeticEnabled(false)
            showToast("Đã TẮT chặn quảng cáo riêng cho \(host) — đang tải lại")
            TVBPLogger.shared.info("ADBLOCK", "Added \(host) to AdBlock whitelist")
        }
        tab.engine.reload()
    }

    // MARK: - Settings & Privacy

    func updateSettings(_ mutate: (inout BrowserSettings) -> Void) {
        let oldUA = settings.userAgentProfile
        let oldAdBlock = settings.adBlockerEnabled
        let oldZoom = settings.pageZoomPercent
        let oldTikTokAutoNext = settings.tikTokAutoNextEnabled
        mutate(&settings)
        persistence.saveSettings(settings)

        for tab in tabs {
            if settings.userAgentProfile != oldUA {
                tab.engine.setUserAgent(settings.userAgentProfile.userAgentString)
            }
            let effectiveAdBlock = settings.adBlockerEnabled && !AdBlockEngine.isHost(tab.urlString, whitelistedIn: settings.adBlockWhitelistedHosts)
            if settings.adBlockerEnabled != oldAdBlock {
                tab.engine.setAdBlockCosmeticEnabled(effectiveAdBlock)
            }
            if settings.pageZoomPercent != oldZoom {
                tab.engine.setPageZoom(percent: settings.pageZoomPercent)
            }
            if settings.tikTokAutoNextEnabled != oldTikTokAutoNext {
                tab.engine.setTikTokAutoNextEnabled(settings.tikTokAutoNextEnabled)
            }
        }
        TVBPLogger.shared.info("SETTINGS", "Updated settings: engine=\(settings.searchEngine.rawValue) ua=\(settings.userAgentProfile.rawValue) adblock=\(settings.adBlockerEnabled) zoom=\(settings.pageZoomPercent)%")
    }

    func clearWebsiteCache() {
        TVBPWebKitView.clearAllWebsiteData { [weak self] in
            Task { @MainActor in
                TVBPLogger.shared.info("PRIVACY", "Cleared WebKit website data & cache")
                self?.showToast("Đã xóa bộ nhớ đệm web")
            }
        }
    }

    func clearWebsiteCookies() {
        TVBPWebKitView.clearAllCookies { [weak self] in
            Task { @MainActor in
                TVBPLogger.shared.info("PRIVACY", "Cleared WebKit cookies")
                self?.showToast("Đã xóa Cookies")
            }
        }
    }

    // MARK: - Cursor, Scroll & Siri Remote Input

    func updateViewport(_ size: CGSize) {
        guard size.width > 100, size.height > 100 else { return }
        viewportSize = size
        let vp = currentCursorViewport()
        cursorPosition = CursorPoint(
            x: min(max(0, cursorPosition.x), vp.width - 1),
            y: min(max(vp.topInset, cursorPosition.y), vp.height - 1)
        )
    }

    private func currentCursorViewport() -> CursorViewport {
        CursorViewport(
            width: Double(viewportSize.width),
            height: Double(viewportSize.height),
            topInset: showTopBar ? (isToolbarFocused ? 88 : 56) : 0,
            bottomInset: 0
        )
    }

    func toggleCursorMode() {
        cursorMode = cursorMode.nextMode
        cursorHighlightRect = nil
        switch cursorMode {
        case .smart:
            showToast("Smart D-Pad · Lên/Xuống/Trái/Phải nhảy vào nút & cuộn trang")
        case .cursor:
            showToast("Chuột tự do · Vuốt hoặc bấm mũi tên để di con trỏ")
        case .scroll:
            showToast("Cuộn trang · Lên/Xuống để cuộn nhanh (Select để thoát)")
        }
        syncTelemetrySnapshot()
    }

    func setCursorMode(_ mode: CursorMode) {
        cursorMode = mode
        cursorHighlightRect = nil
        syncTelemetrySnapshot()
    }

    func stepDirection(_ direction: SpatialDirection, continuous: Bool = false, linearSpeed: Double? = nil) {
        guard let tab = activeTab, !tab.isHome, activeOverlay == .none, !isToolbarFocused else { return }

        if cursorMode == .scroll {
            let step: CGFloat = continuous ? 36 : 260
            let dx: CGFloat = (direction == .left ? -step : (direction == .right ? step : 0))
            let dy: CGFloat = (direction == .up ? -step : (direction == .down ? step : 0))
            tab.engine.scrollBy(dx: dx, dy: dy, at: webViewPoint(fromScreenPoint: cursorPosition))
            return
        }

        if cursorMode == .cursor || continuous {
            cursorHighlightRect = nil
            let step: Double = continuous ? (linearSpeed ?? 8.0) : 28.0
            let dx = (direction == .left ? -step : (direction == .right ? step : 0))
            let dy = (direction == .up ? -step : (direction == .down ? step : 0))
            moveCursorLinear(deltaX: dx, deltaY: dy, clearHighlight: true)
            return
        }

        let webPt = webViewPoint(fromScreenPoint: cursorPosition)
        tab.engine.spatialNavigate(direction: direction, from: webPt) { [weak self] nav in
            Task { @MainActor in
                guard let self else { return }
                let topOffset = self.showTopBar ? (self.isToolbarFocused ? 88.0 : 56.0) : 0.0
                if nav.found {
                    self.cursorPosition = CursorPoint(
                        x: min(max(8, Double(nav.targetPoint.x)), Double(self.viewportSize.width) - 8),
                        y: min(max(topOffset + 8, Double(nav.targetPoint.y) + topOffset), Double(self.viewportSize.height) - 8)
                    )
                    if let rect = nav.highlightRect {
                        self.cursorHighlightRect = CGRect(
                            x: rect.origin.x,
                            y: rect.origin.y + topOffset,
                            width: rect.width,
                            height: rect.height
                        )
                    } else {
                        self.cursorHighlightRect = nil
                    }
                    self.cursorHoverKind = nav.hoverKind
                } else {
                    self.cursorHighlightRect = nil
                    if !nav.scrolled {
                        let nudge = 44.0
                        let dx = (direction == .left ? -nudge : (direction == .right ? nudge : 0))
                        let dy = (direction == .up ? -nudge : (direction == .down ? nudge : 0))
                        self.moveCursorLinear(deltaX: dx, deltaY: dy, clearHighlight: true)
                    }
                }
            }
        }
    }

    func moveCursor(deltaX: Double, deltaY: Double, clearHighlight: Bool = true) {
        guard let tab = activeTab, !tab.isHome, activeOverlay == .none, !isToolbarFocused else { return }
        if cursorMode == .scroll {
            tab.engine.scrollBy(dx: CGFloat(deltaX * 2.0), dy: CGFloat(deltaY * 2.0), at: webViewPoint(fromScreenPoint: cursorPosition))
            return
        }
        if clearHighlight {
            cursorHighlightRect = nil
        }

        let vp = currentCursorViewport()
        let step = CursorPhysics.applyMove(
            current: cursorPosition,
            deltaX: deltaX,
            deltaY: deltaY,
            sensitivity: settings.cursorSensitivity,
            viewport: vp
        )
        applyCursorStepResult(step, on: tab)
    }

    func moveCursorLinear(deltaX: Double, deltaY: Double, clearHighlight: Bool = true) {
        guard let tab = activeTab, !tab.isHome, activeOverlay == .none, !isToolbarFocused else { return }
        if clearHighlight {
            cursorHighlightRect = nil
        }

        let vp = currentCursorViewport()
        let step = CursorPhysics.applyLinearStep(
            current: cursorPosition,
            deltaX: deltaX,
            deltaY: deltaY,
            sensitivity: settings.cursorSensitivity,
            viewport: vp
        )
        applyCursorStepResult(step, on: tab)
    }

    private func applyCursorStepResult(_ step: CursorStepResult, on tab: LiveBrowserTab) {
        cursorPosition = step.position

        let webPoint = webViewPoint(fromScreenPoint: step.position)
        if abs(step.autoScrollDeltaX) > 0.5 || abs(step.autoScrollDeltaY) > 0.5 {
            tab.engine.scrollBy(dx: CGFloat(step.autoScrollDeltaX), dy: CGFloat(step.autoScrollDeltaY), at: webPoint)
        }

        tab.engine.hoverAt(point: webPoint) { [weak self] kind in
            Task { @MainActor in
                self?.cursorHoverKind = kind
            }
        }
    }

    func scrollActivePage(dx: Double, dy: Double) {
        guard let tab = activeTab, !tab.isHome else { return }
        cursorHighlightRect = nil
        tab.engine.scrollBy(dx: CGFloat(dx), dy: CGFloat(dy), at: webViewPoint(fromScreenPoint: cursorPosition))
    }

    func clickAtCursor() {
        guard let tab = activeTab, !tab.isHome, activeOverlay == .none else { return }
        cursorClickPulse &+= 1
        lastUserClickUptime = ProcessInfo.processInfo.systemUptime
        let webPoint = webViewPoint(fromScreenPoint: cursorPosition)
        TVBPLogger.shared.debug("INPUT", "Cursor click at web=(\(Int(webPoint.x)),\(Int(webPoint.y)))")

        tab.engine.tapAt(point: webPoint) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                if result.isTextInput, let state = result.inputState {
                    self.presentNativeWebInputKeyboard(for: state)
                }
            }
        }
    }

    /// Directly opens Apple TV's default full-screen keyboard (auto-triggering iPhone Continuity Keyboard)
    /// for entering a URL or Google search query.
    func presentNativeOmniboxKeyboard(inNewTab: Bool = false) {
        activeOverlay = .none
        isToolbarFocused = false
        let initial = (activeTab?.isHome == false) ? (activeTab?.urlString ?? "") : ""
        NativeTVKeyboardPresenter.shared.present(
            title: "Nhập địa chỉ web hoặc tìm với \(settings.searchEngine.displayName)",
            placeholder: "Ví dụ: youtube.com hoặc từ khóa Google...",
            initialText: initial,
            mode: .urlOrSearch
        ) { [weak self] text, didSubmit, cancelled in
            Task { @MainActor in
                guard let self else { return }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.isToolbarFocused = false
                self.focusRecoveryToken &+= 1
                if didSubmit && !trimmed.isEmpty {
                    self.openInput(trimmed, inNewTab: inNewTab)
                } else if !cancelled && !trimmed.isEmpty && trimmed != initial {
                    self.openInput(trimmed, inNewTab: inNewTab)
                }
            }
        }
    }

    /// Directly opens Apple TV's default full-screen keyboard (auto-triggering iPhone Continuity Keyboard)
    /// for an active `<input>` / `<textarea>` / `contenteditable` field inside the webpage.
    func presentNativeWebInputKeyboard(for state: ActiveInputState) {
        if NativeTVKeyboardPresenter.shared.isPresenting {
            return
        }
        activeInputState = state
        activeOverlay = .none
        isToolbarFocused = false
        let now = ProcessInfo.processInfo.systemUptime
        suppressFocusinKeyboardUntil = now + 2.0

        let fieldTitle = state.placeholder.isEmpty ? "Nhập nội dung" : state.placeholder
        let isMultiline = (state.inputType.lowercased() == "textarea")

        NativeTVKeyboardPresenter.shared.present(
            title: fieldTitle,
            placeholder: fieldTitle,
            initialText: state.value,
            mode: .webInput(inputType: state.inputType)
        ) { [weak self] text, didSubmit, cancelled in
            Task { @MainActor in
                guard let self else { return }
                self.suppressFocusinKeyboardUntil = ProcessInfo.processInfo.systemUptime + 1.2
                self.focusRecoveryToken &+= 1
                if cancelled && !didSubmit {
                    return
                }
                let shouldSubmit = didSubmit && !isMultiline
                self.submitWebInput(text: text, fieldID: state.fieldID, submit: shouldSubmit)
            }
        }
    }

    func submitWebInput(text: String, fieldID: String?, submit: Bool) {
        guard let tab = activeTab else { return }
        activeInputState.value = text
        suppressFocusinKeyboardUntil = ProcessInfo.processInfo.systemUptime + 1.0
        tab.engine.setInputValue(text, fieldID: fieldID ?? activeInputState.fieldID, submit: submit) { [weak self] ok in
            Task { @MainActor in
                if !ok {
                    TVBPLogger.shared.warn("INPUT", "No active DOM input accepted text update")
                }
                if submit {
                    self?.activeOverlay = .none
                    self?.activeInputState.isFocused = false
                }
            }
        }
    }

    private func webViewPoint(fromScreenPoint point: CursorPoint) -> CGPoint {
        let topOffset = showTopBar ? (isToolbarFocused ? 88.0 : 56.0) : 0.0
        return CGPoint(x: point.x, y: max(0, point.y - topOffset))
    }

    // MARK: - HTML5 Video & Native Fullscreen Handover

    func triggerFullscreenVideo(atScreenPoint point: CursorPoint? = nil) {
        guard let tab = activeTab, !tab.isHome else { return }
        let webPt = point.map { webViewPoint(fromScreenPoint: $0) }
        TVBPLogger.shared.info("VIDEO", "Inspecting page for playable video stream...")

        tab.engine.extractActiveVideo(at: webPt) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                var all = result.candidates
                all.append(contentsOf: tab.capturedMedia.reversed())
                if self.settings.preferNativeVideoPlayer,
                   let best = MediaStreamClassifier.pickBestNativeCandidate(from: all),
                   let streamURL = URL(string: best.urlString) {
                    self.launchNativeVideoPlayer(for: tab, candidate: best, streamURL: streamURL)
                } else if result.hasVideoElement || !tab.capturedMedia.isEmpty {
                    TVBPLogger.shared.info("VIDEO", "Stream is MSE/iframe-only; entering inline CSS HTML5 fullscreen")
                    self.enterInlineVideoFullscreen(on: tab)
                } else {
                    self.showToast("Không tìm thấy video đang phát trên trang này")
                    TVBPLogger.shared.warn("VIDEO", "No video element or direct HLS/MP4 stream found")
                }
            }
        }
    }

    private func enterInlineVideoFullscreen(on tab: LiveBrowserTab) {
        guard !isInlineVideoFullscreen else { return }
        isInlineVideoFullscreen = true
        showTopBar = false
        isToolbarFocused = false
        activeOverlay = .none
        tab.engine.enterInlineVideoFullscreen { [weak self] mode in
            Task { @MainActor in
                guard let self else { return }
                TVBPLogger.shared.info("VIDEO", "Inline CSS fullscreen result: \(mode)")
                if mode == "none" {
                    // Never leave user without cursor if no video/iframe could be expanded.
                    self.isInlineVideoFullscreen = false
                    self.showInlineVideoHUD = false
                    self.showTopBar = true
                    self.focusRecoveryToken &+= 1
                    self.showToast("Không thể phóng lớn khung phát trên trang này")
                } else {
                    self.pulseInlineVideoHUD()
                }
                self.syncTelemetrySnapshot()
            }
        }
    }

    private func pulseInlineVideoHUD() {
        showInlineVideoHUD = true
        inlineHUDHideTask?.cancel()
        inlineHUDHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            self?.showInlineVideoHUD = false
        }
    }

    private func probeHLSImageCloaked(streamURL: URL, pageURL: URL?, userAgent: String, completion: @escaping (Bool) -> Void) {
        guard MediaStreamClassifier.classifyKind(urlString: streamURL.absoluteString) == "hls" else {
            completion(false)
            return
        }
        var req = URLRequest(url: streamURL, timeoutInterval: 2.2)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let pageURL {
            req.setValue(pageURL.absoluteString, forHTTPHeaderField: "Referer")
            if let scheme = pageURL.scheme, let host = pageURL.host {
                req.setValue("\(scheme)://\(host)", forHTTPHeaderField: "Origin")
            }
        }
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data, let text = String(data: data.prefix(4096), encoding: .utf8) else {
                completion(false)
                return
            }
            completion(MediaStreamClassifier.isHLSManifestImageCloaked(text))
        }.resume()
    }

    private func launchNativeVideoPlayer(for tab: LiveBrowserTab, candidate: MediaCandidate, streamURL: URL) {
        if isInlineVideoFullscreen || activeVideoSession != nil || isProbingVideoFullscreen {
            return
        }
        let pageURL = URL(string: candidate.pageURLString) ?? tab.engine.currentURL
        let ua = settings.userAgentProfile.userAgentString
        let urlKey = streamURL.absoluteString

        if cloakedHLSURLCache.contains(urlKey) {
            TVBPLogger.shared.info("VIDEO", "Cached image-cloaked HLS; entering instant inline HTML5 fullscreen")
            enterInlineVideoFullscreen(on: tab)
            return
        }

        isProbingVideoFullscreen = true
        probeHLSImageCloaked(streamURL: streamURL, pageURL: pageURL, userAgent: ua) { [weak self] isCloaked in
            Task { @MainActor in
                guard let self else { return }
                self.isProbingVideoFullscreen = false
                if isCloaked {
                    self.cloakedHLSURLCache.insert(urlKey)
                    TVBPLogger.shared.info("VIDEO", "Detected image-cloaked HLS segments (.png/.jpg); using instant inline HTML5 fullscreen (preserves subtitles & exact timestamp)")
                    self.enterInlineVideoFullscreen(on: tab)
                    return
                }

                TVBPLogger.shared.info("VIDEO", "Launching native AVPlayer for \(candidate.kind.uppercased()) (dur=\(Int(candidate.durationSeconds))s, pos=\(Int(candidate.currentTimeSeconds))s, src=\(candidate.source)): \(streamURL.absoluteString.prefix(140))")
                tab.engine.pauseAllVideosForNativeHandover()

                TVBPWebKitView.fetchAllCookies { [weak self] cookies in
                    Task { @MainActor in
                        guard let self else { return }
                        self.activeVideoSession = NativeVideoSession(
                            tabID: tab.id,
                            streamURL: streamURL,
                            pageURL: pageURL,
                            userAgent: ua,
                            cookies: cookies,
                            startTimeSeconds: candidate.currentTimeSeconds,
                            subtitleTracks: candidate.subtitleTracks
                        )
                        self.syncTelemetrySnapshot()
                    }
                }
            }
        }
    }

    func dismissNativeVideoPlayer(resumeAt seconds: Double?) {
        guard let session = activeVideoSession else { return }
        let resolvedSeconds: Double?
        if let seconds, seconds.isFinite, seconds >= 1.0 {
            resolvedSeconds = seconds
        } else {
            resolvedSeconds = session.progressBox.resolvedResumeSeconds()
        }
        activeVideoSession = nil
        activeOverlay = .none
        isToolbarFocused = false
        showTopBar = true
        focusRecoveryToken &+= 1
        if let tab = tabs.first(where: { $0.id == session.tabID }) {
            if let s = resolvedSeconds {
                // Keep capturedMedia's timestamp in sync so immediate re-fullscreen resumes seamlessly.
                for idx in tab.capturedMedia.indices where tab.capturedMedia[idx].urlString == session.streamURL.absoluteString {
                    let old = tab.capturedMedia[idx]
                    tab.capturedMedia[idx] = MediaCandidate(
                        urlString: old.urlString,
                        pageURLString: old.pageURLString,
                        kind: old.kind,
                        source: old.source,
                        durationSeconds: old.durationSeconds,
                        currentTimeSeconds: s,
                        subtitleTracks: old.subtitleTracks
                    )
                }
            }
            tab.engine.resumePageVideoAfterNativeDismiss(at: resolvedSeconds)
            let posText = resolvedSeconds.map { "\(Int($0))s" } ?? "unchanged position"
            TVBPLogger.shared.info("VIDEO", "Handed playback back to webpage at \(posText) (restoring cursor & focus)")
        }
        syncTelemetrySnapshot()
    }

    func fallbackFromNativeToInlineVideo() {
        guard let session = activeVideoSession else { return }
        activeVideoSession = nil
        focusRecoveryToken &+= 1
        if let tab = tabs.first(where: { $0.id == session.tabID }) {
            tab.engine.resumePageVideoAfterNativeDismiss(at: nil)
            enterInlineVideoFullscreen(on: tab)
        }
    }

    func exitInlineVideoIfNeeded() {
        guard isInlineVideoFullscreen else { return }
        isInlineVideoFullscreen = false
        showInlineVideoHUD = false
        inlineHUDHideTask?.cancel()
        showTopBar = true
        isToolbarFocused = false
        focusRecoveryToken &+= 1
        activeTab?.engine.exitInlineVideoFullscreen()
        syncTelemetrySnapshot()
    }

    func controlInlineVideo(_ action: String) {
        activeTab?.engine.controlInlineVideo(action: action)
        pulseInlineVideoHUD()
    }

    // MARK: - Toast & Telemetry

    func showToast(_ message: String) {
        statusToast = message
        toastClearTask?.cancel()
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            self?.statusToast = nil
        }
        syncTelemetrySnapshot()
    }

    private func syncTelemetrySnapshot() {
        telemetryCache.update([
            "tabCount": tabs.count,
            "activeURL": activeTab?.urlString ?? "",
            "activeTitle": activeTab?.title ?? "Home",
            "cursorMode": cursorMode.displayName,
            "nativeVideoActive": (activeVideoSession != nil),
            "updateAvailable": updateService.isUpdateAvailable,
            "latestReleaseTag": updateService.latestRelease?.tagName ?? ""
        ])
    }

    private func registerTelemetry() {
        syncTelemetrySnapshot()
        let cache = telemetryCache
        TVBPLogger.shared.setHealthProvider {
            cache.snapshot()
        }
    }
}

private final class TelemetrySnapshotCache: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    func update(_ next: [String: Any]) {
        lock.lock()
        values = next
        lock.unlock()
    }

    func snapshot() -> [String: Any] {
        lock.lock()
        let copy = values
        lock.unlock()
        return copy
    }
}

// MARK: - BrowserEngineAdapterDelegate

extension BrowserStore: BrowserEngineAdapterDelegate {
    func engine(_ engine: BrowserEngineAdapter, shouldAllowNavigationTo url: URL, isMainFrame: Bool) -> Bool {
        guard URLResolver.isAllowedNavigationScheme(url) else {
            TVBPLogger.shared.warn("NAV", "Blocked disallowed scheme: \(url.absoluteString)")
            return false
        }
        let pageHost = engine.currentURL?.host
        if settings.adBlockerEnabled && adBlocker.shouldBlock(
            url: url,
            isMainFrame: isMainFrame,
            pageHost: pageHost,
            whitelistedHosts: settings.adBlockWhitelistedHosts
        ) {
            TVBPLogger.shared.debug("ADBLOCK", "Blocked ad subframe: \(url.host ?? url.absoluteString)")
            return false
        }
        return true
    }

    func engine(_ engine: BrowserEngineAdapter, didRequestNewTabWith url: URL) {
        TVBPLogger.shared.info("TABS", "Opening target=_blank in new tab: \(url.absoluteString)")
        createNewTab(urlString: url.absoluteString, switchToNew: true)
    }

    func engine(_ engine: BrowserEngineAdapter, didUpdateNavigationState url: URL?, title: String?, progress: Double, isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        guard let tab = tabs.first(where: { ($0.engine as AnyObject) === (engine as AnyObject) }) else { return }
        tab.estimatedProgress = progress
        tab.isLoading = isLoading
        tab.canGoBack = canGoBack
        tab.canGoForward = canGoForward
        if let urlStr = url?.absoluteString, !urlStr.isEmpty, urlStr != "about:blank" {
            let oldBase = tab.urlString.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
            let newBase = urlStr.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
            if !oldBase.isEmpty && oldBase != newBase {
                tab.capturedMedia.removeAll()
                tab.hasPlayableVideo = false
            }
            tab.urlString = urlStr
            tab.isHome = false
        }
        if let title, !title.isEmpty {
            tab.title = title
        }
    }

    func engine(_ engine: BrowserEngineAdapter, didFinishLoad url: URL?, title: String?) {
        guard let tab = tabs.first(where: { ($0.engine as AnyObject) === (engine as AnyObject) }) else { return }
        tab.isLoading = false
        tab.estimatedProgress = 1.0
        tab.lastErrorMessage = nil
        if tab.id == activeTabID {
            cursorHighlightRect = nil
        }
        if let urlStr = url?.absoluteString, !urlStr.isEmpty, urlStr != "about:blank" {
            tab.urlString = urlStr
            let effectiveAdBlock = settings.adBlockerEnabled && !AdBlockEngine.isHost(urlStr, whitelistedIn: settings.adBlockWhitelistedHosts)
            tab.engine.setAdBlockCosmeticEnabled(effectiveAdBlock)
            tab.engine.setTikTokAutoNextEnabled(settings.tikTokAutoNextEnabled)
            let cleanTitle = (title?.isEmpty == false) ? title! : URLResolver.displayAddress(for: urlStr)
            tab.title = cleanTitle
            history = persistence.recordVisit(title: cleanTitle, urlString: urlStr, existing: history)
            persistSession()
            TVBPLogger.shared.info("NAV", "Finished load: \(urlStr) [\(cleanTitle)]")
        }
    }

    func engine(_ engine: BrowserEngineAdapter, didFailLoad error: Error, isProvisional: Bool) {
        let nsErr = error as NSError
        // NSURLErrorCancelled (-999) happens routinely during redirects/new navigations.
        if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
            return
        }
        guard let tab = tabs.first(where: { ($0.engine as AnyObject) === (engine as AnyObject) }) else { return }
        tab.isLoading = false
        tab.lastErrorMessage = "\(nsErr.localizedDescription) (\(nsErr.domain) \(nsErr.code))"
        TVBPLogger.shared.error("WEBKIT", "Navigation failed (provisional=\(isProvisional)): \(nsErr.domain) code=\(nsErr.code) — \(nsErr.localizedDescription)")
        showToast("Lỗi tải trang: \(nsErr.localizedDescription)")
    }

    func engineWebContentProcessDidTerminate(_ engine: BrowserEngineAdapter) {
        guard let tab = tabs.first(where: { ($0.engine as AnyObject) === (engine as AnyObject) }) else { return }
        TVBPLogger.shared.error("WEBKIT", "WebContent process terminated for tab \(tab.urlString); reloading automatically")
        showToast("WebKit vừa khởi động lại tiến trình — đang tải lại trang")
        tab.engine.reload()
    }

    func engine(_ engine: BrowserEngineAdapter, didCaptureMedia candidate: MediaCandidate) {
        guard let tab = tabs.first(where: { ($0.engine as AnyObject) === (engine as AnyObject) }) else { return }
        let existing = tab.capturedMedia.first(where: { $0.urlString == candidate.urlString })
        let merged = MediaCandidate(
            urlString: candidate.urlString,
            pageURLString: candidate.pageURLString.isEmpty ? (existing?.pageURLString ?? "") : candidate.pageURLString,
            kind: candidate.kind,
            source: candidate.source,
            durationSeconds: candidate.durationSeconds > 0 ? candidate.durationSeconds : (existing?.durationSeconds ?? 0),
            currentTimeSeconds: candidate.currentTimeSeconds > 0 ? candidate.currentTimeSeconds : (existing?.currentTimeSeconds ?? 0),
            subtitleTracks: candidate.subtitleTracks.isEmpty ? (existing?.subtitleTracks ?? []) : candidate.subtitleTracks
        )
        tab.capturedMedia.removeAll(where: { $0.urlString == candidate.urlString })
        tab.capturedMedia.append(merged)
        if tab.capturedMedia.count > 25 {
            tab.capturedMedia.removeFirst()
        }
        tab.hasPlayableVideo = tab.capturedMedia.contains(where: { MediaStreamClassifier.isAVPlayerDirectPlayable($0) })
        TVBPLogger.shared.debug("VIDEO", "Captured \(merged.kind) stream (\(merged.source), dur=\(Int(merged.durationSeconds))s): \(merged.urlString.prefix(120))")
    }

    func engine(_ engine: BrowserEngineAdapter, didRequestVideoFullscreen candidate: MediaCandidate) {
        guard let tab = tabs.first(where: { ($0.engine as AnyObject) === (engine as AnyObject) }), tab.id == activeTabID else { return }
        if settings.preferNativeVideoPlayer && MediaStreamClassifier.isAVPlayerDirectPlayable(candidate),
           let url = URL(string: candidate.urlString) {
            launchNativeVideoPlayer(for: tab, candidate: candidate, streamURL: url)
        } else {
            triggerFullscreenVideo(atScreenPoint: nil)
        }
    }

    func engine(_ engine: BrowserEngineAdapter, didUpdateFocusedInput state: ActiveInputState) {
        guard let tab = tabs.first(where: { ($0.engine as AnyObject) === (engine as AnyObject) }), tab.id == activeTabID else { return }
        activeInputState = state

        // Catch sites (YouTube, Google, React SPAs) that focus an <input> asynchronously right after user click.
        let now = ProcessInfo.processInfo.systemUptime
        if state.isFocused
            && activeOverlay == .none
            && !isToolbarFocused
            && !NativeTVKeyboardPresenter.shared.isPresenting
            && (now - lastUserClickUptime) <= 1.25
            && now >= suppressFocusinKeyboardUntil {
            presentNativeWebInputKeyboard(for: state)
        }
    }

    func engine(_ engine: BrowserEngineAdapter, didReceiveJSLog level: LogLevel, message: String, url: String) {
        TVBPLogger.shared.log(level: level, category: "JS", message: "\(message) (\(url.prefix(80)))")
    }

    func engine(_ engine: BrowserEngineAdapter, didRequestJSAlert message: String, completion: @escaping () -> Void) {
        activeJSDialog = JSDialogRequest(message: message, isConfirm: false, onAlertComplete: completion, onConfirmComplete: nil)
    }

    func engine(_ engine: BrowserEngineAdapter, didRequestJSConfirm message: String, completion: @escaping (Bool) -> Void) {
        activeJSDialog = JSDialogRequest(message: message, isConfirm: true, onAlertComplete: nil, onConfirmComplete: completion)
    }
}

// MARK: - iPhoneRemoteDelegate

extension BrowserStore: iPhoneRemoteDelegate {
    func remoteStateSnapshot() -> [String: Any] {
        let tabsJSON: [[String: Any]] = tabs.map { t in
            [
                "id": t.id.uuidString,
                "title": t.title,
                "urlString": t.urlString,
                "isHome": t.isHome,
                "isActive": t.id == activeTabID
            ]
        }
        let bmJSON: [[String: Any]] = bookmarks.map { b in
            ["id": b.id.uuidString, "title": b.title, "urlString": b.urlString]
        }
        return [
            "activeTitle": activeTab?.title ?? "Home",
            "activeURL": activeTab?.urlString ?? "",
            "cursorMode": cursorMode.displayName,
            "activeInput": [
                "isFocused": activeInputState.isFocused,
                "fieldID": activeInputState.fieldID,
                "value": activeInputState.value,
                "placeholder": activeInputState.placeholder,
                "inputType": activeInputState.inputType
            ],
            "tabs": tabsJSON,
            "bookmarks": bmJSON,
            "update": updateService.remoteDictionary
        ]
    }

    func remoteNavigate(input: String, newTab: Bool) {
        TVBPLogger.shared.info("REMOTE", "iPhone navigate: '\(input)' newTab=\(newTab)")
        openInput(input, inNewTab: newTab)
    }

    func remoteSubmitInput(text: String, fieldID: String?, submit: Bool) {
        TVBPLogger.shared.info("REMOTE", "iPhone keyboard submit (\(text.count) chars, enter=\(submit))")
        submitWebInput(text: text, fieldID: fieldID, submit: submit)
    }

    func remotePerformAction(_ action: String, payload: [String: Any]) {
        TVBPLogger.shared.debug("REMOTE", "Action: \(action)")
        switch action {
        case "back": goBack()
        case "forward": goForward()
        case "reload": reloadOrStop()
        case "home": goHome()
        case "toggleBookmark": toggleBookmarkForCurrentPage()
        case "toggleCursorMode": toggleCursorMode()
        case "fullscreenVideo": triggerFullscreenVideo()
        case "newTab": _ = createNewTab()
        case "dpadUp": stepDirection(.up)
        case "dpadDown": stepDirection(.down)
        case "dpadLeft": stepDirection(.left)
        case "dpadRight": stepDirection(.right)
        case "dpadSelect":
            if cursorMode == .scroll {
                setCursorMode(.smart)
            } else {
                clickAtCursor()
            }
        case "selectTab":
            if let raw = payload["tabID"] as? String, let id = UUID(uuidString: raw) {
                selectTab(id: id)
            }
        case "closeTab":
            if let raw = payload["tabID"] as? String, let id = UUID(uuidString: raw) {
                closeTab(id: id)
            }
        case "checkUpdate":
            checkForUpdatesNow()
        default:
            break
        }
    }

    func remoteTrackpadMove(dx: Double, dy: Double) {
        if cursorMode == .scroll {
            cursorMode = .cursor
        }
        moveCursor(deltaX: dx, deltaY: dy, clearHighlight: true)
    }

    func remoteTrackpadScroll(dx: Double, dy: Double) {
        scrollActivePage(dx: dx, dy: dy)
    }

    func remoteTrackpadClick() {
        clickAtCursor()
    }

    func remoteTrackpadDoubleClick() {
        triggerFullscreenVideo(atScreenPoint: cursorPosition)
    }
}
