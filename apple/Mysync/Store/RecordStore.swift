import Foundation
import MysyncCore
import SQLite3

/// The device's own storage: the records the core hands over, already
/// encrypted, in one SQLite file per account.
final class RecordStore: @unchecked Sendable {
    private var db: OpaquePointer?
    private let file: URL
    /// One batch at a time, in the order the core drained them.
    private let lock = NSLock()
    /// Drained from the core and not yet on disk: kept if a write fails, so
    /// that the next one tries them again.
    private var waiting: [StorageChange] = []

    /// `folder` is where the file is kept when it is not this app's own
    /// Application Support: the contacts are in a folder their Contact
    /// Provider extension can read too (SharedFolder).
    init(server: String, username: String, folder shared: URL? = nil) throws {
        let own = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = shared ?? own
        let name = Self.name(server: server, username: username)
        file = folder.appendingPathComponent("\(name).sqlite")
        // Records kept before the folder was shared are moved, not left behind.
        let before = own.appendingPathComponent("\(name).sqlite")
        if shared != nil, !FileManager.default.fileExists(atPath: file.path), FileManager.default.fileExists(atPath: before.path) {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.moveItem(atPath: before.path + suffix, toPath: file.path + suffix)
            }
        }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw failure()
        }
        // A change is on disk before the call that stores it returns.
        try run("PRAGMA journal_mode = WAL")
        try run("PRAGMA synchronous = FULL")
        try run("CREATE TABLE IF NOT EXISTS records (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID")
    }

    deinit {
        sqlite3_close_v2(db)
    }

    /// What an account's file is called, without the ".sqlite".
    private static func name(server: String, username: String) -> String {
        let host = URL(string: server)?.host ?? server
        let port = URL(string: server)?.port.map { "_\($0)" } ?? ""
        return "\(username)@\(host)\(port)".replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    }

    /// Whether the account has records in `folder` yet. An extension asks
    /// before it opens them: opening makes the file, and an empty file there
    /// would keep the app from moving its own records in.
    static func exists(server: String, username: String, folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(name(server: server, username: username)).sqlite").path)
    }

    /// Everything stored so far, for `Replica(masterKey:records:)`.
    func all() throws -> [StoredRecord] {
        lock.lock()
        defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT key, value FROM records", -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        var records: [StoredRecord] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return records }
            guard step == SQLITE_ROW, let key = sqlite3_column_text(statement, 0), let value = sqlite3_column_text(statement, 1) else { throw failure() }
            records.append(StoredRecord(key: String(cString: key), value: String(cString: value)))
        }
    }

    /// Writes what the replica wants stored now, all of it or none. Call it
    /// right after every change and every sync, before anything else.
    func save(_ replica: Replica) throws {
        lock.lock()
        defer { lock.unlock() }
        waiting += try replica.drainPersist()
        if waiting.isEmpty { return }
        try run("BEGIN IMMEDIATE")
        do {
            for change in waiting {
                if let value = change.value {
                    try run("INSERT INTO records (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value", [change.key, value])
                } else {
                    try run("DELETE FROM records WHERE key = ?", [change.key])
                }
            }
            try run("COMMIT")
            waiting = []
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    /// Signing out: removes this account's notes from the device. A write
    /// that comes after fails; it does not bring the file back.
    func erase() {
        lock.lock()
        defer { lock.unlock() }
        sqlite3_close_v2(db)
        db = nil
        waiting = []
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: file.path + suffix)
        }
    }

    private func run(_ sql: String, _ values: [String] = []) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        // SQLite takes its own copy of each text.
        let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, copied) == SQLITE_OK else { throw failure() }
        }
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW { step = sqlite3_step(statement) }
        guard step == SQLITE_DONE else { throw failure() }
    }

    private func failure() -> Error {
        let message = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "no database"
        return NSError(domain: "RecordStore", code: Int(sqlite3_errcode(db)), userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// The folder an app and its extension both read: the contacts' records,
/// still encrypted, are kept there so that the Contact Provider extension
/// can hand the contacts to the iPhone's own Contacts app, and the vault's
/// so that its AutoFill extension can fill in passwords. It exists only
/// when the app is signed with the App Group in Mycontacts.entitlements or
/// Myvault.entitlements; without it the app keeps its records to itself,
/// the Contacts app shows none of them and AutoFill has nothing to fill in.
enum SharedFolder {
    static let group = "group.xyz.matasci.mysync"

    static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    /// The vault's corner of it, for the logins' records, which the vault's
    /// AutoFill extension reads. A folder of its own: the contacts app
    /// keeps its file for the same account next door, and two apps must
    /// never write one file.
    static var vault: URL? {
        guard let folder = url?.appendingPathComponent("vault", isDirectory: true) else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return folder
    }
}
