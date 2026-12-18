import SwiftUI
import TVBrowserCore

// MARK: - 1. Omnibox (URL + Google Search)

struct OmniboxModalView: View {
    @ObservedObject var store: BrowserStore
    @State private var inputText: String = ""

    private let quickShortcuts: [(String, String)] = [
        ("Google", "https://www.google.com"),
        ("YouTube", "https://www.youtube.com"),
        ("NguonC", "https://phim.nguonc.com/danh-sach/phim-le"),
        ("TikTok", "https://www.tiktok.com"),
        ("GitHub", "https://github.com"),
        ("VnExpress", "https://vnexpress.net")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack {
                Text("Nhập URL hoặc tìm trên \(store.settings.searchEngine.displayName)")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("Đóng") {
                    store.activeOverlay = .none
                }
            }

            HStack(spacing: 18) {
                Button("Bàn phím Apple TV / iPhone") {
                    store.presentNativeOmniboxKeyboard(inNewTab: false)
                }
                TextField("Ví dụ: youtube.com hoặc từ khóa Google...", text: $inputText)
                    .font(.system(size: 26))
                    .onSubmit {
                        store.openInput(inputText, inNewTab: false)
                    }

                Button("Đi tới") {
                    store.openInput(inputText, inNewTab: false)
                }

                Button("+ Tab mới") {
                    store.openInput(inputText, inNewTab: true)
                }
            }

            HStack(spacing: 14) {
                Text("Mở nhanh:")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.secondary)
                ForEach(quickShortcuts, id: \.0) { name, url in
                    Button(name) {
                        store.openInput(url, inNewTab: false)
                    }
                }
            }

            if !filteredHistory.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Gợi ý từ Lịch sử")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.secondary)
                    ForEach(filteredHistory.prefix(5)) { entry in
                        Button {
                            store.openInput(entry.urlString, inNewTab: false)
                        } label: {
                            HStack {
                                Text(entry.title).font(.system(size: 21, weight: .semibold)).lineLimit(1)
                                Spacer()
                                Text(entry.hostDisplay).font(.system(size: 18)).foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        }
                    }
                }
            }

            HStack(spacing: 12) {
                Image(systemName: "iphone")
                    .foregroundColor(.cyan)
                Text("Mẹo: Gõ cực nhanh từ bàn phím iPhone tại \(iPhoneRemoteServer.shared.serverURLString)")
                    .font(.system(size: 19))
                    .foregroundColor(.cyan.opacity(0.9))
            }
        }
        .padding(48)
        .frame(maxWidth: 1320)
        .background(Color(red: 0.08, green: 0.11, blue: 0.18))
        .cornerRadius(28)
        .onAppear {
            if let current = store.activeTab, !current.isHome {
                inputText = current.urlString
            }
        }
    }

    private var filteredHistory: [HistoryEntry] {
        let q = inputText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return Array(store.history.prefix(5)) }
        return store.history.filter {
            $0.title.lowercased().contains(q) || $0.urlString.lowercased().contains(q)
        }
    }
}

// MARK: - 2. Multi-Tab Overview

struct TabOverviewModalView: View {
    @ObservedObject var store: BrowserStore

