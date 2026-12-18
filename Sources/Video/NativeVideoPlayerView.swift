import AVFoundation
import AVKit
import SwiftUI
import TVBrowserCore
import UIKit

/// Native Apple TV full-screen video player backed by AVPlayerViewController.
/// Passes page User-Agent, Referer, and WKHTTPCookieStore cookies so HLS/MP4 streams from protected sites play cleanly,
/// logs playback errors directly to Apple TV Log Port (:8090), and renders WebVTT subtitles captured from the page.
struct NativeVideoPlayerView: View {
    let session: NativeVideoSession
    let onDismiss: (Double?) -> Void
    let onFallbackToInlineFullscreen: () -> Void

    @State private var currentSubtitle: String = ""
    @State private var playbackError: String?

    var body: some View {
        ZStack {
            AVPlayerControllerRepresentable(
                session: session,
                onSubtitleUpdate: { text in
                    currentSubtitle = text
                },
                onError: { err in
                    playbackError = err
                },
                onDismiss: onDismiss,
                onFallbackToInlineFullscreen: onFallbackToInlineFullscreen
            )
            .ignoresSafeArea()

            if !currentSubtitle.isEmpty {
                VStack {
                    Spacer()
                    Text(currentSubtitle)
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundColor(.yellow)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 26)
                        .padding(.vertical, 12)
                        .background(Color.black.opacity(0.72))
                        .cornerRadius(12)
                        .shadow(color: .black, radius: 4, x: 0, y: 2)
                        .padding(.bottom, 96)
                }
                .allowsHitTesting(false)
            }

            if let playbackError {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 48))
                        .foregroundColor(.yellow)
                    Text("Không phát được luồng video trực tiếp")
                        .font(.title3.bold())
                    Text(playbackError)
                        .font(.callout)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 720)
                    Button("Quay lại trang web") {
                        onDismiss(session.progressBox.resolvedResumeSeconds())
                    }
                }
                .padding(36)
                .background(Color.black.opacity(0.88))
                .cornerRadius(24)
            }
        }
        .onExitCommand {
            onDismiss(session.progressBox.resolvedResumeSeconds())
        }
    }
}

