import AppKit
import LocalAuthentication

/// Asks for Touch ID before every state-changing action. Falls back to Apple Watch or the account
/// password when biometrics are unavailable (`.deviceOwnerAuthentication`).
final class ConfirmationGate {
    /// Session-only on purpose: a persisted flag could be switched off with `defaults write` without any prompt.
    private(set) var isEnabled = true
    private(set) var isPrompting = false
    var onStateChange: (() -> Void)?
    var onFailure: ((String) -> Void)?

    private var context: LAContext?

    /// Runs `action` on the main queue only after the user is verified. `otherwise` runs when the
    /// user cancels or verification fails.
    func confirm(_ reason: String, force: Bool = false, otherwise: (() -> Void)? = nil, then action: @escaping () -> Void) {
        guard force || isEnabled else {
            action()
            return
        }
        guard !isPrompting else {
            otherwise?()
            return
        }
        let context = LAContext()
        context.localizedCancelTitle = L("gate.cancel")
        context.localizedFallbackTitle = L("gate.password")
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            if (policyError as? LAError)?.code == .passcodeNotSet {
                // An account without a password has nothing to verify; failing closed would lock the user out.
                action()
            } else {
                onFailure?(L("gate.error", policyError?.localizedDescription ?? ""))
                otherwise?()
            }
            return
        }
        self.context = context
        isPrompting = true
        onStateChange?()
        NSApp.activate(ignoringOtherApps: true)
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] success, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isPrompting = false
                self.context = nil
                self.onStateChange?()
                if success {
                    action()
                    return
                }
                if let code = (error as? LAError)?.code, ![.userCancel, .systemCancel, .appCancel].contains(code) {
                    self.onFailure?(L("gate.error", error?.localizedDescription ?? ""))
                }
                otherwise?()
            }
        }
    }

    /// Turning the gate off needs the same confirmation as any other action.
    func setEnabled(_ enabled: Bool) {
        if enabled {
            isEnabled = true
            onStateChange?()
        } else {
            confirm(L("reason.gate.off"), force: true) { [weak self] in
                self?.isEnabled = false
                self?.onStateChange?()
            }
        }
    }

    func invalidate() {
        context?.invalidate()
    }
}
