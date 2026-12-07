import BackgroundTasks
import MysyncCore
import UIKit

/// Syncing while the app is out of sight: iOS's background refresh wakes
/// the app now and then for a moment, and the app syncs once in it. How
/// often is the system's to say (it follows how much the app is used, the
/// battery and the network), and never while Background App Refresh is
/// turned off for the app in the iPhone's Settings. Each app's scene names
/// the task (`.backgroundTask(.appRefresh(BackgroundSync.id))`), and
/// Info.plist permits it.
enum BackgroundSync {
    /// The app's own: "xyz.matasci.mynotes.refresh" for the notes.
    static let id = (Bundle.main.bundleIdentifier ?? "xyz.matasci.mynotes") + ".refresh"

    /// Not sooner than this after the app left the screen or last synced
    /// out of sight; the system usually waits longer.
    private static let pause = 15.0 * 60

    /// Asks for the next moment. Asking again replaces what was asked
    /// before. Refused where there is no background refresh (a simulator,
    /// or the user turned it off): then the app syncs when opened, as before.
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: id)
        request.earliestBeginDate = Date(timeIntervalSinceNow: pause)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Signing out: there is nothing left to sync.
    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
    }

    /// The moment iOS gave: syncs what the app has open and asks for the
    /// next one. Not when the app is in front, which syncs by itself, and
    /// not when another app has signed out or signed in anew since: that is
    /// settled when this app is next opened, and no moment is asked for
    /// until then.
    @MainActor
    static func run(_ model: SyncedModel?) async {
        guard let model, UIApplication.shared.applicationState != .active,
              let kept = Keychain.load(),
              kept.token == model.info.token, kept.username == model.info.username, kept.server == model.info.server
        else { return }
        schedule()
        await model.syncInBackground()
    }
}