    private let columns = [
        GridItem(.adaptive(minimum: 340, maximum: 420), spacing: 28)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack {
                Text("Quản lý Tab (\(store.tabs.count)/\(BrowserStore.maxTabs))")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("+ Mở Tab mới") {
                    _ = store.createNewTab()
                    store.activeOverlay = .none
                }
                Button("Đóng") {
                    store.activeOverlay = .none
                }
            }

            ScrollView {
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(store.tabs) { tab in
                        TabCardView(
                            tab: tab,
                            isActive: tab.id == store.activeTabID,
                            onSelect: { store.selectTab(id: tab.id) },
                            onClose: { store.closeTab(id: tab.id) }
                        )
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .padding(48)
        .frame(maxWidth: 1520, maxHeight: 880)
        .background(Color(red: 0.07, green: 0.10, blue: 0.17))
        .cornerRadius(28)
    }
}

private struct TabCardView: View {
    @ObservedObject var tab: LiveBrowserTab
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: tab.isHome ? "house.fill" : "globe")
                            .foregroundColor(isActive ? .cyan : .secondary)
                        Text(isActive ? "Đang mở" : "Tab")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(isActive ? .cyan : .secondary)
                        Spacer()
                    }
                    Text(tab.title.isEmpty ? "Home" : tab.title)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                    Text(tab.isHome ? "Home Screen" : URLResolver.displayAddress(for: tab.urlString))
                        .font(.system(size: 17))
                        .foregroundColor(.white.opacity(0.65))
                        .lineLimit(1)
                }
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: 155, alignment: .topLeading)
            }

            Button(role: .destructive, action: onClose) {
                Label("Đóng tab này", systemImage: "xmark.circle")
                    .font(.system(size: 18))
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(12)
        .background(isActive ? Color.cyan.opacity(0.12) : Color.white.opacity(0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(isActive ? Color.cyan : Color.white.opacity(0.12), lineWidth: isActive ? 2.5 : 1)
        )
        .cornerRadius(20)
    }
}

// MARK: - 3. Bookmarks & History

