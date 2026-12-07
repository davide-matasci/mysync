import ContactProvider
import Contacts
import CryptoKit
import ExtensionFoundation
import Foundation
import MysyncCore

/// Hands the mysync contacts to the iPhone's own address book, so that the
/// Contacts app, Phone, Messages and Mail show them. The system starts this
/// extension when the contacts app says something changed, and by itself
/// overnight; it never runs in the app.
///
/// The contacts are read the way the app reads them: the encrypted records
/// from the folder both share, opened with the key from the Keychain. They
/// are decrypted here, on the phone, and nowhere else. The system's copy is
/// read-only: a contact is changed in mycontacts.
@main
final class ProviderExtension: ContactProviderExtension {
    private let contacts = ContactsEnumerator()

    required init() {}

    func configure(for domain: any ContactProviderDomain) {}

    func enumerator(for collection: ContactItem.Identifier) -> any ContactItemEnumerator {
        contacts
    }

    func invalidate() async throws {}
}

/// Every contact the app shows, as the system wants them: all of them when
/// it asks for the first time, and after that what changed since.
final class ContactsEnumerator: ContactItemEnumerator {
    func enumerateContent(in page: ContactItemPage, for observer: any ContactItemContentObserver) async {
        // Contacts that cannot be read just now are not contacts that are
        // gone: the system keeps what it has and asks again.
        guard let now = try? Provided.now() else {
            observer.didFinishEnumeratingContentWithError(ContactProviderError.cannotEnumerate)
            return
        }
        // The pages of one run are of one state: if the contacts changed
        // in between, the system starts again.
        if page != .initialPage, page.generationMarker != now.marker {
            observer.didFinishEnumeratingContentWithError(ContactProviderError.pageExpired)
            return
        }
        let size = max(observer.suggestedPageSize, 1)
        let from = min(page == .initialPage ? 0 : page.offset, now.contacts.count)
        let to = min(from + size, now.contacts.count)
        observer.didEnumerate(now.contacts[from..<to].map(item))
        if to < now.contacts.count {
            observer.didFinishEnumeratingPage(upTo: ContactItemPage(generationMarker: now.marker, offset: to))
        } else {
            now.remember()
            observer.didFinishEnumeratingContent(upTo: now.marker)
        }
    }

    func enumerateChanges(startingAt anchor: ContactItemSyncAnchor, for observer: any ContactItemChangeObserver) async {
        guard let now = try? Provided.now() else {
            observer.didFinishEnumeratingChangesWithError(ContactProviderError.cannotEnumerate)
            return
        }
        // What the system has is what was handed over last. If that is not
        // what it says it has, only handing over everything again is sure.
        guard let before = Provided.remembered(), before.marker == anchor.generationMarker else {
            observer.didFinishEnumeratingChangesWithError(ContactProviderError.changeAnchorExpired)
            return
        }
        let changed = now.contacts.filter { before.versions[$0.id] != now.versions[$0.id] }
        let gone = before.versions.keys.filter { now.versions[$0] == nil }
        if !changed.isEmpty { observer.didUpdate(changed.map(item)) }
        if !gone.isEmpty { observer.didDelete(gone.map { ContactItem.Identifier($0) }) }
        now.remember()
        observer.didFinishEnumeratingChanges(upTo: ContactItemSyncAnchor(generationMarker: now.marker, offset: 0), moreComing: false)
    }

    func invalidate() async {}

    private func item(_ contact: Contact) -> ContactItem {
        .contact(systemContact(contact), ContactItem.Identifier(contact.id))
    }
}

/// The contacts as they are now, and what tells one state of them from another.
struct Provided {
    /// By id, so that the pages of one run are in one order.
    let contacts: [Contact]
    /// For each contact, a fingerprint of what is in it.
    let versions: [String: String]
    /// A fingerprint of them all.
    let marker: Data

    /// What was handed to the system last: ids and fingerprints, nothing
    /// anybody could read a contact from.
    struct Remembered: Codable {
        var marker: Data
        var versions: [String: String]
    }

    private static var file: URL? {
        SharedFolder.url?.appendingPathComponent("provided.json")
    }

