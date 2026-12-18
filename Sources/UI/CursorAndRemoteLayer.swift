import GameController
import SwiftUI
import TVBrowserCore
import UIKit

/// Hosts the active tab's private WKWebView and captures Siri Remote touchpad, D-pad, Select,
/// Play/Pause, Menu, and optional Bluetooth GameController input for smooth Cursor & Scroll control.
struct WebKitCanvasView: UIViewControllerRepresentable {
    let webView: UIView
    let isInteractive: Bool
    @ObservedObject var store: BrowserStore

    func makeUIViewController(context: Context) -> TVBPWebSurfaceViewController {
        let vc = TVBPWebSurfaceViewController()
        vc.store = store
        vc.mountWebView(webView)
        return vc
    }

    func updateUIViewController(_ uiViewController: TVBPWebSurfaceViewController, context: Context) {
        uiViewController.store = store
        uiViewController.isInputActive = isInteractive
        uiViewController.mountWebView(webView)
    }
}

final class TVBPWebSurfaceViewController: UIViewController {
    weak var store: BrowserStore?
    var isInputActive: Bool = true

    private weak var mountedWebView: UIView?
    private var lastPanTranslation: CGPoint = .zero
    private var lastSelectTimestamp: TimeInterval = 0
    private var heldArrowDirection: CGVector = .zero
    private var inputDisplayTimer: Timer?
    private var activeController: GCController?

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1.0)
        setupGestures()
        setupControllerObservers()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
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

    func mountWebView(_ newWebView: UIView) {
        guard mountedWebView !== newWebView else { return }
        mountedWebView?.removeFromSuperview()
        newWebView.removeFromSuperview()
        newWebView.frame = view.bounds
        newWebView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(newWebView, at: 0)
        mountedWebView = newWebView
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
        let translation = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            lastPanTranslation = translation
        case .changed:
            let dx = Double(translation.x - lastPanTranslation.x) * 1.15
            let dy = Double(translation.y - lastPanTranslation.y) * 1.15
            lastPanTranslation = translation
            Task { @MainActor in
                store.moveCursor(deltaX: dx, deltaY: dy)
            }
        default:
            lastPanTranslation = .zero
        }
    }

    @objc private func handlePlayPauseTap() {
        guard isInputActive, let store else { return }
        Task { @MainActor in
            if store.isInlineVideoFullscreen {
                store.controlInlineVideo("togglePlay")
            } else {
                store.showTopBar = true
                store.isToolbarFocused.toggle()
            }
        }
    }

    @objc private func handlePlayPauseLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, isInputActive, let store else { return }
        Task { @MainActor in
            store.triggerFullscreenVideo(atScreenPoint: store.cursorPosition)
        }
    }

    @objc private func handleMenuTap() {
        guard isInputActive, let store else { return }
        Task { @MainActor in
            if store.activeOverlay != .none {
                store.activeOverlay = .none
            } else if store.isInlineVideoFullscreen {
                store.exitInlineVideoIfNeeded()
            } else if store.isToolbarFocused {
                store.isToolbarFocused = false
            } else if store.cursorMode == .scroll {
                store.toggleCursorMode()
            } else {
                store.goBack()
            }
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
                if store.cursorMode == .cursor && store.cursorPosition.y <= (store.showTopBar ? 98 : 14) {
                    Task { @MainActor in
                        store.showTopBar = true
                        store.isToolbarFocused = true
                    }
                } else {
                    heldArrowDirection = CGVector(dx: 0, dy: -1)
                    stepArrowInput(direction: heldArrowDirection)
                }
                handled = true
            case .downArrow:
                heldArrowDirection = CGVector(dx: 0, dy: 1)
                stepArrowInput(direction: heldArrowDirection)
                handled = true
            case .leftArrow:
                if store.isInlineVideoFullscreen {
                    Task { @MainActor in store.controlInlineVideo("seekBackward") }
                } else {
                    heldArrowDirection = CGVector(dx: -1, dy: 0)
                    stepArrowInput(direction: heldArrowDirection)
                }
                handled = true
            case .rightArrow:
                if store.isInlineVideoFullscreen {
                    Task { @MainActor in store.controlInlineVideo("seekForward") }
                } else {
                    heldArrowDirection = CGVector(dx: 1, dy: 0)
                    stepArrowInput(direction: heldArrowDirection)
                }
                handled = true
            case .select:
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
                heldArrowDirection = .zero
                handled = true
            case .select:
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastSelectTimestamp < 0.34 {
                    lastSelectTimestamp = 0
                    Task { @MainActor in
                        store.toggleCursorMode()
                    }
                } else {
                    lastSelectTimestamp = now
                    Task { @MainActor in
                        if store.cursorMode == .scroll {
                            store.toggleCursorMode()
                        } else {
                            store.clickAtCursor()
                        }
                    }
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
        heldArrowDirection = .zero
        super.pressesCancelled(presses, with: event)
    }

    private func stepArrowInput(direction: CGVector) {
        guard let store else { return }
        let stepX = Double(direction.dx) * (store.cursorMode == .scroll ? 110.0 : 22.0)
        let stepY = Double(direction.dy) * (store.cursorMode == .scroll ? 140.0 : 22.0)
        Task { @MainActor in
            if store.cursorMode == .scroll {
                store.scrollActivePage(dx: stepX, dy: stepY)
            } else {
                store.moveCursor(deltaX: stepX, deltaY: stepY)
            }
        }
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
            guard let self, self.isInputActive, let store = self.store else { return }

            if self.heldArrowDirection != .zero {
                let dir = self.heldArrowDirection
                Task { @MainActor in
                    let speed = (store.cursorMode == .scroll) ? 18.0 : 12.0
                    let dx = Double(dir.dx) * speed
                    let dy = Double(dir.dy) * speed
                    if store.cursorMode == .scroll {
                        store.scrollActivePage(dx: dx * 1.4, dy: dy * 1.4)
                    } else {
                        store.moveCursor(deltaX: dx, deltaY: dy)
                    }
                }
            }

            // Support optional Bluetooth game controller left thumbstick for effortless cursor control.
            if let pad = self.activeController?.extendedGamepad {
                let lx = Double(pad.leftThumbstick.xAxis.value)
                let ly = Double(-pad.leftThumbstick.yAxis.value)
                if abs(lx) > 0.14 || abs(ly) > 0.14 {
                    Task { @MainActor in
                        store.moveCursor(deltaX: lx * 16.0, deltaY: ly * 16.0)
                    }
                }
                let ry = Double(-pad.rightThumbstick.yAxis.value)
                if abs(ry) > 0.18 {
                    Task { @MainActor in
                        store.scrollActivePage(dx: 0, dy: ry * 24.0)
                    }
                }
            }
        }
    }
}

