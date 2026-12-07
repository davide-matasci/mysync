import ContactProvider
import Foundation

/// The iPhone's own address book, as far as this app has a say in it: the
/// app's Contact Provider extension (ContactsProvider/) hands the contacts
/// to the system, and this turns that on and off and says when to look again.
/// Needs iOS 18, and the app signed with the App Group the two share.
enum SystemContacts {
    /// Whether the contacts can be shown in the Contacts app on this iPhone.
    static var possible: Bool {
        if #available(iOS 18.0, *) { return SharedFolder.url != nil }
        return false
    }

    /// Why not, in words.
    static var why: String {
        if #available(iOS 18.0, *) {
            return "Showing your contacts in the iPhone’s own Contacts app needs this app to be signed with its App Group; see apple/README.md."
        }
        return "Showing your contacts in the iPhone’s own Contacts app needs iOS 18 or later."
    }

    static var isOn: Bool {
        guard possible, #available(iOS 18.0, *), let manager = try? ContactProviderManager() else { return false }
        return manager.isEnabled
    }

    /// Turning it on may make the system ask the user first.
    static func turn(on: Bool) async throws {
        guard possible, #available(iOS 18.0, *) else { return }
        let manager = try ContactProviderManager()
        if on {
            try await manager.enable()
            try await manager.signalEnumerator()
        } else {
            try await manager.disable()
        }
    }

    /// The contacts changed, or the account left: the extension is asked to
    /// look again. Nothing happens while it is turned off.
    static func changed() {
        Task.detached { await lookAgain() }
    }

    /// The same, waited for: a sync out of sight has only a moment, and
    /// what is still on its way when it ends may not arrive.
    static func lookAgain() async {
        guard possible, #available(iOS 18.0, *) else { return }
        guard let manager = try? ContactProviderManager(), manager.isEnabled else { return }
        try? await manager.signalEnumerator()
    }
}
