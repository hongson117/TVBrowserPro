import GameController
import SwiftUI
import TVBrowserCore
import UIKit

/// Hosts the active tab's private WKWebView and holds tvOS Focus Engine ownership whenever
/// the user is browsing a webpage (so Select / D-pad arrows never leak to the Top Bar).
struct WebKitCanvasView: UIViewControllerRepresentable {
    let webView: UIView
    let isInteractive: Bool
    let focusRecoveryToken: Int
    @ObservedObject var store: BrowserStore

    func makeUIViewController(context: Context) -> TVBPWebSurfaceViewController {
        let vc = TVBPWebSurfaceViewController()
        vc.store = store
        vc.setInputActive(isInteractive, recoveryToken: focusRecoveryToken)
        vc.mountWebView(webView)
        return vc
    }

    func updateUIViewController(_ uiViewController: TVBPWebSurfaceViewController, context: Context) {
        uiViewController.store = store
        uiViewController.setInputActive(isInteractive, recoveryToken: focusRecoveryToken)
        uiViewController.mountWebView(webView)
    }
}

final class TVBPFocusableHostView: UIView {
    var allowsFocus: Bool = true
    override var canBecomeFocused: Bool { allowsFocus }
}

final class TVBPWebSurfaceViewController: UIViewController {
    weak var store: BrowserStore?
    private(set) var isInputActive: Bool = true

    private let focusHostView = TVBPFocusableHostView()
    private weak var mountedWebView: UIView?
    private var lastPanTranslation: CGPoint = .zero
    private var panDragUnlocked: Bool = false
    private var smoothedPanDX: Double = 0
    private var smoothedPanDY: Double = 0
    private var isSelectPressed: Bool = false
    private var heldDirection: SpatialDirection?
    private var holdTickCount: Int = 0
    private var inputDisplayTimer: Timer?
    private var activeController: GCController?