struct BookmarksHistoryModalView: View {
    @ObservedObject var store: BrowserStore
    @State private var selectedSection: Int = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 18) {
                Button(selectedSection == 0 ? "★ Bookmarks (\(store.bookmarks.count))" : "Bookmarks (\(store.bookmarks.count))") {
                    selectedSection = 0
                }
                Button(selectedSection == 1 ? "● Lịch sử (\(store.history.count))" : "Lịch sử (\(store.history.count))") {
                    selectedSection = 1
                }
                Spacer()
                if selectedSection == 1 && !store.history.isEmpty {
                    Button("Xóa hết lịch sử", role: .destructive) {
                        store.clearHistory()
                    }
                }
                Button("Đóng") {
                    store.activeOverlay = .none
                }
            }

            ScrollView {
                VStack(spacing: 14) {
                    if selectedSection == 0 {
                        ForEach(store.bookmarks) { bm in
                            HStack(spacing: 16) {
                                Button {
                                    store.openInput(bm.urlString, inNewTab: false)
                                } label: {
                                    HStack(spacing: 14) {
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(Color(hex: bm.accentHex))
                                            .frame(width: 44, height: 44)
                                            .overlay(Text(bm.badgeGlyph).font(.system(size: 20, weight: .bold)))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(bm.title).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                                            Text(bm.urlString).font(.system(size: 16)).foregroundColor(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                }

                                Button("+ Tab") {
                                    store.openInput(bm.urlString, inNewTab: true)
                                }
                                Button("Xóa", role: .destructive) {
                                    store.removeBookmark(id: bm.id)
                                }
                            }
                        }
                    } else if store.history.isEmpty {
                        Text("Chưa có lịch sử duyệt web.")
                            .font(.system(size: 24))
                            .foregroundColor(.secondary)
                            .padding(.top, 48)
                    } else {
                        ForEach(store.history.prefix(80)) { entry in
                            HStack(spacing: 16) {
                                Button {
                                    store.openInput(entry.urlString, inNewTab: false)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.title).font(.system(size: 21, weight: .semibold)).lineLimit(1)
                                            Text(entry.urlString).font(.system(size: 16)).foregroundColor(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                }

                                Button("+ Tab") {
                                    store.openInput(entry.urlString, inNewTab: true)
                                }
                                Button("Xóa", role: .destructive) {
                                    store.removeHistoryEntry(id: entry.id)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .padding(48)
        .frame(maxWidth: 1440, maxHeight: 860)
        .background(Color(red: 0.07, green: 0.10, blue: 0.17))
        .cornerRadius(28)
    }
}

// MARK: - 4. Web Text Input Modal (TV Keyboard + iPhone Keyboard Sync)

struct WebTextInputModalView: View {
    @ObservedObject var store: BrowserStore
    @State private var draftText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text(store.activeInputState.placeholder.isEmpty ? "Nhập nội dung vào trang web" : store.activeInputState.placeholder)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("Đóng") {
                    store.activeOverlay = .none
                }
            }

            if store.activeInputState.inputType == "password" {
                SecureField("Nhập mật khẩu...", text: $draftText)
                    .font(.system(size: 26))
                    .onSubmit {
                        store.submitWebInput(text: draftText, fieldID: store.activeInputState.fieldID, submit: true)
                    }
            } else {
                TextField("Nhập nội dung...", text: $draftText)
                    .font(.system(size: 26))
                    .onSubmit {
                        store.submitWebInput(text: draftText, fieldID: store.activeInputState.fieldID, submit: true)
                    }
            }

            HStack(spacing: 18) {
                Button("Điền vào ô") {
                    store.submitWebInput(text: draftText, fieldID: store.activeInputState.fieldID, submit: false)
                    store.activeOverlay = .none
                }
                Button("Điền + Enter (Gửi)") {
                    store.submitWebInput(text: draftText, fieldID: store.activeInputState.fieldID, submit: true)
                }
            }

            Text("Bạn cũng có thể gõ trực tiếp trên iPhone tại \(iPhoneRemoteServer.shared.serverURLString) — ô nhập sẽ tự đồng bộ.")
                .font(.system(size: 19))
                .foregroundColor(.cyan)
        }
        .padding(48)
        .frame(maxWidth: 1120)
        .background(Color(red: 0.08, green: 0.11, blue: 0.18))
        .cornerRadius(28)
        .onAppear {
            draftText = store.activeInputState.value
        }
    }
}

// MARK: - 5. iPhone Remote QR Modal

struct RemoteQRModalView: View {
    @ObservedObject var store: BrowserStore

    var body: some View {
        let remoteURL = iPhoneRemoteServer.shared.serverURLString
        let logURL = DiagnosticLogServer.shared.serverURLString

        VStack(spacing: 28) {
            HStack {
                Text("iPhone Remote & Bàn phím không dây")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("Đóng") {
                    store.activeOverlay = .none
                }
            }

            HStack(spacing: 48) {
                VStack(spacing: 16) {
                    QRCodeImageView(content: remoteURL, size: 280)
                    Text(remoteURL)
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .foregroundColor(.cyan)
                }

                VStack(alignment: .leading, spacing: 18) {
                    Text("Cách dùng trong 3 giây:")
                        .font(.system(size: 26, weight: .bold))
                    Text("1. Đảm bảo iPhone và Apple TV cùng Wi-Fi / LAN.")
                    Text("2. Mở Camera trên iPhone và quét mã QR bên trái (không cần cài app).")
                    Text("3. Gõ URL, tìm Google, nhập mật khẩu Gmail/Facebook, di chuột Trackpad & chuyển tab trực tiếp.")
                    Text("4. Cổng đọc Log debug trên máy tính: \(logURL)")
                        .foregroundColor(.yellow)
                }
                .font(.system(size: 21))
                .foregroundColor(.white.opacity(0.9))
                .frame(maxWidth: 640, alignment: .leading)
            }
        }
        .padding(48)
        .frame(maxWidth: 1220)
        .background(Color(red: 0.07, green: 0.10, blue: 0.17))
        .cornerRadius(28)
    }
}

// MARK: - 6. Settings Modal

struct SettingsModalView: View {
    @ObservedObject var store: BrowserStore

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text("Cài đặt TV Browser Pro")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button("Cập nhật từ GitHub") {
                    store.activeOverlay = .appUpdate
                }
                Button("Mở Cổng Log (:8090)") {
                    store.activeOverlay = .diagnostics
                }
                Button("Đóng") {
                    store.activeOverlay = .none
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    settingRow(title: "Công cụ tìm kiếm", value: store.settings.searchEngine.displayName) {
                        let all = SearchEngine.allCases
                        let nextIdx = ((all.firstIndex(of: store.settings.searchEngine) ?? 0) + 1) % all.count
                        store.updateSettings { $0.searchEngine = all[nextIdx] }
                    }

                    settingRow(title: "User-Agent trình duyệt", value: store.settings.userAgentProfile.displayName) {
                        let all = UserAgentProfile.allCases
                        let nextIdx = ((all.firstIndex(of: store.settings.userAgentProfile) ?? 0) + 1) % all.count
                        store.updateSettings { $0.userAgentProfile = all[nextIdx] }
                    }

                    settingRow(title: "Chặn quảng cáo (Ad Blocker)", value: store.settings.adBlockerEnabled ? "Đang bật" : "Đang tắt") {
                        store.updateSettings { $0.adBlockerEnabled.toggle() }
                    }

                    settingRow(title: "Ưu tiên Native AVPlayer toàn màn hình", value: store.settings.preferNativeVideoPlayer ? "Đang bật" : "HTML5 nội tuyến") {
                        store.updateSettings { $0.preferNativeVideoPlayer.toggle() }
                    }

                    settingRow(title: "Tự chuyển video TikTok khi hết", value: store.settings.tikTokAutoNextEnabled ? "Đang bật" : "Đang tắt") {
                        store.updateSettings { $0.tikTokAutoNextEnabled.toggle() }
                    }

                    settingRow(title: "Thu phóng trang web", value: "\(store.settings.pageZoomPercent)%") {
                        let steps = [75, 90, 100, 115, 125, 150]
                        let idx = steps.firstIndex(of: store.settings.pageZoomPercent) ?? 2
                        store.updateSettings { $0.pageZoomPercent = steps[(idx + 1) % steps.count] }
                    }

                    settingRow(title: "Độ nhạy con trỏ chuột", value: cursorSensitivityLabel(store.settings.cursorSensitivity)) {
                        let steps = [0.4, 0.7, 1.0, 1.4, 1.8]
                        let idx = steps.firstIndex(where: { abs($0 - store.settings.cursorSensitivity) < 0.08 }) ?? 2
                        store.updateSettings { $0.cursorSensitivity = steps[(idx + 1) % steps.count] }
                    }

                    HStack(spacing: 18) {
                        Button("Xóa Cache trang web", role: .destructive) {
                            store.clearWebsiteCache()
                        }
                        Button("Xóa Cookies đăng nhập", role: .destructive) {
                            store.clearWebsiteCookies()
                        }
                        Button("Xóa Lịch sử duyệt web", role: .destructive) {
                            store.clearHistory()
                        }
                    }
                    .padding(.top, 10)
                }
                .padding(.vertical, 8)
            }
        }
        .padding(48)
        .frame(maxWidth: 1320, maxHeight: 860)
        .background(Color(red: 0.07, green: 0.10, blue: 0.17))
        .cornerRadius(28)
    }

    private func cursorSensitivityLabel(_ value: Double) -> String {
        switch value {
        case ..<0.55: return String(format: "%.1fx (Rất chậm)", value)
        case ..<0.85: return String(format: "%.1fx (Chậm)", value)
        case ..<1.20: return String(format: "%.1fx (Chuẩn)", value)
        case ..<1.60: return String(format: "%.1fx (Nhanh)", value)
        default: return String(format: "%.1fx (Rất nhanh)", value)
        }
    }

    private func settingRow(title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                Text(value)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(.cyan)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
    }
}

