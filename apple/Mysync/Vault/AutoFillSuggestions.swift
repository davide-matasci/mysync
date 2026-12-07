import AuthenticationServices
import MysyncCore

/// What the keyboard suggests above a sign-in form: for each login with a
/// website, the site and the user name are handed to iOS, which shows them
/// over the keyboard on that site. Nothing else is: the password and the
/// key for one-time codes stay in the vault, and the AutoFill extension
/// (`AutoFill/`) reads them only after Face ID, when a suggestion is tapped.
///
/// iOS keeps the list itself, outside the vault's encryption, as it does
/// for every password manager; it takes it only while myvault is turned on
/// under AutoFill & Passwords in the iPhone's Settings. Signing out empties it.
@MainActor
enum AutoFillSuggestions {
    /// One line of the list: enough to tell whether it has changed.
    private struct Entry: Equatable {
        let id, site, user: String
        let password, code: Bool
    }

    /// What iOS was last given, so that it is told only of changes.
    private static var offered: [Entry]?

    /// Hands iOS the list for these logins, if it is not the one it has.
    /// `again` hands it over whatever was given before: AutoFill may have
    /// been turned on since, and iOS forgets the list while it is off.
    static func offer(_ logins: [Login], again: Bool = false) {
        let entries = logins.compactMap(entry)
        if !again, entries == offered { return }
        let store = ASCredentialIdentityStore.shared
        store.getState { state in
            // Off: iOS takes no list. The next change, or the app coming
            // to the front, asks again.
            guard state.isEnabled else { return }
            let done: (Bool, Error?) -> Void = { fine, _ in
                Task { @MainActor in offered = fine ? entries : nil }
            }
            let passwords = entries.filter(\.password).map {
                ASPasswordCredentialIdentity(serviceIdentifier: service($0), user: $0.user, recordIdentifier: $0.id)
            }
            if #available(iOS 17.0, *) {
                var all: [any ASCredentialIdentity] = passwords
                // One-time codes over the keyboard are iOS 18's.
                if #available(iOS 18.0, *) {
                    for entry in entries where entry.code {
                        all.append(ASOneTimeCodeCredentialIdentity(serviceIdentifier: service(entry), label: entry.user, recordIdentifier: entry.id))
                    }
                }
                store.replaceCredentialIdentities(all, completion: done)
            } else {
                store.replaceCredentialIdentities(with: passwords, completion: done)
            }
        }
    }

    /// Signing out: iOS suggests nothing of the account any more.
    static func clear() {
        offered = nil
        ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, _ in }
    }

    /// Only a login is suggested (not a card, an identity or a note), only
    /// for a website, and only if there is something to fill in.
    private static func entry(_ login: Login) -> Entry? {
        guard login.kind == "login", let site = login.link else { return nil }
        let (password, code) = (!login.password.isEmpty, !login.totp.isEmpty)
        guard password || code else { return nil }
        return Entry(id: login.id, site: site, user: login.username.isEmpty ? login.title : login.username, password: password, code: code)
    }

    private nonisolated static func service(_ entry: Entry) -> ASCredentialServiceIdentifier {
        ASCredentialServiceIdentifier(identifier: entry.site, type: .URL)
    }
}
