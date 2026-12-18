import SwiftUI
import TVBrowserCore

struct BrowserScreenView: View {
    @ObservedObject var store: BrowserStore

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(red: 0.04, green: 0.05, blue: 0.09)
                    .ignoresSafeArea()

                if let activeTab = store.activeTab {
                    if activeTab.isHome {
                        HomeScreenView(store: store)
                    } else {
                        ActiveWebTabView(store: store, tab: activeTab)
                    }
                } else {
                    HomeScreenView(store: store)
                }

                // Inline HTML5 video HUD (used for blob/MSE streams that cannot open in native AVPlayer)
                if store.isInlineVideoFullscreen {
                    inlineVideoHUD
                }

                // Modal overlays
                if store.activeOverlay != .none {
                    modalOverlayContainer
                        .transition(.opacity)
                }

                // JS Alert / Confirm dialog overlay
                if let dialog = store.activeJSDialog {
                    jsDialogOverlay(dialog)
                }

                // Floating toast banner
                if let toast = store.statusToast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 28)
                            .padding(.vertical, 14)
                            .background(Color.black.opacity(0.84))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16)
                                    .stroke(Color.cyan.opacity(0.45), lineWidth: 1.5)
                            )
                            .cornerRadius(16)
                            .padding(.bottom, 74)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .onAppear {
                store.updateViewport(geo.size)
            }
            .onChange(of: geo.size) { _, newSize in
                store.updateViewport(newSize)
            }
        }
        .ignoresSafeArea()
        .fullScreenCover(item: $store.activeVideoSession, onDismiss: {
            store.dismissNativeVideoPlayer(resumeAt: nil)
        }) { videoSession in
            NativeVideoPlayerView(
                session: videoSession,
                onDismiss: { resumeSeconds in
                    store.dismissNativeVideoPlayer(resumeAt: resumeSeconds)
                },
                onFallbackToInlineFullscreen: {
                    store.fallbackFromNativeToInlineVideo()
                }
            )
        }
    }

    private var inlineVideoHUD: some View {
        VStack {
            HStack(spacing: 16) {
                Label("Video Fullscreen (HTML5)", systemImage: "play.rectangle.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Text("Play/Pause: Tạm dừng · ◀/▶: Tua ±10s · Menu: Thoát")
                    .font(.system(size: 18))
                    .foregroundColor(.white.opacity(0.85))
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
            .background(Color.black.opacity(0.62))
            .cornerRadius(14)
            .padding(.top, 24)
            .padding(.horizontal, 40)
            Spacer()
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var modalOverlayContainer: some View {
        ZStack {
            Color.black.opacity(0.76)
                .ignoresSafeArea()

            switch store.activeOverlay {
            case .omnibox:
                OmniboxModalView(store: store)
            case .tabOverview:
                TabOverviewModalView(store: store)
            case .bookmarksHistory:
                BookmarksHistoryModalView(store: store)
            case .settings:
                SettingsModalView(store: store)
            case .diagnostics:
                DiagnosticsLogModalView(store: store)
            case .remoteQR:
                RemoteQRModalView(store: store)
            case .webTextInput:
                WebTextInputModalView(store: store)
            case .appUpdate:
                AppUpdateModalView(store: store, updateService: store.updateService)
            case .none:
                EmptyView()
            }
        }
        .onExitCommand {
            store.activeOverlay = .none
        }
    }

    private func jsDialogOverlay(_ dialog: JSDialogRequest) -> some View {
        ZStack {
            Color.black.opacity(0.8).ignoresSafeArea()
            VStack(spacing: 26) {
                Text(dialog.isConfirm ? "Xác nhận từ trang web" : "Thông báo từ trang web")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundColor(.white)
                Text(dialog.message)
                    .font(.system(size: 22))
                    .foregroundColor(.white.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 760)
                HStack(spacing: 24) {
                    if dialog.isConfirm {
                        Button("Hủy") {
                            let cb = dialog.onConfirmComplete
                            store.activeJSDialog = nil
                            cb?(false)
                        }
                    }
                    Button("Đồng ý") {
                        let alertCB = dialog.onAlertComplete
                        let confirmCB = dialog.onConfirmComplete
                        store.activeJSDialog = nil
                        alertCB?()
                        confirmCB?(true)
                    }
                }
            }
            .padding(42)
            .background(Color(red: 0.1, green: 0.13, blue: 0.2))
            .cornerRadius(24)
        }
        .onExitCommand {
            let alertCB = dialog.onAlertComplete
            let confirmCB = dialog.onConfirmComplete
            store.activeJSDialog = nil
            alertCB?()
            confirmCB?(false)
        }
    }
}

private struct ActiveWebTabView: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: LiveBrowserTab
    @ObservedObject private var keyboardPresenter = NativeTVKeyboardPresenter.shared

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if store.showTopBar {
                    if store.isToolbarFocused {
                        BrowserTopBarView(store: store, tab: tab)
                    } else {
                        BrowserStatusStripView(store: store, tab: tab)
                    }
                }

                ZStack {
                    if tab.engine.isReady {
                        WebKitCanvasView(
                            webView: tab.engine.hostView,
                            isInteractive: !store.isToolbarFocused && !keyboardPresenter.isPresenting && store.activeOverlay == .none && store.activeVideoSession == nil,
                            focusRecoveryToken: store.focusRecoveryToken,
                            store: store
                        )
                    } else {
                        webkitUnavailableBanner
                    }

                    if let err = tab.lastErrorMessage, !tab.isLoading {
                        VStack {
                            Spacer()
                            HStack(spacing: 14) {
                                Image(systemName: "wifi.exclamationmark")
                                    .foregroundColor(.yellow)
                                Text(err)
                                    .font(.system(size: 19))
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 14)
                            .background(Color(red: 0.22, green: 0.08, blue: 0.1).opacity(0.94))
                            .cornerRadius(14)
                            .padding(.bottom, 90)
                        }
                        .allowsHitTesting(false)
                    }
                }
            }

            if !store.isToolbarFocused && !store.isInlineVideoFullscreen && store.activeOverlay == .none {
                CursorOverlayView(
                    position: store.cursorPosition,
                    highlightRect: store.cursorHighlightRect,
                    mode: store.cursorMode,
                    hoverKind: store.cursorHoverKind,
                    clickPulse: store.cursorClickPulse,
                    hasPlayableVideo: tab.hasPlayableVideo
                )
            }
        }
    }

    private var webkitUnavailableBanner: some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.system(size: 56))
                .foregroundColor(.red)
            Text("Không nạp được WebKit runtime trên thiết bị này")
                .font(.system(size: 30, weight: .bold))
                .foregroundColor(.white)
            Text(TVBPWebKitView.runtimeInfo().diagnosticSummary)
                .font(.system(size: 19, design: .monospaced))
                .foregroundColor(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 960)
            Text("Mở Cổng Log \(DiagnosticLogServer.shared.serverURLString) trên máy tính để đọc chi tiết lỗi.")
                .font(.system(size: 20))
                .foregroundColor(.cyan)
            Button("Mở Cổng Log & Chẩn đoán") {
                store.activeOverlay = .diagnostics
            }
        }
        .padding(40)
    }
}