/// Renders the virtual mouse cursor (arrow, pointer hand, text I-beam) and compact mode indicator pill.
struct CursorOverlayView: View {
    let position: CursorPoint
    let mode: CursorMode
    let hoverKind: CursorHoverKind
    let clickPulse: Int

    @State private var rippleScale: CGFloat = 0.5
    @State private var rippleOpacity: Double = 0.0

    var body: some View {
        ZStack(alignment: .topLeading) {
            if mode == .cursor {
                Circle()
                    .stroke(Color.cyan.opacity(0.85), lineWidth: 3)
                    .frame(width: 44, height: 44)
                    .scaleEffect(rippleScale)
                    .opacity(rippleOpacity)
                    .position(x: position.x, y: position.y)

                cursorGlyph
                    .position(x: position.x + 8, y: position.y + 10)
                    .shadow(color: .black.opacity(0.7), radius: 5, x: 0, y: 2)
            }

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Image(systemName: mode == .cursor ? "cursorarrow" : "arrow.up.and.down.circle.fill")
                            .foregroundColor(mode == .cursor ? .cyan : .orange)
                        Text(mode == .cursor ? "Cursor · Click đúp Select đổi Cuộn · Giữ Play mở Video Full" : "Scroll Mode · Bấm Menu/Select để bật lại Con trỏ")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(.white.opacity(0.9))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.68))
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
