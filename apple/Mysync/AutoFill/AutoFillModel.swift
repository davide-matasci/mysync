import Foundation
import LocalAuthentication
import MysyncCore

/// What iOS asked the extension for.
enum Asked: Equatable {
    /// A login to fill in, chosen from all of them; the sites are the ones
    /// the form belongs to.
    case passwords(sites: [String])
    /// A one-time code, chosen likewise.
    case codes(sites: [String])
    /// The password of this login: its suggestion was tapped.
    case password(id: String)
    /// The one-time code of this login.
    case code(id: String)
    /// A sign-in on a site that takes a passkey, chosen from the passkeys
    /// kept for that site (`allowed`, when the site names which it takes)
    /// and from the logins: `hash` is what the site wants signed.
    case passkeys(sites: [String], site: String, hash: Data, allowed: [Data])
    /// A sign-in with this passkey: its suggestion was tapped.
    case passkey(id: String, hash: Data)
    /// A site offers to make a passkey for this account, to keep here.
    case newPasskey(site: String, user: String, handle: Data, hash: Data)
    /// Nothing: the extension was just turned on in Settings.
    case setup
}

/// What the extension tells iOS in the end.
enum Answer {
    case password(Login)
    case code(Login)
    /// What a passkey signed, and the hash it signed over.
    case signed(PasskeyAssertion, hash: Data)
    /// The passkey that was just made and stored, for this site.
    case made(PasskeyRegistration, site: String, user: String, handle: Data, hash: Data)
    case cancelled
    /// The login whose suggestion was tapped is no longer in the vault.
    case notFound
    case setUp
}

/// The vault as the extension sees it: closed until the device has said who
/// is holding it, then the logins and the passkeys, read once to be picked
/// from. The one thing it writes is a passkey a site has just made.
@MainActor
final class AutoFillModel: ObservableObject {
    enum Stage: Equatable {
        case locked, opening, open
        /// Why there is nothing to fill in, in words.
        case problem(String)
    }

    @Published var asked: Asked?
    @Published private(set) var stage = Stage.locked
    /// Every login that is not in the bin, by name. Cards, identities and
    /// notes are not for a sign-in form.
    @Published private(set) var logins: [Login] = []
    /// Every passkey that is not in the bin.
    @Published private(set) var passkeys: [Passkey] = []
    var answer: (Answer) -> Void = { _ in }

    private var replica: Replica?
    private var store: RecordStore?
    private var asking = false
    /// The device made sure who is holding it; not so where it has no
    /// passcode to ask for. A site is told which, with every passkey.
    private var verified = false
    private var made = false

    /// Asks the device who is holding it, exactly as the app's lock does:
    /// Face ID, Touch ID or the passcode. A device with no passcode has
    /// nothing to ask with, and the vault opens; for any other reason the
    /// device cannot ask, it stays closed. Neither the key nor a record is
    /// read before this has passed.
    func unlock() async {
        guard stage == .locked, !asking else { return }
        asking = true
        defer { asking = false }
        let context = LAContext()
        var reason: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &reason) {
            let passed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your logins")) ?? false
            guard passed else { return }
            verified = true
        } else if reason?.code != LAError.passcodeNotSet.rawValue {
            return
        }
        await open()
    }

    private func open() async {
        stage = .opening
        do {
            // Opening every record is work: not for the main thread.
            let opened = try await Task.detached { try Opened.read() }.value
            replica = opened.replica
            store = opened.store
            logins = opened.logins
            passkeys = opened.replica.passkeys()
        } catch let missing as Missing {
            stage = .problem(missing.words)
            return
        } catch let MysyncError.Failed(_, message, _, _, _) {
            stage = .problem("The logins on this device could not be opened (\(message)).")
            return
        } catch {
            stage = .problem("The logins on this device could not be opened (\(error.localizedDescription)).")
            return
        }
        switch asked {
        case let .password(id):
            if let login = logins.first(where: { $0.id == id }) { answer(.password(login)) } else { answer(.notFound) }
        case let .code(id):
            if let login = logins.first(where: { $0.id == id }) { answer(.code(login)) } else { answer(.notFound) }
        case let .passkey(id, hash):
            sign(id, hash)
        default:
            stage = .open
        }
    }

    /// The logins that fit what was typed; what fits is the core's to say.
    func find(_ text: String) -> [Login] {
        guard let replica, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return logins }
        return replica.findLogins(text: text).filter { $0.kind == "login" }
    }

    /// Signs in with the passkey kept in the entry `id`. What is signed, and
    /// what the site is told, is the core's to say; the key stays there.
    func sign(_ id: String, _ hash: Data) {
        guard let replica, let signed = try? replica.passkeyAssertion(id: id, clientDataHash: hash, userVerified: verified) else {
            answer(.notFound)
            return
        }
        answer(.signed(signed, hash: hash))
    }

    /// Makes the passkey the site asked for and stores it. The site is told
    /// only once it is on this device: a passkey the site knows and the
    /// vault has lost would lock its owner out. It reaches the server, and
    /// the other devices, when myvault is next opened.
    func makePasskey() {
        guard !made, case let .newPasskey(site, user, handle, hash) = asked, let replica, let store else { return }
        // One tap, one passkey.
        made = true
        do {
            let made = try replica.createPasskey(rpId: site, userName: user, userHandle: handle, userVerified: verified, now: now())
            try store.save(replica)
            answer(.made(made, site: site, user: user, handle: handle, hash: hash))
        } catch let MysyncError.Failed(_, message, _, _, _) {
            stage = .problem("The passkey could not be saved (\(message)).")
        } catch {
            stage = .problem("The passkey could not be saved (\(error.localizedDescription)).")
        }
    }
}

/// Why the extension has no logins to show.
private enum Missing: Error {
    case signedOut, notYet

    var words: String {
        switch self {
        case .signedOut: "Open myvault and sign in. Your logins can be filled in after that."
        case .notYet: "Open myvault once. Your logins can be filled in after that."
        }
    }
}

/// The logins of the account that is signed in, read from what the app keeps.
private struct Opened: @unchecked Sendable {
    let replica: Replica
    /// Where a new passkey is written; nothing else is.
    let store: RecordStore
    let logins: [Login]

    static func read() throws -> Opened {
        // Signed out, or the session ended: the key is gone with it.
        guard let info = Keychain.load(), !info.masterKey.isEmpty else { throw Missing.signedOut }
        // The app has not moved its records to the shared folder yet (it
        // does when it is next opened), or was built without the App Group.
        guard let folder = SharedFolder.vault,
              RecordStore.exists(server: info.server, username: info.username, folder: folder)
        else { throw Missing.notYet }
        let store = try RecordStore(server: info.server, username: info.username, folder: folder)
        let replica = try Replica(masterKey: info.masterKey, records: try store.all())
        return Opened(replica: replica, store: store, logins: replica.logins().filter { $0.kind == "login" })
    }
}

/// Whether a login kept for `host` belongs to the site iOS asks for: the
/// same name, or one a part of the other ("example.com" and
/// "accounts.example.com"). It only decides which logins lead the list;
/// the user still picks one, with the site's name in front of them.
func belongs(_ host: String, to sites: [String]) -> Bool {
    // A port is not part of a site's name.
    let host = host.split(separator: ":").first.map(String.init) ?? ""
    guard host.contains(".") else { return false }
    return sites.contains { site in
        site == host || site.hasSuffix("." + host) || (site.contains(".") && host.hasSuffix("." + site))
    }
}