/// Non-focusable read-only status strip shown while browsing the webpage.
/// Guarantees tvOS Focus Engine NEVER steals Select or D-pad arrows away from the webpage.
private struct BrowserStatusStripView: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: LiveBrowserTab

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Image(systemName: tab.urlString.hasPrefix("https://") ? "lock.fill" : "globe")
                    .font(.system(size: 17))
                    .foregroundColor(tab.urlString.hasPrefix("https://") ? .green : .cyan)

                Text(tab.title.isEmpty ? URLResolver.displayAddress(for: tab.urlString) : "\(tab.title) — \(URLResolver.displayAddress(for: tab.urlString))")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)

                Spacer()

                if tab.hasPlayableVideo {
                    HStack(spacing: 6) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 16))
                            .foregroundColor(.black)
                        Text("Video sẵn sàng · Giữ Play/Pause phóng lớn")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.black)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.cyan)
                    .cornerRadius(8)
                }

                Text("Tab \(store.tabs.count) · \(store.cursorMode.displayName)")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(.cyan)

                Text("Bấm Play/Pause: Thanh công cụ")
                    .font(.system(size: 17))
                    .foregroundColor(.white.opacity(0.65))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(8)
            }
            .padding(.horizontal, 28)
            .frame(height: 52)
            .background(Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.96))

            GeometryReader { g in
                Rectangle()
                    .fill(Color.cyan)
                    .frame(width: tab.isLoading ? max(40, g.size.width * CGFloat(tab.estimatedProgress)) : 0, height: 4)
                    .animation(.easeOut(duration: 0.2), value: tab.estimatedProgress)
            }
            .frame(height: 4)
            .background(Color.white.opacity(0.06))
        }
        .frame(height: 56)
        .allowsHitTesting(false)
    }
}