    /// Reads the contacts of the account that is signed in. Signed out,
    /// there are none: the system then removes those it had, which is what
    /// signing out means. Throws when they are there and cannot be read.
    static func now() throws -> Provided {
        guard let folder = SharedFolder.url else {
            throw ContactProviderError.cannotEnumerate
        }
        var contacts: [Contact] = []
        if let info = Keychain.load(), !info.masterKey.isEmpty {
            let store = try RecordStore(server: info.server, username: info.username, folder: folder)
            let replica = try Replica(masterKey: info.masterKey, records: try store.all())
            contacts = replica.contacts().sorted { $0.id < $1.id }
        }
        var versions: [String: String] = [:]
        var all = SHA256()
        for contact in contacts {
            let version = fingerprint(contact)
            versions[contact.id] = version
            all.update(data: Data("\(contact.id)=\(version);".utf8))
        }
        return Provided(contacts: contacts, versions: versions, marker: Data(all.finalize()))
    }

    static func remembered() -> Remembered? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Remembered.self, from: data)
    }

    func remember() {
        guard let file = Self.file, let data = try? JSONEncoder().encode(Remembered(marker: marker, versions: versions)) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// Changes whenever something the system is given changes.
    private static func fingerprint(_ contact: Contact) -> String {
        let typed = contact.typed
        var parts = [contact.title, typed.given, typed.family, typed.middle, typed.nickname, typed.company, typed.job, typed.birthday]
        for entry in typed.phones + typed.emails + typed.websites {
            parts += [entry.label, entry.value]
        }
        for address in typed.addresses {
            parts += [address.label, address.street, address.city, address.region, address.postcode, address.country]
        }
        // The lengths keep "ab" + "c" apart from "a" + "bc".
        let text = parts.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// A mysync contact as the system's address book holds one. The notes stay
/// in mysync: the system keeps a contact's note from apps without Apple's leave.
func systemContact(_ contact: Contact) -> CNMutableContact {
    let typed = contact.typed
    let made = CNMutableContact()
    made.givenName = typed.given
    made.familyName = typed.family
    made.middleName = typed.middle
    made.nickname = typed.nickname
    made.organizationName = typed.company
    made.jobTitle = typed.job
    if typed.given.isEmpty && typed.family.isEmpty && !typed.company.isEmpty {
        made.contactType = .organization
    }
    made.phoneNumbers = typed.phones.map {
        CNLabeledValue(label: systemLabel($0.label, phone: true), value: CNPhoneNumber(stringValue: $0.value))
    }
    made.emailAddresses = typed.emails.map {
        CNLabeledValue(label: systemLabel($0.label), value: $0.value as NSString)
    }
    made.urlAddresses = typed.websites.map {
        CNLabeledValue(label: systemLabel($0.label), value: $0.value as NSString)
    }
    made.postalAddresses = typed.addresses.map { address in
        let place = CNMutablePostalAddress()
        place.street = address.street
        place.city = address.city
        place.state = address.region
        place.postalCode = address.postcode
        place.country = address.country
        return CNLabeledValue(label: systemLabel(address.label), value: place as CNPostalAddress)
    }
    made.birthday = birthdayOf(typed.birthday)
    return made
}

/// The system's own name for a label it knows, so that it shows in the
/// phone's language; a label of the user's own as it is; none for none.
private func systemLabel(_ label: String, phone: Bool = false) -> String? {
    switch label {
    case "": return nil
    case "home": return CNLabelHome
    case "work": return CNLabelWork
    case "other": return CNLabelOther
    case "mobile" where phone: return CNLabelPhoneNumberMobile
    case "main" where phone: return CNLabelPhoneNumberMain
    case "home fax" where phone: return CNLabelPhoneNumberHomeFax
    case "work fax" where phone: return CNLabelPhoneNumberWorkFax
    case "fax" where phone: return CNLabelPhoneNumberOtherFax
    default: return label
    }
}

/// `1990-05-17`, or `--05-17` when the year is not known, as the core writes it.
private func birthdayOf(_ day: String) -> DateComponents? {
    let known = !day.hasPrefix("--")
    let numbers = (known ? day : String(day.dropFirst(2))).split(separator: "-").compactMap { Int($0) }
    guard numbers.count == (known ? 3 : 2) else { return nil }
    var parts = DateComponents()
    parts.calendar = Calendar(identifier: .gregorian)
    if known { parts.year = numbers[0] }
    parts.month = numbers[known ? 1 : 0]
    parts.day = numbers[known ? 2 : 1]
    return parts
}
