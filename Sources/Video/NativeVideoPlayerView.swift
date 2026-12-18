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
                onDismiss: onDismiss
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
                        onDismiss(nil)
                    }
                }
                .padding(36)
                .background(Color.black.opacity(0.88))
                .cornerRadius(24)
            }
        }
        .onExitCommand {
            onDismiss(nil)
        }
    }
}

private struct AVPlayerControllerRepresentable: UIViewControllerRepresentable {
    let session: NativeVideoSession
    let onSubtitleUpdate: (String) -> Void
    let onError: (String) -> Void
    let onDismiss: (Double?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session, onSubtitleUpdate: onSubtitleUpdate, onError: onError, onDismiss: onDismiss)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = TVBPPlayerViewController()
        controller.onMenuDismiss = { [weak coordinator = context.coordinator] in
            coordinator?.dismissWithCurrentTime()
        }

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

        let asset = AVURLAsset(url: session.streamURL, options: options)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        controller.player = player
        controller.showsPlaybackControls = true

        context.coordinator.attach(player: player, item: item)

        if session.startTimeSeconds > 1.0 {
            let cm = CMTime(seconds: session.startTimeSeconds, preferredTimescale: 600)
            player.seek(to: cm)
        }
        player.play()
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.cleanup()
        uiViewController.player?.pause()
        uiViewController.player = nil
    }

    final class Coordinator: NSObject {
        private let session: NativeVideoSession
        private let onSubtitleUpdate: (String) -> Void
        private let onError: (String) -> Void
        private let onDismiss: (Double?) -> Void

        private weak var player: AVPlayer?
        private var statusObserver: NSKeyValueObservation?
        private var timeObserverToken: Any?
        private var subtitleCues: [SubtitleCue] = []
        private var dismissed = false

        init(
            session: NativeVideoSession,
            onSubtitleUpdate: @escaping (String) -> Void,
            onError: @escaping (String) -> Void,
            onDismiss: @escaping (Double?) -> Void
        ) {
            self.session = session
            self.onSubtitleUpdate = onSubtitleUpdate
            self.onError = onError
            self.onDismiss = onDismiss
        }

        func attach(player: AVPlayer, item: AVPlayerItem) {
            self.player = player
            loadSubtitlesIfPresent()

            statusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
                guard let self else { return }
                switch observedItem.status {
                case .readyToPlay:
                    TVBPLogger.shared.info("VIDEO", "AVPlayer readyToPlay: \(self.session.streamURL.absoluteString.prefix(120))")
                case .failed:
                    let msg = observedItem.error?.localizedDescription ?? "Unknown AVPlayerItem failure"
                    let logSummary = observedItem.errorLog()?.events.last.map {
                        "HTTP \($0.errorStatusCode) \($0.errorComment ?? "")"
                    } ?? ""
                    TVBPLogger.shared.error("VIDEO", "AVPlayer failed: \(msg) \(logSummary)")
                    DispatchQueue.main.async {
                        self.onError("\(msg) \(logSummary)".trimmingCharacters(in: .whitespaces))
                    }
                default:
                    break
                }
            }

            let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
            timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                guard let self, !self.subtitleCues.isEmpty else { return }
                let text = WebVTTParser.activeText(at: time.seconds, in: self.subtitleCues) ?? ""
                self.onSubtitleUpdate(text)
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

        func dismissWithCurrentTime() {
            guard !dismissed else { return }
            dismissed = true
            let seconds = player?.currentTime().seconds
            player?.pause()
            cleanup()
            DispatchQueue.main.async {
                self.onDismiss((seconds?.isFinite == true) ? seconds : nil)
            }
        }

        func cleanup() {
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
