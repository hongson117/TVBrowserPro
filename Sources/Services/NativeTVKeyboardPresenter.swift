import Foundation
import UIKit

enum NativeKeyboardMode {
    case urlOrSearch
    case webInput(inputType: String)
}

/// Triggers the official tvOS full-screen system keyboard (with Siri Dictation AND Apple's native
/// iPhone/iPad Continuity Keyboard notification) using UIKit's native `UIAlertController(style: .alert)`
/// with a single `UITextField`.
///
/// Why UIAlertController instead of a hidden UITextField added to SwiftUI's UIHostingController:
/// - UIKit owns the full modal transition, UISystemInputViewController window lifecycle, and Menu dismissal.
/// - Cannot collide with tvOS 26.x UIVisualEffectView or leave UISystemInputViewController mismatched across windows.
/// - Enforces a strict single-flight guard so rapid `focusin` + `tapAtPoint` events never double-present or freeze input.
@MainActor
final class NativeTVKeyboardPresenter: NSObject, ObservableObject {
    static let shared = NativeTVKeyboardPresenter()

    @Published private(set) var isPresenting: Bool = false

    private weak var activeAlert: UIAlertController?
    private var lastPresentUptime: TimeInterval = 0
    private var completionFired = false

    private override init() {
        super.init()
    }

    func present(
        title: String,
        placeholder: String,
        initialText: String,
        mode: NativeKeyboardMode,
        onComplete: @escaping (_ text: String, _ didSubmit: Bool, _ cancelled: Bool) -> Void
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        // Strict single-flight guard: ignore duplicate triggers (e.g. focusin + tapAtPoint 14ms apart).
        if isPresenting || activeAlert != nil || (now - lastPresentUptime) < 0.45 {
            TVBPLogger.shared.debug("KEYBOARD", "Ignored duplicate keyboard trigger (already active or cooling down)")
            return
        }

        guard let hostWindow = Self.activeKeyWindow(),
              let rootVC = hostWindow.rootViewController else {
            TVBPLogger.shared.error("KEYBOARD", "Cannot present native tvOS keyboard: no active keyWindow/rootViewController")
            return
        }

        let presenterVC = Self.topMostViewController(from: rootVC)
        if presenterVC is UIAlertController {
            TVBPLogger.shared.debug("KEYBOARD", "Ignored keyboard trigger while another UIAlertController is active")
            return
        }

        lastPresentUptime = now
        completionFired = false
        isPresenting = true

        let displayTitle = title.isEmpty ? "Nhập nội dung" : title
        let alert = UIAlertController(title: displayTitle, message: nil, preferredStyle: .alert)
        activeAlert = alert

        let finalize: (_ text: String, _ didSubmit: Bool, _ cancelled: Bool) -> Void = { [weak self, weak alert] text, didSubmit, cancelled in
            guard let self, !self.completionFired else { return }
            self.completionFired = true
            self.activeAlert = nil
            self.isPresenting = false
            // Defensive cleanup: if the alert is still on screen after keyboard exit, dismiss it via its presenter.
            if let alert, let presenter = alert.presentingViewController, !alert.isBeingDismissed {
                presenter.dismiss(animated: false)
            }
            TVBPLogger.shared.info("KEYBOARD", "Native tvOS keyboard finished (submit=\(didSubmit), cancelled=\(cancelled), chars=\(text.count))")
            onComplete(text, didSubmit, cancelled)
        }

        alert.addTextField { [weak self, weak alert] tf in
            self?.configure(textField: tf, placeholder: placeholder.isEmpty ? displayTitle : placeholder, initialText: initialText, mode: mode)
            // Pressing Search / Go / Done directly on the full-screen Apple TV keyboard or iPhone Continuity Keyboard:
            // On tvOS 26, UISystemInputViewController is presented ON TOP of UIAlertController, so we MUST dismiss
            // via alert.presentingViewController (otherwise alert.dismiss only closes the keyboard and leaves the box visible).
            tf.addAction(UIAction { [weak alert] _ in
                guard let alert else { return }
                let typed = alert.textFields?.first?.text ?? ""
                if let presenter = alert.presentingViewController {
                    presenter.dismiss(animated: true) {
                        finalize(typed, true, false)
                    }
                } else {
                    alert.dismiss(animated: true) {
                        finalize(typed, true, false)
                    }
                }
            }, for: .editingDidEndOnExit)
        }

        let primaryTitle: String
        switch mode {
        case .urlOrSearch:
            primaryTitle = "Đi tới / Tìm kiếm"
        case .webInput(let rawType):
            primaryTitle = (rawType.lowercased() == "textarea") ? "Điền chữ" : "Gửi / Tìm kiếm"
        }

        alert.addAction(UIAlertAction(title: primaryTitle, style: .default) { [weak alert] _ in
            let typed = alert?.textFields?.first?.text ?? ""
            finalize(typed, true, false)
        })

        if case .webInput(let rawType) = mode, rawType.lowercased() != "textarea" {
            alert.addAction(UIAlertAction(title: "Chỉ điền chữ", style: .default) { [weak alert] _ in
                let typed = alert?.textFields?.first?.text ?? ""
                finalize(typed, false, false)
            })
        }

        // Pressing Menu on Siri Remote cleanly invokes the cancel action and restores focus to the webpage.
        alert.addAction(UIAlertAction(title: "Hủy", style: .cancel) { _ in
            finalize(initialText, false, true)
        })

        presenterVC.present(alert, animated: true) {
            TVBPLogger.shared.info("KEYBOARD", "Opened native tvOS keyboard modal (iPhone Continuity ready) for '\(displayTitle)'")
            // Immediately invoke the full-screen Apple TV keyboard + iPhone Continuity Keyboard popup.
            DispatchQueue.main.async {
                alert.textFields?.first?.becomeFirstResponder()
            }
        }
    }

    func dismissIfActive() {
        if let alert = activeAlert {
            completionFired = true
            if let presenter = alert.presentingViewController {
                presenter.dismiss(animated: false)
            } else {
                alert.dismiss(animated: false)
            }
            activeAlert = nil
        }
        isPresenting = false
    }

    private func configure(textField: UITextField, placeholder: String, initialText: String, mode: NativeKeyboardMode) {
        textField.text = initialText
        textField.placeholder = placeholder
        textField.autocorrectionType = .no
        textField.autocapitalizationType = .none

        switch mode {
        case .urlOrSearch:
            textField.keyboardType = .URL
            textField.returnKeyType = .go
            textField.isSecureTextEntry = false
        case .webInput(let rawType):
            let kind = rawType.lowercased()
            textField.isSecureTextEntry = (kind == "password")
            switch kind {
            case "url":
                textField.keyboardType = .URL
                textField.returnKeyType = .go
            case "email":
                textField.keyboardType = .emailAddress
                textField.returnKeyType = .done
            case "tel", "number", "numeric":
                textField.keyboardType = .numbersAndPunctuation
                textField.returnKeyType = .done
            case "search":
                textField.keyboardType = .webSearch
                textField.returnKeyType = .search
            case "password", "textarea":
                textField.keyboardType = .default
                textField.returnKeyType = .done
            default:
                textField.keyboardType = .default
                textField.returnKeyType = .search
            }
        }
    }

    private static func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes where scene.activationState == .foregroundActive {
            if let key = scene.windows.first(where: \.isKeyWindow) {
                return key
            }
            if let first = scene.windows.first {
                return first
            }
        }
        return scenes.first?.windows.first
    }

    private static func topMostViewController(from root: UIViewController) -> UIViewController {
        var current = root
        while let presented = current.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }
}
