import Foundation
import UIKit

enum NativeKeyboardMode {
    case urlOrSearch
    case webInput(inputType: String)
}

/// Triggers the official tvOS full-screen system keyboard (with Siri Dictation AND Apple's native
/// iPhone/iPad Continuity Keyboard notification) directly via UIKit `UITextField.becomeFirstResponder()`.
@MainActor
final class NativeTVKeyboardPresenter: NSObject, ObservableObject {
    static let shared = NativeTVKeyboardPresenter()

    @Published private(set) var isPresenting: Bool = false

    private weak var activeTextField: UITextField?
    private weak var activeAlert: UIAlertController?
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

        let hostView = Self.topMostViewController(from: rootVC).view ?? rootVC.view!
        let textField = UITextField(frame: CGRect(x: 0, y: 0, width: 4, height: 4))
        textField.alpha = 0.02
        configure(textField: textField, placeholder: placeholder.isEmpty ? title : placeholder, initialText: initialText, mode: mode)

        completionFired = false
        isPresenting = true
        activeTextField = textField

        // User pressed the keyboard primary button (Search / Go / Done) on Apple TV or iPhone Continuity Keyboard.
        textField.addAction(UIAction { [weak self, weak textField] _ in
            guard let self, !self.completionFired else { return }
            self.completionFired = true
            let typed = textField?.text ?? ""
            textField?.removeFromSuperview()
            self.activeTextField = nil
            self.isPresenting = false
            TVBPLogger.shared.info("KEYBOARD", "Native tvOS keyboard submitted (\(typed.count) chars)")
            onComplete(typed, true, false)
        }, for: .editingDidEndOnExit)

        // User backed out with Siri Remote Menu button or closed keyboard on iPhone.
        textField.addAction(UIAction { [weak self, weak textField] _ in
            guard let self, !self.completionFired else { return }
            self.completionFired = true
            let typed = textField?.text ?? ""
            textField?.removeFromSuperview()
            self.activeTextField = nil
            self.isPresenting = false
            let changed = (typed != initialText)
            TVBPLogger.shared.info("KEYBOARD", "Native tvOS keyboard ended (changed=\(changed), chars=\(typed.count))")
            onComplete(typed, false, !changed)
        }, for: .editingDidEnd)

        hostView.addSubview(textField)
        let became = textField.becomeFirstResponder()
        if became {
            TVBPLogger.shared.info("KEYBOARD", "Opened native tvOS full-screen keyboard (iPhone Continuity ready) for '\(title)'")
            return
        }

        // Fallback: if direct becomeFirstResponder was deferred, present UIAlertController with textField.
        TVBPLogger.shared.warn("KEYBOARD", "Direct UITextField.becomeFirstResponder returned false; using UIAlertController fallback")
        textField.removeFromSuperview()
        activeTextField = nil
        presentAlertFallback(
            on: Self.topMostViewController(from: rootVC),
            title: title,
            placeholder: placeholder,
            initialText: initialText,
            mode: mode,
            onComplete: onComplete
        )
    }

    func dismissIfActive() {
        if let tf = activeTextField {
            completionFired = true
            tf.resignFirstResponder()
            tf.removeFromSuperview()
            activeTextField = nil
        }
        if let alert = activeAlert {
            completionFired = true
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
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] tf in
            self?.configure(textField: tf, placeholder: placeholder, initialText: initialText, mode: mode)
        }
        alert.addAction(UIAlertAction(title: "Xong / Gửi", style: .default) { [weak self, weak alert] _ in
            guard let self, !self.completionFired else { return }
            self.completionFired = true
            let text = alert?.textFields?.first?.text ?? ""
            self.activeAlert = nil
            self.isPresenting = false
            onComplete(text, true, false)
        })
        alert.addAction(UIAlertAction(title: "Hủy", style: .cancel) { [weak self] _ in
            guard let self, !self.completionFired else { return }
            self.completionFired = true
            self.activeAlert = nil
            self.isPresenting = false
            onComplete(initialText, false, true)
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

    private static func topMostViewController(from root: UIViewController) -> UIViewController {
        var current = root
        while let presented = current.presentedViewController {
            current = presented
        }
        return current
    }
}