    override var canBecomeFirstResponder: Bool { true }
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        isInputActive ? [focusHostView] : []
    }

    override func loadView() {
        focusHostView.backgroundColor = UIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1.0)
        view = focusHostView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupGestures()
        setupControllerObservers()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        claimFocusIfActive()
        startInputLoop()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        inputDisplayTimer?.invalidate()
        inputDisplayTimer = nil
    }

    deinit {
        inputDisplayTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    private var lastRecoveryToken: Int = -1

    func setInputActive(_ active: Bool, recoveryToken: Int) {
        let changed = (isInputActive != active) || (recoveryToken != lastRecoveryToken)
        isInputActive = active
        lastRecoveryToken = recoveryToken
        focusHostView.allowsFocus = active
        if !active {
            heldDirection = nil
        }
        if changed && active {
            claimFocusIfActive()
        }
    }

    private func claimFocusIfActive() {
        guard isInputActive else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isInputActive else { return }
            self.becomeFirstResponder()
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
        }
        // Second delayed pass guarantees focus & cursor survive modal dismissal animations on tvOS 26.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.isInputActive else { return }
            self.becomeFirstResponder()
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
        }
    }

    func mountWebView(_ newWebView: UIView) {
        guard mountedWebView !== newWebView else { return }
        mountedWebView?.removeFromSuperview()
        newWebView.removeFromSuperview()
        newWebView.frame = view.bounds
        newWebView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        newWebView.isUserInteractionEnabled = false
        view.insertSubview(newWebView, at: 0)
        mountedWebView = newWebView
        claimFocusIfActive()
    }

    private func setupGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleTouchpadPan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        view.addGestureRecognizer(pan)

        let playPauseTap = UITapGestureRecognizer(target: self, action: #selector(handlePlayPauseTap))
        playPauseTap.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        view.addGestureRecognizer(playPauseTap)

        let playPauseHold = UILongPressGestureRecognizer(target: self, action: #selector(handlePlayPauseLongPress(_:)))
        playPauseHold.allowedPressTypes = [NSNumber(value: UIPress.PressType.playPause.rawValue)]
        playPauseHold.minimumPressDuration = 0.55
        view.addGestureRecognizer(playPauseHold)
        playPauseTap.require(toFail: playPauseHold)

        let menuTap = UITapGestureRecognizer(target: self, action: #selector(handleMenuTap))
        menuTap.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        view.addGestureRecognizer(menuTap)
    }

    @objc private func handleTouchpadPan(_ gesture: UIPanGestureRecognizer) {
        guard isInputActive, let store else { return }
        if isSelectPressed {
            // Freeze pointer while thumb physically presses down on the Siri Remote clickpad (prevents click drift).
            lastPanTranslation = gesture.translation(in: view)
            return
        }
        let translation = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            lastPanTranslation = translation
            panDragUnlocked = false
            smoothedPanDX = 0
            smoothedPanDY = 0
        case .changed:
            // Larger deadzone prevents resting thumb before Select/D-pad click from nudging cursor off tiny buttons.
            if !panDragUnlocked {
                if hypot(translation.x, translation.y) < 22.0 {
                    return
                }
                panDragUnlocked = true
                lastPanTranslation = translation
                return
            }
            let rawDX = min(max(Double(translation.x - lastPanTranslation.x), -75.0), 75.0)
            let rawDY = min(max(Double(translation.y - lastPanTranslation.y), -75.0), 75.0)
            guard hypot(rawDX, rawDY) >= 1.2 else { return }
            lastPanTranslation = translation
            // Exponential smoothing + 0.55 base scale (tvOS translation is already in 1920x1080 screen points).
            smoothedPanDX = smoothedPanDX * 0.45 + rawDX * 0.55
            smoothedPanDY = smoothedPanDY * 0.45 + rawDY * 0.55
            store.moveCursor(deltaX: smoothedPanDX * 0.55, deltaY: smoothedPanDY * 0.55, clearHighlight: true)
        default:
            lastPanTranslation = .zero
            panDragUnlocked = false
            smoothedPanDX = 0
            smoothedPanDY = 0
        }
    }

    @objc private func handlePlayPauseTap() {
        guard let store else { return }
        if store.isInlineVideoFullscreen {
            store.controlInlineVideo("togglePlay")
        } else if store.activeOverlay == .none {
            store.isToolbarFocused.toggle()
        }
    }

    @objc private func handlePlayPauseLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, isInputActive, let store else { return }
        store.triggerFullscreenVideo(atScreenPoint: store.cursorPosition)
    }

    @objc private func handleMenuTap() {
        guard let store else { return }
        if store.activeOverlay != .none {
            store.activeOverlay = .none
        } else if store.isInlineVideoFullscreen {
            store.exitInlineVideoIfNeeded()
        } else if store.isToolbarFocused {
            store.isToolbarFocused = false
        } else if store.cursorMode == .scroll {
            store.setCursorMode(.smart)
        } else {
            store.goBack()
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard isInputActive, let store else {
            super.pressesBegan(presses, with: event)
            return
        }

        var handled = false
        for press in presses {
            switch press.type {
            case .upArrow:
                heldDirection = .up
                holdTickCount = 0
                store.stepDirection(.up, continuous: false)
                handled = true
            case .downArrow:
                heldDirection = .down
                holdTickCount = 0
                store.stepDirection(.down, continuous: false)
                handled = true
            case .leftArrow:
                if store.isInlineVideoFullscreen {
                    store.controlInlineVideo("seekBackward")
                } else {
                    heldDirection = .left
                    holdTickCount = 0
                    store.stepDirection(.left, continuous: false)
                }
                handled = true
            case .rightArrow:
                if store.isInlineVideoFullscreen {
                    store.controlInlineVideo("seekForward")
                } else {
                    heldDirection = .right
                    holdTickCount = 0
                    store.stepDirection(.right, continuous: false)
                }
                handled = true
            case .select:
                isSelectPressed = true
                handled = true
            default:
                break
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard isInputActive, let store else {
            super.pressesEnded(presses, with: event)
            return
        }

        var handled = false
        for press in presses {
            switch press.type {
            case .upArrow, .downArrow, .leftArrow, .rightArrow:
                heldDirection = nil
                holdTickCount = 0
                handled = true
            case .select:
                isSelectPressed = false
                if store.isInlineVideoFullscreen {
                    store.controlInlineVideo("togglePlay")
                } else if store.cursorMode == .scroll {
                    store.setCursorMode(.smart)
                    store.showToast("Đã bật lại Smart D-Pad · Bấm Select để nhấn")
                } else {
                    store.clickAtCursor()
                }
                handled = true
            default:
                break
            }
        }
        if !handled {
            super.pressesEnded(presses, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        isSelectPressed = false
        heldDirection = nil
        holdTickCount = 0
        super.pressesCancelled(presses, with: event)
    }

    private func setupControllerObservers() {
        activeController = GCController.controllers().first
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerChanged),
            name: .GCControllerDidConnect,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerChanged),
            name: .GCControllerDidDisconnect,
            object: nil
        )
    }

    @objc private func controllerChanged() {
        activeController = GCController.controllers().first
    }

    private func startInputLoop() {
        inputDisplayTimer?.invalidate()
        inputDisplayTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isInputActive, let store = self.store else { return }

                if let dir = self.heldDirection {
                    self.holdTickCount += 1
                    // Smooth 2-stage ramp: gentle 5.5 px/frame for precise button aiming, then 13 px/frame cruise.
                    if self.holdTickCount > 12 {
                        let speed = self.holdTickCount < 36 ? 5.5 : 13.0
                        store.stepDirection(dir, continuous: true, linearSpeed: speed)
                    }
                } else {
                    self.holdTickCount = 0
                }

                if let pad = self.activeController?.extendedGamepad {
                    let lx = Double(pad.leftThumbstick.xAxis.value)
                    let ly = Double(-pad.leftThumbstick.yAxis.value)
                    if abs(lx) > 0.14 || abs(ly) > 0.14 {
                        store.moveCursor(deltaX: lx * 11.0, deltaY: ly * 11.0, clearHighlight: true)
                    }
                    let ry = Double(-pad.rightThumbstick.yAxis.value)
                    if abs(ry) > 0.18 {
                        store.scrollActivePage(dx: 0, dy: ry * 20.0)
                    }
                }
            }
        }
    }
}

