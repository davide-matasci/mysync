import Combine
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

    private static let editSyncDelay = 1.5
    private static let idleSyncInterval = 20.0

    let info: SessionInfo
    private let replica: Replica
    private let session: Session
    private let store: RecordStore

    /// Every note that is not in the bin, the most recently changed first.
    @Published private(set) var notes: [Note] = []
    /// The notes in the bin, the most recently binned first.
    @Published private(set) var bin: [Note] = []
    /// Every tag in use, with how many notes carry it.
    @Published private(set) var tags: [TagCount] = []
    /// The saved searches, each with how many notes it finds.
    @Published private(set) var views: [SavedView] = []
    /// The account's settings, the same on every device.
    @Published private(set) var settings = MysyncCore.Settings(typingAssistance: true)
    /// Number of changes not yet confirmed by the server.
    @Published private(set) var unsent: UInt32 = 0
    @Published private(set) var syncing = false
    @Published private(set) var connection = Connection.ok
    /// Something a sync did that the user should hear about.
    @Published var notice: String?
    /// What was just done, shown briefly.
    @Published private(set) var said: String?
    private var saying: Task<Void, Never>?

    /// The ids of the notes a sync brought a newer version of.
    let changedBySync = PassthroughSubject<[String], Never>()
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

    func note(_ id: String) -> Note? {
        replica.note(id: id)
    }

    /// A new, empty note; gives back its id.
    func create(title: String = "", tags: [String] = []) -> String? {
        var id: String?
        change { id = try replica.createNote(title: title, text: "", tags: tags, now: now()) }
        return id
    }

    /// Every version of a note the server has, newest first.
    func history(_ id: String) async throws -> [NoteVersion] {
        let (replica, session) = (replica, session)
        // Opening each version is work: not for the main thread.
        return try await Task.detached {
            let answer = await send(session.historyRequest(id: id))
            return try session.history(replica: replica, id: id, response: answer)
        }.value
    }

    /// Makes the note what it was in an earlier version. That is one more
    /// change: the versions in between stay in the history.
    func restore(_ id: String, to version: Note) {
        change { _ = try replica.editNote(id: id, title: version.ownTitle, text: version.text, tags: version.tags, now: now()) }
    }

    /// The notes whose text links to this one.
    func linkingTo(_ id: String) -> [Note] {
        replica.linkingTo(id: id)
    }

    /// Changes a note's title or its text; what is left out stays as it is.
    func edit(_ id: String, title: String? = nil, text: String? = nil) {
        change { _ = try replica.editNote(id: id, title: title, text: text, tags: nil, now: now()) }
    }

    func setTags(_ id: String, _ tags: [String]) {
        change { _ = try replica.editNote(id: id, title: nil, text: nil, tags: tags, now: now()) }
    }

    /// Several notes at once; each gives back how many it changed.
    func trashAll(_ ids: [String]) -> UInt32 {
        var count: UInt32 = 0
        change { count = try replica.trashAll(ids: ids, now: now()) }
        return count
    }

    func restoreAll(_ ids: [String]) -> UInt32 {
        var count: UInt32 = 0
        change { count = try replica.restoreAll(ids: ids, now: now()) }
        return count
    }

    /// Adds a tag to the notes, or takes it off them.
    func tagAll(_ ids: [String], tag: String, add: Bool) -> UInt32 {
        var count: UInt32 = 0
        change { count = try replica.tagAll(ids: ids, tag: tag, add: add, now: now()) }
        return count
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

    /// The ids of the notes a search finds; what matches is the core's to say.
    func matching(_ queryJson: String) -> Set<String> {
        Set((try? replica.matching(queryJson: queryJson)) ?? [])
    }

    /// Keeps a search under a name; `id` is the view it replaces, if any.
    func saveView(_ id: String?, name: String, queryJson: String) -> String? {
        var saved: String?
        change { saved = try replica.saveView(id: id, name: name, queryJson: queryJson, now: now()) }
        return saved
    }

    func deleteView(_ id: String) {
        change { try replica.deleteView(id: id, now: now()) }
    }

    /// Deleting: the note goes to the bin and stays there.
    func trash(_ id: String) {
        change { try replica.trash(id: id, now: now()) }
    }

    func restore(_ id: String) {
        change { try replica.restore(id: id, now: now()) }
    }

    /// The only thing that deletes for good.
    func emptyBin() {
        change { _ = try replica.emptyBin(now: now()) }
    }

    /// Every change goes to disk before anything else happens with it.
    private func change(_ make: () throws -> Void) {
        do {
            try make()
            try store.save(replica)
        } catch {
            connection = .problem("Changes cannot be saved on this device (\(words(error))).")
        }
        refresh()
        syncSoon(after: Self.editSyncDelay)
    }

    private func refresh() {
        notes = replica.notes()
        bin = replica.bin()
        tags = replica.tags()
        views = replica.views().filter { $0.queryJson != nil }
        unsent = replica.unsent()
        settings = replica.settings()
    }

    /// What importing a backup the core has read would do, in words.
    func importSummary(_ backup: Backup) -> ImportSummary {
        replica.importSummary(backup: backup)
    }

    /// Brings in the backup's notes that are not here yet; says how many.
    func importNotes(_ backup: Backup) -> UInt32 {
        var count: UInt32 = 0
        change { count = try replica.importNotes(backup: backup) }
        return count
    }

    /// Every note that is not in the bin as a zip of Markdown files; the
    /// core says what is in it. Nothing in it is encrypted.
    func exportZip() -> Data {
        replica.exportZip()
    }

    func setTypingAssistance(_ on: Bool) {
        change { try replica.setTypingAssistance(on: on, now: now()) }
    }

    // --------------------------------------------------------------- account

    /// Sets a new password. The notes' key stays; it is wrapped with the new
    /// password, so this session and the notes on this device stay as they are.
    func changePassword(current: String, new: String) async throws {
        let session = session
        // Stretching two passwords takes a few seconds: not on the main thread.
        try await Task.detached {
            let params = await send(session.passwordParamsRequest())
            try check(response: await send(try session.passwordRequest(current: current, new: new, params: params)))
        }.value
    }

    /// Whether two-step sign-in is on for the account.
    func twoStepOn() async throws -> Bool {
        try session.twoStepOn(response: await send(session.accountRequest()))
    }

    /// Starts turning two-step sign-in on: the key for the authenticator app.
    func twoStepSetup() async throws -> TwoStepSetup {
        try session.twoStepSetup(response: await send(try session.twoStepSetupRequest()))
    }

    /// Turns two-step sign-in on or off; either takes a code from the app.
    func setTwoStep(_ on: Bool, code: String) async throws {
        let request = on ? try session.twoStepEnableRequest(code: code) : try session.twoStepDisableRequest(code: code)
        try check(response: await send(request))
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
            // Sealing and opening notes is work: not for the main thread.
            let outcome = try await Task.detached {
                let request = try session.syncRequest(replica: replica)
                let answer = await send(request)
                // After a failure nothing is lost: every change stays unsent.
                let outcome = try session.finishSync(replica: replica, response: answer)
                try store.save(replica)
                return outcome
            }.value
            connection = .ok
            if outcome.moreToPush { again = true }
            refresh()
            if !outcome.changed.isEmpty { changedBySync.send(outcome.changed) }
            if !outcome.conflicts.isEmpty {
                notice = "A note was changed on two devices at once. Both versions were kept; look for “Conflict copy”."
            } else if !outcome.unreadable.isEmpty {
                notice = "Some notes on the server could not be read with this account’s key."
            } else if outcome.serverRolledBack {
                notice = "The server had lost recent changes; this device is sending them again."
            }
        } catch let MysyncError.Failed(status, message, unreachable, _, _) {
            if status == 401 {
                // The notes stay on this device, unsent changes included.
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
    /// removes this account's notes from the device.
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