private struct BrowserTopBarView: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: LiveBrowserTab
    @FocusState private var omniboxFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    store.goBack()
                    store.isToolbarFocused = false
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 20, weight: .bold))
                        .frame(width: 46, height: 46)
                }
                .disabled(!tab.canGoBack && tab.isHome)

                Button {
                    store.goForward()
                    store.isToolbarFocused = false
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 20, weight: .bold))
                        .frame(width: 46, height: 46)
                }
                .disabled(!tab.canGoForward)

                Button {
                    store.reloadOrStop()
                    store.isToolbarFocused = false
                } label: {
                    Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise")
                        .font(.system(size: 20, weight: .bold))
                        .frame(width: 46, height: 46)
                }

                Button { store.goHome() } label: {
                    Image(systemName: "house.fill")
                        .font(.system(size: 20))
                        .frame(width: 46, height: 46)
                }

                Button {
                    store.presentNativeOmniboxKeyboard(inNewTab: false)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: tab.urlString.hasPrefix("https://") ? "lock.fill" : "globe")
                            .font(.system(size: 17))
                            .foregroundColor(tab.urlString.hasPrefix("https://") ? .green : .secondary)
                        Text(tab.urlString.isEmpty ? "Nhập URL hoặc tìm trên Google..." : URLResolver.displayAddress(for: tab.urlString))
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .frame(maxWidth: .infinity, minHeight: 50)
                }
                .focused($omniboxFocused)

                Button { store.toggleCursorMode() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: store.cursorMode == .smart ? "dot.scope" : (store.cursorMode == .cursor ? "cursorarrow" : "scroll"))
                        Text(store.cursorMode.displayName)
                            .font(.system(size: 18, weight: .semibold))
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 46)
                }

                Button {
                    store.isToolbarFocused = false
                    store.triggerFullscreenVideo()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 18, weight: .bold))
                        if tab.hasPlayableVideo {
                            Text("Phóng lớn")
                                .font(.system(size: 17, weight: .bold))
                        }
                    }
                    .foregroundColor(tab.hasPlayableVideo ? .cyan : .white)
                    .padding(.horizontal, tab.hasPlayableVideo ? 12 : 0)
                    .frame(minWidth: 46, minHeight: 46, maxHeight: 46)
                }

                Button {
                    store.toggleAdBlockForCurrentSite()
                    store.isToolbarFocused = false
                } label: {
                    Image(systemName: store.isAdBlockActiveForCurrentSite ? "shield.fill" : "shield.slash")
                        .font(.system(size: 20))
                        .foregroundColor(store.isAdBlockActiveForCurrentSite ? .green : .orange)
                        .frame(width: 46, height: 46)
                }

                Button { store.toggleBookmarkForCurrentPage() } label: {
                    Image(systemName: store.isCurrentPageBookmarked ? "star.fill" : "star")
                        .font(.system(size: 20))
                        .foregroundColor(store.isCurrentPageBookmarked ? .yellow : .white)
                        .frame(width: 46, height: 46)
                }

                Button { store.activeOverlay = .tabOverview } label: {
                    Text("\(store.tabs.count)")
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .frame(width: 46, height: 46)
                }

                Button { store.activeOverlay = .bookmarksHistory } label: {
                    Image(systemName: "book.fill")
                        .font(.system(size: 20))
                        .frame(width: 46, height: 46)
                }

                Button { store.activeOverlay = .remoteQR } label: {
                    Image(systemName: "iphone")
                        .font(.system(size: 20))
                        .frame(width: 46, height: 46)
                }

                Button { store.activeOverlay = .settings } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 20))
                        .frame(width: 46, height: 46)
                }

                if store.isToolbarFocused {
                    Button {
                        store.isToolbarFocused = false
                    } label: {
                        Text("Về trang")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.cyan)
                            .padding(.horizontal, 12)
                            .frame(height: 46)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .background(Color(red: 0.07, green: 0.10, blue: 0.17).opacity(0.96))

            // Thin web loading progress bar
            GeometryReader { g in
                Rectangle()
                    .fill(Color.cyan)
                    .frame(width: tab.isLoading ? max(40, g.size.width * CGFloat(tab.estimatedProgress)) : 0, height: 4)
                    .animation(.easeOut(duration: 0.2), value: tab.estimatedProgress)
            }
            .frame(height: 4)
            .background(Color.white.opacity(0.06))
        }
        .frame(height: 88)
        .focusSection()
        .onAppear {
            omniboxFocused = true
        }
        .onExitCommand {
            store.isToolbarFocused = false
        }
        .onPlayPauseCommand {
            store.isToolbarFocused = false
        }
        .onMoveCommand { direction in
            if direction == .down {
                store.isToolbarFocused = false
            }
        }
    }
}
