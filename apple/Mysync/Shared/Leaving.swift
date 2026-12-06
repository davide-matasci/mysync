import UIKit

/// Runs `work` as the app leaves the screen, asking iOS for the moment it
/// takes: what was just typed should not wait on this device until the app
/// is opened again.
@MainActor
func whileLeaving(_ work: @escaping @MainActor () async -> Void) {
    let moment = Moment()
    moment.id = UIApplication.shared.beginBackgroundTask(withName: "sync") { moment.end() }
    Task {
        await work()
        moment.end()
    }
}

@MainActor
private final class Moment {
    var id = UIBackgroundTaskIdentifier.invalid

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
