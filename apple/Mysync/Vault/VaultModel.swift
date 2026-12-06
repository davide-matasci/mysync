import Combine
import Foundation
import MysyncCore

/// The logins on this device: a thin wrapper around the core's replica that
/// stores what the core asks to have stored and runs the sync. The notes app
/// has the same thing in NotesModel; the web vault in app-web/src/vault/vault.js.
@MainActor
final class VaultModel: ObservableObject {
    enum Connection: Equatable {
        case ok, offline
        case problem(String)
    }

    private static let editSyncDelay = 1.5
    private static let idleSyncInterval = 20.0

    let info: SessionInfo
    private let replica: Replica
    private let session: Session
    private let store: RecordStore

    /// The account's own requests, for the account screen.
    var account: Account { Account(session: session) }

    /// Every login that is not in the bin, by name.
    @Published private(set) var logins: [Login] = []
    /// The logins in the bin, the most recently binned first.
    @Published private(set) var bin: [Login] = []
    /// Number of changes not yet confirmed by the server.
    @Published private(set) var unsent: UInt32 = 0
    @Published private(set) var syncing = false
    @Published private(set) var connection = Connection.ok
    /// Something a sync did that the user should hear about.
    @Published var notice: String?
    /// What was just done, shown briefly.
    @Published private(set) var said: String?
    private var saying: Task<Void, Never>?

    /// The server no longer knows this session: sign in again.
    var sessionEnded: () -> Void = {}

    private var again = false
    private var pending: Task<Void, Never>?
    private var ticker: Task<Void, Never>?

    init(info: SessionInfo) throws {
        self.info = info
        store = try RecordStore(server: info.server, username: info.username)
        replica = try Replica(masterKey: info.masterKey, records: try store.all())
        session = Session(info: info)
        refresh()
    }

    func login(_ id: String) -> Login? {
        replica.login(id: id)
    }

    /// The logins that fit what was typed; what fits is the core's to say.
    func find(_ text: String) -> [Login] {
        replica.findLogins(text: text)
    }

    /// Stores what was filled in: a new login without an id, otherwise that
    /// login changed. Throws what the core refuses, in words.
    func save(_ id: String?, _ typed: TypedLogin) throws -> String {
        let saved = try replica.saveLogin(id: id, typed: typed, now: now())
        stored()
        return saved
    }

    /// Deleting: the login goes to the bin and stays there.
    func trash(_ id: String) {
        change { try replica.trashLogin(id: id, now: now()) }
    }

    func restore(_ id: String) {
        change { try replica.restoreLogin(id: id, now: now()) }
    }

    /// The only thing that deletes for good.
    func emptyBin() {
        change { _ = try replica.emptyLoginBin(now: now()) }
    }

    /// Every version of a login the server has, newest first.
    func history(_ id: String) async throws -> [LoginVersion] {
        let (replica, session) = (replica, session)
        // Opening each version is work: not for the main thread.
        return try await Task.detached {
            let answer = await send(session.historyRequest(id: id))
            return try session.loginHistory(replica: replica, id: id, response: answer)
        }.value
    }

    /// Makes the login what it was in an earlier version. That is one more
    /// change: the versions in between stay in the history.
    func revert(_ id: String, to version: Login) {
        change {
            _ = try replica.saveLogin(id: id, typed: TypedLogin(
                name: version.name, username: version.username, password: version.password,
                url: version.url, totp: version.totp, notes: version.notes
            ), now: now())
        }
    }

    /// What importing a file the core has read would do, in words.
    func importSummary(_ file: LoginFile) -> ImportSummary {
        replica.loginImportSummary(file: file)
    }

    /// Brings in the file's logins that are not here yet; says how many.
    func importLogins(_ file: LoginFile) -> UInt32 {
        var count: UInt32 = 0
        change { count = try replica.importLogins(file: file, now: now()) }
        return count
    }

    /// Every login that is not in the bin, as a file other password managers
    /// read. Nothing in it is encrypted.
    func exportCsv() -> Data {
        Data(replica.exportLoginsCsv().utf8)
    }

    /// Says what just happened, for a few seconds.
    func say(_ text: String) {
        said = text
        saying?.cancel()
        saying = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { self?.said = nil }
        }
    }

    private func change(_ make: () throws -> Void) {
        do {
            try make()
        } catch {
            connection = .problem(words(error))
        }
        stored()
    }

    /// Every change goes to disk before anything else happens with it.
    private func stored() {
        do {
            try store.save(replica)
        } catch {
            connection = .problem("Changes cannot be saved on this device (\(words(error))).")
        }
        refresh()
        syncSoon(after: Self.editSyncDelay)
    }

    private func refresh() {
        logins = replica.logins()
        bin = replica.loginBin()
        unsent = replica.unsent()
    }

    // ------------------------------------------------------------------ sync

    /// Syncs now and every 20 seconds, for as long as the app is in front.
    func start() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.syncSoon(after: 0)
                try? await Task.sleep(nanoseconds: UInt64(Self.idleSyncInterval * 1e9))
            }
        }
    }

    func stop() {
        ticker?.cancel()
        pending?.cancel()
    }

    /// The app is leaving the screen. What is not on the server yet is sent
    /// once more first; it is on this device either way.
    func leave() {
        stop()
        guard unsent > 0 else { return }
        whileLeaving { [weak self] in await self?.sync() }
    }

    func syncSoon(after seconds: Double) {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            if Task.isCancelled { return }
            // On its own, so that a later syncSoon cannot cut a sync short.
            Task { await self?.sync() }
        }
    }

    private func sync() async {
        if syncing {
            again = true
            return
        }
        syncing = true
        let (replica, session, store) = (replica, session, store)
        do {
            // Sealing and opening records is work: not for the main thread.
            let outcome = try await Task.detached {
                let request = try session.syncRequest(replica: replica)
                let answer = await send(request)
                // After a failure nothing is lost: every change stays unsent.
                // What was sent is remembered, should the server have taken it.
                let outcome = Result { try session.finishSync(replica: replica, response: answer) }
                try store.save(replica)
                return try outcome.get()
            }.value
            connection = .ok
            if outcome.moreToPush { again = true }
            refresh()
            // Only what touched a login is this app's to say; the notes app says the rest.
            if outcome.conflicts.contains(where: { replica.login(id: $0.id) != nil || replica.login(id: $0.copyId) != nil }) {
                notice = "A login was changed on two devices at once. Both versions were kept; look for “Conflict copy”."
            } else if outcome.serverRolledBack {
                notice = "The server had lost recent changes; this device is sending them again."
            }
        } catch let MysyncError.Failed(status, message, unreachable, _, _) {
            if status == 401 {
                // The logins stay on this device, unsent changes included.
                syncing = false
                stop()
                sessionEnded()
                return
            }
            connection = unreachable ? .offline : .problem(message)
        } catch {
            connection = .problem(error.localizedDescription)
        }
        syncing = false
        if again {
            again = false
            syncSoon(after: 0)
        }
    }

    /// Signing out: ends the session on the server, if it can be reached, and
    /// removes this account's records from this app.
    func signOut() {
        stop()
        sessionEnded = {}
        let request = session.logoutRequest()
        Task.detached { _ = await send(request) }
        store.erase()
    }

    /// The sync in a few words, as the web app says it; nothing when all is saved.
    var status: String? {
        let changes = "\(unsent) change\(unsent == 1 ? "" : "s")"
        switch connection {
        case let .problem(text): return text
        case .offline: return "Offline — \(changes) waiting"
        case .ok: return unsent == 0 ? nil : syncing ? "Saving…" : "\(changes) to send"
        }
    }
}