/// Renders the Smart D-Pad element highlight box, the virtual mouse pointer, and a compact mode HUD.
struct CursorOverlayView: View {
    let position: CursorPoint
    let highlightRect: CGRect?
    let mode: CursorMode
    let hoverKind: CursorHoverKind
    let clickPulse: Int
    let hasPlayableVideo: Bool

    @State private var rippleScale: CGFloat = 0.5
    @State private var rippleOpacity: Double = 0.0

    var body: some View {
        ZStack(alignment: .topLeading) {
            if mode == .smart, let rect = highlightRect, rect.width > 4, rect.height > 4 {
                RoundedRectangle(cornerRadius: min(12, max(4, min(rect.width, rect.height) * 0.18)))
                    .stroke(Color.cyan, lineWidth: 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: min(12, max(4, min(rect.width, rect.height) * 0.18)))
                            .fill(Color.cyan.opacity(0.14))
                    )
                    .frame(width: rect.width + 8, height: rect.height + 8)
                    .position(x: rect.midX, y: rect.midY)
                    .shadow(color: .cyan.opacity(0.55), radius: 8)
                    .animation(.easeOut(duration: 0.12), value: rect)
            }

            if mode != .scroll {
                Circle()
                    .stroke(Color.cyan.opacity(0.9), lineWidth: 3)
                    .frame(width: 46, height: 46)
                    .scaleEffect(rippleScale)
                    .opacity(rippleOpacity)
                    .position(x: position.x, y: position.y)

                cursorGlyph
                    .position(x: position.x + 8, y: position.y + 10)
                    .shadow(color: .black.opacity(0.8), radius: 5, x: 0, y: 2)
            }

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Image(systemName: modeIcon)
                            .foregroundColor(modeColor)
                        Text(modeHint)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundColor(.white.opacity(0.92))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.70))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    )
                    .cornerRadius(14)
                    .padding(.trailing, 32)
                    .padding(.bottom, 22)
                }
            }
        }
        .allowsHitTesting(false)
        .onChange(of: clickPulse) { _, _ in
            rippleScale = 0.4
            rippleOpacity = 0.95
            withAnimation(.easeOut(duration: 0.28)) {
                rippleScale = 1.65
                rippleOpacity = 0.0
            }
        }
    }

    private var modeIcon: String {
        switch mode {
        case .smart: return "dot.scope"
        case .cursor: return "cursorarrow"
        case .scroll: return "arrow.up.and.down.circle.fill"
        }
    }

    private var modeColor: Color {
        switch mode {
        case .smart: return .cyan
        case .cursor: return .green
        case .scroll: return .orange
        }
    }

    private var modeHint: String {
        if hasPlayableVideo {
            return "Video sẵn sàng · Giữ Play/Pause: Phóng lớn · Mũi tên/Vuốt nhẹ: Di chuột · Select: Nhấn"
        }
        switch mode {
        case .smart: return "Smart D-Pad · Mũi tên: Chọn nút/Di chậm · Select: Nhấn · Play/Pause: Thanh công cụ"
        case .cursor: return "Chuột tự do · Mũi tên/Vuốt nhẹ: Di chính xác · Select: Nhấn · Play/Pause: Thanh công cụ"
        case .scroll: return "Cuộn trang · Mũi tên: Cuộn · Select/Menu: Quay lại chọn nút"
        }
    }

    @ViewBuilder
    private var cursorGlyph: some View {
        switch hoverKind {
        case .pointer:
            Image(systemName: "hand.point.up.left.fill")
                .font(.system(size: 32, weight: .bold))
                .foregroundColor(.cyan)
        case .text:
            Image(systemName: "character.cursor.ibeam")
                .font(.system(size: 30, weight: .bold))
                .foregroundColor(.yellow)
        case .default:
            Image(systemName: "cursorarrow")
                .font(.system(size: 32, weight: .bold))
                .foregroundColor(.white)
        }
    }
}