private struct AVPlayerControllerRepresentable: UIViewControllerRepresentable {
    let session: NativeVideoSession
    let onSubtitleUpdate: (String) -> Void
    let onError: (String) -> Void
    let onDismiss: (Double?) -> Void
    let onFallbackToInlineFullscreen: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            session: session,
            onSubtitleUpdate: onSubtitleUpdate,
            onError: onError,
            onDismiss: onDismiss,
            onFallbackToInlineFullscreen: onFallbackToInlineFullscreen
        )
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = TVBPPlayerViewController()
        controller.onMenuDismiss = { [weak coordinator = context.coordinator] in
            coordinator?.dismissWithCurrentTime()
        }

        let item = context.coordinator.makePlayerItem(overrideHLSMIME: false)
        let player = AVPlayer(playerItem: item)
        controller.player = player
        controller.showsPlaybackControls = true

        context.coordinator.attach(player: player, item: item)
        player.play()
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.captureFinalTimeBeforeTeardown()
        coordinator.cleanup()
        uiViewController.player?.pause()
        uiViewController.player = nil
    }

    final class Coordinator: NSObject {
        private let session: NativeVideoSession
        private let onSubtitleUpdate: (String) -> Void
        private let onError: (String) -> Void
        private let onDismiss: (Double?) -> Void
        private let onFallbackToInlineFullscreen: () -> Void

        private weak var player: AVPlayer?
        private var statusObserver: NSKeyValueObservation?
        private var timeObserverToken: Any?
        private var stallWatchdog: DispatchWorkItem?
        private var subtitleCues: [SubtitleCue] = []
        private var dismissed = false
        private var retriedWithHLSMIME = false
        private var didApplyInitialSeek = false
        private var isAwaitingInitialSeek = false
        private var firstObservedPlayingSeconds: Double?

        init(
            session: NativeVideoSession,
            onSubtitleUpdate: @escaping (String) -> Void,
            onError: @escaping (String) -> Void,
            onDismiss: @escaping (Double?) -> Void,
            onFallbackToInlineFullscreen: @escaping () -> Void
        ) {
            self.session = session
            self.onSubtitleUpdate = onSubtitleUpdate
            self.onError = onError
            self.onDismiss = onDismiss
            self.onFallbackToInlineFullscreen = onFallbackToInlineFullscreen
        }

        func makePlayerItem(overrideHLSMIME: Bool) -> AVPlayerItem {
            var headers: [String: String] = ["User-Agent": session.userAgent]
            if let pageURL = session.pageURL {
                headers["Referer"] = pageURL.absoluteString
                if let scheme = pageURL.scheme, let host = pageURL.host {
                    headers["Origin"] = "\(scheme)://\(host)"
                }
            }

            var options: [String: Any] = [
                "AVURLAssetHTTPHeaderFieldsKey": headers
            ]
            if !session.cookies.isEmpty {
                options[AVURLAssetHTTPCookiesKey] = session.cookies
            }
            if overrideHLSMIME {
                options["AVURLAssetOverrideMIMETypeKey"] = "application/vnd.apple.mpegurl"
            }

            let asset = AVURLAsset(url: session.streamURL, options: options)
            return AVPlayerItem(asset: asset)
        }

        private var isExtensionlessStream: Bool {
            let lower = session.streamURL.absoluteString.lowercased()
            return !lower.contains(".m3u8") && !lower.contains(".mp4") && !lower.contains(".m4v") && !lower.contains(".mov")
        }

        func attach(player: AVPlayer, item: AVPlayerItem) {
            self.player = player
            loadSubtitlesIfPresent()
            observeItem(item)
            armStallWatchdog(timeoutSeconds: 7.5)

            let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
            timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                guard let self else { return }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 && !self.isAwaitingInitialSeek {
                    if self.player?.timeControlStatus == .playing {
                        if let first = self.firstObservedPlayingSeconds {
                            if (sec - first) >= 0.35 && (sec - first) < 15.0 {
                                self.session.progressBox.didAdvancePlayback = true
                                self.cancelStallWatchdog()
                            }
                        } else {
                            self.firstObservedPlayingSeconds = sec
                        }
                    }
                    // Record real watched timestamp once playback is actually running (never overwrite with 0s before initial seek).
                    if self.session.progressBox.didAdvancePlayback && sec >= 1.0 {
                        self.session.progressBox.lastValidSeconds = sec
                    } else if self.session.startTimeSeconds <= 1.0 && sec >= 1.0 {
                        self.session.progressBox.lastValidSeconds = sec
                    }
                }
                if !self.subtitleCues.isEmpty {
                    let text = WebVTTParser.activeText(at: sec, in: self.subtitleCues) ?? ""
                    self.onSubtitleUpdate(text)
                }
            }
        }

        private func armStallWatchdog(timeoutSeconds: Double) {
            stallWatchdog?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.dismissed else { return }
                if self.session.progressBox.didAdvancePlayback { return }
                TVBPLogger.shared.warn("VIDEO", "AVPlayer stalled for \(Int(timeoutSeconds))s without frame progress; switching seamlessly to inline HTML5 fullscreen")
                self.dismissed = true
                self.player?.pause()
                self.cleanup()
                self.onFallbackToInlineFullscreen()
            }
            stallWatchdog = work
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: work)
        }

        private func cancelStallWatchdog() {
            stallWatchdog?.cancel()
            stallWatchdog = nil
        }

        private func applyInitialSeekIfNeeded(on player: AVPlayer) {
            guard !didApplyInitialSeek else { return }
            didApplyInitialSeek = true
            let targetSec = session.startTimeSeconds
            guard targetSec > 1.5 else {
                isAwaitingInitialSeek = false
                firstObservedPlayingSeconds = nil
                player.play()
                return
            }
            isAwaitingInitialSeek = true
            firstObservedPlayingSeconds = nil
            let cm = CMTime(seconds: targetSec, preferredTimescale: 600)
            TVBPLogger.shared.info("VIDEO", "Seeking AVPlayer to \(Int(targetSec))s after readyToPlay")
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] finished in
                DispatchQueue.main.async {
                    guard let self, !self.dismissed, let player else { return }
                    self.isAwaitingInitialSeek = false
                    self.firstObservedPlayingSeconds = nil
                    if finished {
                        self.session.progressBox.lastValidSeconds = targetSec
                    }
                    player.play()
                }
            }
        }

        private func observeItem(_ item: AVPlayerItem) {
            statusObserver?.invalidate()
            statusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
                guard let self else { return }
                switch observedItem.status {
                case .readyToPlay:
                    TVBPLogger.shared.info("VIDEO", "AVPlayer readyToPlay: \(self.session.streamURL.absoluteString.prefix(120))")
                    DispatchQueue.main.async {
                        guard !self.dismissed, let player = self.player else { return }
                        self.applyInitialSeekIfNeeded(on: player)
                    }
                case .failed:
                    let msg = observedItem.error?.localizedDescription ?? "Unknown AVPlayerItem failure"
                    let logSummary = observedItem.errorLog()?.events.last.map {
                        "HTTP \($0.errorStatusCode) \($0.errorComment ?? "")"
                    } ?? ""

                    DispatchQueue.main.async {
                        guard !self.dismissed else { return }
                        if !self.retriedWithHLSMIME && self.isExtensionlessStream, let player = self.player {
                            self.retriedWithHLSMIME = true
                            self.didApplyInitialSeek = false
                            TVBPLogger.shared.warn("VIDEO", "Extensionless stream failed (\(msg)); retrying AVPlayer with HLS MIME override...")
                            let retryItem = self.makePlayerItem(overrideHLSMIME: true)
                            self.observeItem(retryItem)
                            self.armStallWatchdog(timeoutSeconds: 7.5)
                            player.replaceCurrentItem(with: retryItem)
                            player.play()
                            return
                        }

                        TVBPLogger.shared.warn("VIDEO", "AVPlayer failed (\(msg) \(logSummary)); falling back seamlessly to inline HTML5 fullscreen")
                        self.dismissed = true
                        self.player?.pause()
                        self.cleanup()
                        self.onFallbackToInlineFullscreen()
                    }
                default:
                    break
                }
            }
        }

        private func loadSubtitlesIfPresent() {
            let track = session.subtitleTracks.first(where: \.isDefault) ?? session.subtitleTracks.first
            guard let track, let url = URL(string: track.urlString) else { return }
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.setValue(session.userAgent, forHTTPHeaderField: "User-Agent")
            if let ref = session.pageURL?.absoluteString {
                req.setValue(ref, forHTTPHeaderField: "Referer")
            }
            URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
                if let err {
                    TVBPLogger.shared.warn("VIDEO", "Subtitle fetch failed: \(err.localizedDescription)")
                    return
                }
                guard let data, let raw = String(data: data, encoding: .utf8) else { return }
                let parsed = WebVTTParser.parse(raw)
                DispatchQueue.main.async {
                    self?.subtitleCues = parsed
                    TVBPLogger.shared.info("VIDEO", "Loaded \(parsed.count) WebVTT subtitle cues (\(track.label))")
                }
            }.resume()
        }

        func captureFinalTimeBeforeTeardown() {
            if let sec = player?.currentTime().seconds, sec.isFinite, sec >= 1.0,
               (session.progressBox.didAdvancePlayback || session.startTimeSeconds <= 1.0) {
                session.progressBox.lastValidSeconds = sec
            }
        }

        func dismissWithCurrentTime() {
            guard !dismissed else { return }
            dismissed = true
            captureFinalTimeBeforeTeardown()
            let resumeSec = session.progressBox.resolvedResumeSeconds()
            player?.pause()
            cleanup()
            DispatchQueue.main.async {
                self.onDismiss(resumeSec)
            }
        }

        func cleanup() {
            cancelStallWatchdog()
            statusObserver?.invalidate()
            statusObserver = nil
            if let token = timeObserverToken {
                player?.removeTimeObserver(token)
                timeObserverToken = nil
            }
        }
    }
}

private final class TVBPPlayerViewController: AVPlayerViewController, UIGestureRecognizerDelegate {
    var onMenuDismiss: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        // Explicit Menu tap recognizer ensures Siri Remote Back/Menu exits native AVPlayer reliably on tvOS 26.
        let menuTap = UITapGestureRecognizer(target: self, action: #selector(handleMenuButton))
        menuTap.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        menuTap.cancelsTouchesInView = false
        menuTap.delegate = self
        view.addGestureRecognizer(menuTap)
    }

    @objc private func handleMenuButton() {
        onMenuDismiss?()
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .menu }) {
            onMenuDismiss?()
            return
        }
        super.pressesEnded(presses, with: event)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}
