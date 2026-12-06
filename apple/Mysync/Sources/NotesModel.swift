import Foundation
import MysyncCore

/// The notes on this device: a thin wrapper around the core's replica that
/// stores what the core asks to have stored and runs the sync. The web app's
/// counterpart is app-web/src/notes.js.
@MainActor
final class NotesModel: ObservableObject {
    enum Connection: Equatable {
        case ok, offline
        case problem(String)
    }

    let info: SessionInfo
    private let replica: Replica
    private let session: Session
    private let store: RecordStore

    /// Every note that is not in the bin, the most recently changed first.
    @Published private(set) var notes: [Note] = []
    @Published private(set) var syncing = false
    @Published private(set) var connection = Connection.ok

    init(info: SessionInfo) throws {
        self.info = info
        store = try RecordStore(server: info.server, username: info.username)
        replica = try Replica(masterKey: info.masterKey, records: try store.all())
        session = Session(info: info)
        notes = replica.notes()
    }

    func sync() async {
        if syncing { return }
        syncing = true
        defer { syncing = false }
        let (replica, session, store) = (replica, session, store)
        do {
            // Sealing and opening notes is work: not for the main thread.
            try await Task.detached {
                var more = true
                while more {
                    let request = try session.syncRequest(replica: replica)
                    let answer = await send(request)
                    // After a failure nothing is lost: every change stays unsent.
                    let outcome = try session.finishSync(replica: replica, response: answer)
                    try store.save(replica)
                    more = outcome.moreToPush
                }
            }.value
            connection = .ok
        } catch let MysyncError.Failed(_, message, unreachable, _, _) {
            connection = unreachable ? .offline : .problem(message)
        } catch {
            connection = .problem(error.localizedDescription)
        }
        notes = replica.notes()
    }
}
