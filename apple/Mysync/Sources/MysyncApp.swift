import MysyncCore
import SwiftUI

@main
struct MysyncApp: App {
    @StateObject private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            if let notes = app.notes {
                NoteListView(notes: notes)
            } else {
                SignInView(app: app)
            }
        }
    }
}

/// Which account this device is signed in to, if any.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var notes: NotesModel?
    /// Why the notes of the remembered session could not be opened.
    @Published private(set) var problem = ""

    init() {
        guard let info = Keychain.load() else { return }
        do {
            notes = try NotesModel(info: info)
        } catch {
            // Nothing is removed: signing in again opens the same notes.
            problem = "The notes on this device could not be opened (\(words(error)))."
        }
    }

    /// Remembers the session and opens the notes stored for its account.
    func signedIn(_ info: SessionInfo) throws {
        try Keychain.save(info)
        notes = try NotesModel(info: info)
        problem = ""
    }
}

/// An error in words fit to show; the core's own are already that.
func words(_ error: Error) -> String {
    if case let MysyncError.Failed(_, message, _, _, _) = error { return message }
    return error.localizedDescription
}
