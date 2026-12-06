import MysyncCore
import SwiftUI

@main
struct MysyncApp: App {
    @StateObject private var app = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if let notes = app.notes {
                    NoteListView(notes: notes, signOut: app.signOut)
                        .transition(.opacity)
                } else {
                    SignInView(app: app)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: app.notes == nil)
            .tint(.mysync)
        }
        // Sync when the app comes to the front, and for as long as it stays there.
        .onChange(of: phase) { phase in
            if phase == .active { app.notes?.start() } else { app.notes?.stop() }
        }
    }
}

/// Which account this device is signed in to, if any.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var notes: NotesModel?
    /// Why the notes of the remembered session could not be opened.
    @Published private(set) var problem = ""
    /// The account last used here, to fill in the sign-in form.
    private(set) var server = ""
    private(set) var username = ""

    init() {
        guard let info = Keychain.load() else { return }
        (server, username) = (info.server, info.username)
        // The session ended on the server; the notes are still here.
        if info.token.isEmpty { return }
        do {
            try open(info)
        } catch {
            // Nothing is removed: signing in again opens the same notes.
            problem = "The notes on this device could not be opened (\(words(error)))."
        }
    }

    /// Remembers the session and opens the notes stored for its account.
    func signedIn(_ info: SessionInfo) throws {
        try Keychain.save(info)
        try open(info)
        problem = ""
    }

    /// Nothing of the account stays on this device, unsent changes included:
    /// the screen asks first when there are any.
    func signOut() {
        guard let notes else { return }
        (server, username) = (notes.info.server, notes.info.username)
        notes.signOut()
        Keychain.clear()
        problem = ""
        self.notes = nil
    }

    private func open(_ info: SessionInfo) throws {
        let notes = try NotesModel(info: info)
        notes.sessionEnded = { [weak self] in self?.sessionEnded(info) }
        notes.start()
        self.notes = notes
    }

    /// The server no longer knows the session. The notes stay on this device,
    /// unsent changes included, and sync again after signing in.
    private func sessionEnded(_ info: SessionInfo) {
        try? Keychain.save(SessionInfo(server: info.server, username: info.username, token: "", masterKey: ""))
        (server, username) = (info.server, info.username)
        problem = "Please sign in again."
        notes = nil
    }
}

/// An error in words fit to show; the core's own are already that.
func words(_ error: Error) -> String {
    if case let MysyncError.Failed(_, message, _, _, _) = error { return message }
    return error.localizedDescription
}
