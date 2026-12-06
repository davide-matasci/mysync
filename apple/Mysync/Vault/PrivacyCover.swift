import SwiftUI
import UIKit

/// What is on the screen while the vault is not in front, so that nothing of
/// it shows in the app switcher. It is a window of its own, above everything
/// the app shows: a sheet with a login open in it is covered like the rest.
@MainActor
final class PrivacyCover {
    private var window: UIWindow?

    func show() {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: Cover())
        window.isHidden = false
        self.window = window
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}

private struct Cover: View {
    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            Image(systemName: "key.fill")
                .font(.system(size: 52))
                .foregroundStyle(Color.mysync)
        }
    }
}