// MARK: - 7. Diagnostics & Apple TV Log Port (:8090) Live Viewer

struct DiagnosticsLogModalView: View {
    @ObservedObject var store: BrowserStore
    @State private var entries: [LogEntry] = []
    @State private var onlyErrors: Bool = false

    var body: some View {
        let logURL = DiagnosticLogServer.shared.serverURLString
        let wk = TVBPWebKitView.runtimeInfo()

        VStack(alignment: .leading, spacing: 22) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cổng Log & Chẩn đoán Apple TV")
                        .font(.system(size: 32, weight: .bold))
                        .foregroundColor(.white)
                    Text("Mở trên PC/Mac/iPhone: \(logURL)   |   CLI: curl -N \(logURL)/stream")
                        .font(.system(size: 19, design: .monospaced))
                        .foregroundColor(.cyan)
                }
                Spacer()
                Button(onlyErrors ? "Hiện tất cả Log" : "Chỉ lọc ERROR/WARN") {
                    onlyErrors.toggle()
                    refreshLogs()
                }
                Button("Làm mới") { refreshLogs() }
                Button("Xóa Log") {
                    TVBPLogger.shared.buffer.clear()
                    refreshLogs()
                }
                Button("Đóng") { store.activeOverlay = .none }
            }

            HStack(spacing: 24) {
                QRCodeImageView(content: logURL, size: 170)

                VStack(alignment: .leading, spacing: 8) {
                    Text("WebKit Runtime: \(wk.available ? "SẴN SÀNG" : "LỖI KHÔNG TÌM THẤY")")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundColor(wk.available ? .green : .red)
                    Text("Framework: \(wk.loadedFrameworkPath)")
                        .font(.system(size: 17, design: .monospaced))
                        .foregroundColor(.white.opacity(0.85))
                    Text("PrivacyStance Shim: \(TVBPPrivacyStanceShimInstalled() ? "ĐÃ VÁ" : "Không cần / N/A")  ·  RAM: \(String(format: "%.1f", TVBPCurrentMemoryUsageMB())) MB  ·  Tabs: \(store.tabs.count)")
                        .font(.system(size: 17, design: .monospaced))
                        .foregroundColor(.white.opacity(0.85))
                    Text("Endpoints: / (Web Console) · /stream (SSE) · /logs · /logs.json · /health · /crash")
                        .font(.system(size: 16, design: .monospaced))
                        .foregroundColor(.secondary)
                    if let crash = TVBPLogger.shared.previousCrashReport, !crash.isEmpty {
                        Text("⚠ Phát hiện Crash Log phiên trước — xem tại \(logURL)/crash")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.orange)
                    }
                }
            }
            .padding(18)
            .background(Color.black.opacity(0.35))
            .cornerRadius(18)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(entries.reversed()) { entry in
                        Text(entry.plainLine)
                            .font(.system(size: 16, design: .monospaced))
                            .foregroundColor(color(for: entry.level))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
            }
            .background(Color.black.opacity(0.55))
            .cornerRadius(16)
        }
        .padding(44)
        .frame(maxWidth: 1560, maxHeight: 920)
        .background(Color(red: 0.06, green: 0.08, blue: 0.14))
        .cornerRadius(28)
        .onAppear { refreshLogs() }
    }

    private func refreshLogs() {
        entries = TVBPLogger.shared.buffer.snapshot(
            minLevel: onlyErrors ? .warn : nil,
            limit: 120
        )
    }

    private func color(for level: LogLevel) -> Color {
        switch level {
        case .error: return Color(hex: "#F87171")
        case .warn:  return Color(hex: "#FBBF24")
        case .info:  return Color(hex: "#38BDF8")
        case .debug: return Color(hex: "#94A3B8")
        }
    }
}

