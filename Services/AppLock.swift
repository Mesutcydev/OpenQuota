import LocalAuthentication
import SwiftUI

/// Optional Face ID / passcode gate. Balances and spend are not secret in
/// the way a password is, but they are private, and the app holds keys that
/// can read an organization's billing.
@MainActor
@Observable
final class AppLock {
    private(set) var isLocked = false
    @ObservationIgnored private var window: UIWindow?
    private var isAuthenticating = false

    /// Shows or removes the cover. It has a window of its own because an
    /// overlay in the root view sits underneath any open sheet or alert.
    func setCovered(_ covered: Bool, unlock: @escaping () -> Void) {
        guard covered else {
            window?.isHidden = true
            window = nil
            return
        }
        guard window == nil, let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        let cover = UIWindow(windowScene: scene)
        cover.overrideUserInterfaceStyle = scene.windows.first?.overrideUserInterfaceStyle ?? .unspecified
        cover.windowLevel = .alert + 1
        cover.rootViewController = UIHostingController(rootView: LockCover(lock: self, unlock: unlock))
        cover.accessibilityViewIsModal = true
        cover.isHidden = false
        window = cover
        // The keyboard would stay up in front of the cover.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// Called when the app goes to the background.
    func lockIfEnabled(_ enabled: Bool) {
        if enabled { isLocked = true }
    }

    func unlock(enabled: Bool) async {
        guard enabled else { isLocked = false; return }
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        let context = LAContext()
        var error: NSError?
        // deviceOwnerAuthentication falls back to the passcode, so a failed
        // Face ID never locks someone out of their own app.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isLocked = false
            return
        }
        let ok = (try? await context.evaluatePolicy(
            .deviceOwnerAuthentication, localizedReason: "Unlock Open Quota")) ?? false
        if ok { isLocked = false }
    }

    /// Whether this device can lock at all (no passcode set means no).
    static var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    static var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }
}

/// Solid, so nothing shows through in the app switcher. The button only
/// appears once the app is locked; while merely inactive it just hides.
struct LockCover: View {
    let lock: AppLock
    let unlock: () -> Void

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(Theme.brand)
                if lock.isLocked {
                    Text("Open Quota is locked")
                        .font(.headline)
                    Button("Unlock with \(AppLock.biometryName)", action: unlock)
                        .buttonStyle(PrimaryButtonStyle())
                        .frame(maxWidth: 280)
                }
            }
        }
        .fontDesign(.monospaced)
    }
}
