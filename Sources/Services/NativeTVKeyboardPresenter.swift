import Foundation
import UIKit

enum NativeKeyboardMode {
    case urlOrSearch
    case webInput(inputType: String)
}

/// Triggers the official tvOS full-screen system keyboard (with Siri Dictation AND Apple's native
/// iPhone/iPad Continuity Keyboard notification) safely inside a dedicated UIAlertController / retained UITextField.
/// Never removes the UITextField synchronously inside UIControl editing callbacks to prevent UIKit use-after-free
/// crashes on tvOS 26.x when _UISystemInputViewController finishes resigning first responder.
@MainActor
final class NativeTVKeyboardPresenter: NSObject, ObservableObject, UITextFieldDelegate {
    static let shared = NativeTVKeyboardPresenter()

    @Published private(set) var isPresenting: Bool = false

    // Strong retention until asynchronous post-dismiss cleanup so UIKit never messages a freed UITextField.
    private var retainedTextField: UITextField?
    private weak var activeAlert: UIAlertController?
    private var pendingInitialText: String = ""
    private var pendingCompletion: ((_ text: String, _ didSubmit: Bool, _ cancelled: Bool) -> Void)?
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
        dismissIfActive()

        guard let hostWindow = Self.activeKeyWindow(),
              let rootVC = hostWindow.rootViewController else {
            TVBPLogger.shared.error("KEYBOARD", "Cannot present native tvOS keyboard: no active keyWindow/rootViewController")
            onComplete(initialText, false, true)
            return
        }

        let presenterVC = Self.topMostViewController(from: rootVC)
        let hostView = Self.safeSubviewContainer(in: hostWindow, rootVC: rootVC)

        let textField = UITextField(frame: CGRect(x: 0, y: 0, width: 4, height: 4))
        textField.alpha = 0.02
        textField.delegate = self
        configure(textField: textField, placeholder: placeholder.isEmpty ? title : placeholder, initialText: initialText, mode: mode)

        completionFired = false
        isPresenting = true
        pendingInitialText = initialText
        pendingCompletion = onComplete
        retainedTextField = textField

        textField.addTarget(self, action: #selector(handleEditingDidEndOnExit(_:)), for: .editingDidEndOnExit)
        textField.addTarget(self, action: #selector(handleEditingDidEnd(_:)), for: .editingDidEnd)

        hostView.addSubview(textField)
        if textField.becomeFirstResponder() {
            TVBPLogger.shared.info("KEYBOARD", "Opened native tvOS full-screen keyboard (iPhone Continuity ready) for '\(title)'")
            return
        }

        TVBPLogger.shared.warn("KEYBOARD", "Direct UITextField.becomeFirstResponder returned false; using UIAlertController fallback")
        scheduleCleanup(textField: textField)
        presentAlertFallback(
            on: presenterVC,
            title: title,
            placeholder: placeholder,
            initialText: initialText,
            mode: mode,
            onComplete: onComplete
        )
    }

    @objc private func handleEditingDidEndOnExit(_ sender: UITextField) {
        finishHiddenField(sender, didSubmit: true)
    }

    @objc private func handleEditingDidEnd(_ sender: UITextField) {
        finishHiddenField(sender, didSubmit: false)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        finishHiddenField(textField, didSubmit: true)
        return true
    }

    private func finishHiddenField(_ field: UITextField, didSubmit: Bool) {
        guard !completionFired else { return }
        completionFired = true

        let typed = field.text ?? ""
        let initial = pendingInitialText
        let completion = pendingCompletion
        pendingCompletion = nil

        let changed = (typed != initial)
        TVBPLogger.shared.info("KEYBOARD", "Native tvOS keyboard finished (submit=\(didSubmit), changed=\(changed), chars=\(typed.count))")

        // Defer both UITextField removal and SwiftUI navigation mutation until after UIKit finishes
        // dismissing _UISystemInputViewController on the next runloop turn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self else { return }
            self.isPresenting = false
            completion?(typed, didSubmit, !didSubmit && !changed)
        }
        scheduleCleanup(textField: field)
    }

    private func scheduleCleanup(textField: UITextField) {
        textField.delegate = nil
        textField.removeTarget(self, action: nil, for: .allEvents)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) { [weak self] in
            textField.resignFirstResponder()
            textField.removeFromSuperview()
            if self?.retainedTextField === textField {
                self?.retainedTextField = nil
            }
        }
    }

    func dismissIfActive() {
        completionFired = true
        pendingCompletion = nil
        if let tf = retainedTextField {
            scheduleCleanup(textField: tf)
        }
        if let alert = activeAlert {
            alert.dismiss(animated: false)
            activeAlert = nil
        }
        isPresenting = false
    }

    private func presentAlertFallback(
        on presenter: UIViewController,
        title: String,
        placeholder: String,
        initialText: String,
        mode: NativeKeyboardMode,
        onComplete: @escaping (_ text: String, _ didSubmit: Bool, _ cancelled: Bool) -> Void
    ) {
        completionFired = false
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] tf in
            self?.configure(textField: tf, placeholder: placeholder, initialText: initialText, mode: mode)
        }
        alert.addAction(UIAlertAction(title: "Xong / Gửi", style: .default) { [weak self, weak alert] _ in
            guard let self, !self.completionFired else { return }
            self.completionFired = true
            let text = alert?.textFields?.first?.text ?? ""
            self.activeAlert = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                self.isPresenting = false
                onComplete(text, true, false)
            }
        })
        alert.addAction(UIAlertAction(title: "Hủy", style: .cancel) { [weak self] _ in
            guard let self, !self.completionFired else { return }
            self.completionFired = true
            self.activeAlert = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                self.isPresenting = false
                onComplete(initialText, false, true)
            }
        })
        activeAlert = alert
        presenter.present(alert, animated: true) {
            alert.textFields?.first?.becomeFirstResponder()
        }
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

    private static func safeSubviewContainer(in window: UIWindow, rootVC: UIViewController) -> UIView {
        if let rootView = rootVC.view {
            if let effectView = rootView as? UIVisualEffectView {
                return effectView.contentView
            }
            return rootView
        }
        return window
    }

    private static func topMostViewController(from root: UIViewController) -> UIViewController {
        var current = root
        while let presented = current.presentedViewController {
            current = presented
        }
        return current
    }
}