// MARK: - 8. GitHub Releases App Updater Modal

struct AppUpdateModalView: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var updateService: AppUpdateService

    var body: some View {
        let downloadTarget = updateService.latestRelease?.ipaDownloadURL?.absoluteString
            ?? updateService.latestReleaseURL.absoluteString

        VStack(alignment: .leading, spacing: 26) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cập nhật TV Browser Pro từ GitHub")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundColor(.white)
                    Text("Repo: github.com/\(AppUpdateService.repoOwner)/\(AppUpdateService.repoName) · Hiện tại: v\(updateService.currentVersionString) (build \(updateService.currentBuildNumber))")
                        .font(.system(size: 19, design: .monospaced))
                        .foregroundColor(.cyan)
                }
                Spacer()
                Button("Kiểm tra ngay") {
                    store.checkForUpdatesNow()
                }
                Button("Đóng") {
                    store.activeOverlay = .none
                }
            }

            HStack(alignment: .top, spacing: 40) {
                VStack(spacing: 14) {
                    QRCodeImageView(content: downloadTarget, size: 260)
                    Text(updateService.isUpdateAvailable ? "Quét QR tải TVBrowserPro.ipa mới" : "Quét QR mở trang GitHub Releases")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                }

                VStack(alignment: .leading, spacing: 16) {
                    statusBanner

                    if let release = updateService.latestRelease {
                        Text("Bản phát hành mới nhất: \(release.title) (\(release.tagName))")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundColor(.white)
                        if !release.formattedSize.isEmpty {
                            Text("Gói cài đặt: \(release.ipaFileName ?? "TVBrowserPro.ipa") · \(release.formattedSize)")
                                .font(.system(size: 19, design: .monospaced))
                                .foregroundColor(.white.opacity(0.8))
                        }
                        if !release.notes.isEmpty {
                            ScrollView {
                                Text(release.notes)
                                    .font(.system(size: 18))
                                    .foregroundColor(.white.opacity(0.85))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 200)
                            .padding(16)
                            .background(Color.black.opacity(0.35))
                            .cornerRadius(14)
                        }
                    }

                    Text("Lưu ý tvOS Sideload: Quét mã QR hoặc bấm nút tải bản .ipa ngay trên trang iPhone Remote (\(iPhoneRemoteServer.shared.serverURLString)), sau đó cài đè bằng Sideloadly / AltStore (giữ nguyên toàn bộ Bookmark, Tab và Cookies).")
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(0.75))

                    HStack(spacing: 18) {
                        Button("Mở trang GitHub Release trên TV") {
                            store.openInput(updateService.latestRelease?.releasePageURL.absoluteString ?? updateService.latestReleaseURL.absoluteString, inNewTab: true)
                        }
                        Button("Mở QR iPhone Remote (:8080)") {
                            store.activeOverlay = .remoteQR
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(48)
        .frame(maxWidth: 1460)
        .background(Color(red: 0.07, green: 0.10, blue: 0.17))
        .cornerRadius(28)
        .onAppear {
            if case .idle = updateService.status {
                store.checkForUpdatesNow()
            }
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        switch updateService.status {
        case .checking:
            HStack(spacing: 12) {
                ProgressView()
                Text("Đang kiểm tra bản phát hành mới nhất từ GitHub...")
                    .font(.system(size: 22, weight: .semibold))
            }
            .foregroundColor(.cyan)
        case .updateAvailable(let info):
            Label("Đã có bản mới \(info.tagName) sẵn sàng tải về!", systemImage: "sparkles")
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(.orange)
        case .upToDate(let info):
            Label("Bạn đang dùng phiên bản mới nhất (\(info.tagName)).", systemImage: "checkmark.seal.fill")
                .font(.system(size: 23, weight: .bold))
                .foregroundColor(.green)
        case .failed(let reason):
            Label("Không kiểm tra được bản mới: \(reason)", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 21, weight: .semibold))
                .foregroundColor(.yellow)
        case .idle:
            Text("Nhấn 'Kiểm tra ngay' để tải thông tin bản phát hành mới nhất.")
                .font(.system(size: 21))
                .foregroundColor(.secondary)
        }
    }
}
