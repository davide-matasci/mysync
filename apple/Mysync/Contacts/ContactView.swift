import MysyncCore
import SwiftUI

/// One contact: what is in it, a number ready to call and each part ready to copy.
struct ContactView: View {
    @ObservedObject var contacts: ContactsModel
    let id: String
    /// Takes this contact off the screen: it was deleted, here or elsewhere.
    let close: () -> Void

    @State private var editing = false
    @State private var showingHistory = false

    var body: some View {
        // Read at every change, so that a sync shows at once.
        let contact = contacts.contacts.first { $0.id == id }
        List {
            if let contact {
                if contact.conflictOf != nil {
                    Section {
                        Label {
                            Text("**Conflict copy.** This contact was changed on two devices at once. This is the version from this device; the other contact has the other one. Keep the right one and delete the other.")
                                .font(.footnote)
                        } icon: {
                            Image(systemName: "arrow.triangle.branch")
                        }
                        .foregroundStyle(.orange)
                        .listRowBackground(Color.orange.opacity(0.12))
                    }
                }
                ContactFields(typed: contact.typed, title: contact.title) { what, value in
                    copy(value)
                    contacts.say("\(what) copied.")
                }
                Section {
                } footer: {
                    Text("\(contact.me ? "This is your own card. " : "")Changed \(Date(timeIntervalSince1970: Double(contact.updatedAt) / 1000).formatted(date: .abbreviated, time: .shortened))")
                }
            }
        }
        .buttonStyle(.borderless)
        .navigationTitle(contact?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { ContactsStatus(contacts: contacts) }
        .animation(.default, value: contacts.said ?? contacts.status)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Edit") { editing = true }
                Menu {
                    Button { showingHistory = true } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                    if let contact {
                        // One contact can be the user's own card: it leads the list.
                        Button {
                            contacts.setMine(id, !contact.me)
                            contacts.say(contact.me ? "No longer your card." : "This is your card now.")
                        } label: {
                            Label(contact.me ? "This is not me" : "This is me", systemImage: contact.me ? "person.crop.circle.badge.minus" : "person.crop.circle.badge.checkmark")
                        }
                    }
                    Button(role: .destructive) {
                        contacts.trash(id)
                        contacts.say("Moved to the bin.")
                        close()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $editing) {
            ContactEditView(contacts: contacts, id: id) { _ in }
        }
        .sheet(isPresented: $showingHistory) {
            ContactHistoryView(contacts: contacts, id: id)
        }
        .onChange(of: contact == nil) { gone in
            // Deleted on another device.
            if gone { close() }
        }
    }
}

/// What is filled in for a contact, to read: the open contact, or a version
/// from its history. `copied` is given what was copied and its value; with
/// none there is nothing to tap.
struct ContactFields: View {
    let typed: TypedContact
    let title: String
    var copied: ((String, String) -> Void)?

    var body: some View {
        if !work.isEmpty || !typed.nickname.isEmpty {
            Section {
                if !work.isEmpty { ContactField(label: "Work", value: work) }
                if !typed.nickname.isEmpty { ContactField(label: "Nickname", value: typed.nickname) }
            }
        }
        if !typed.phones.isEmpty {
            Section {
                ForEach(Array(typed.phones.enumerated()), id: \.offset) { _, phone in
                    ContactField(
                        label: phone.label.isEmpty ? "Phone" : phone.label,
                        value: phone.value,
                        link: copied == nil ? nil : URL(string: "tel:\(phone.value.filter { $0.isNumber || "+*#".contains($0) })"),
                        linkImage: "phone",
                        copy: copying("Number", phone.value)
                    )
                }
            }
        }
        if !typed.emails.isEmpty {
            Section {
                ForEach(Array(typed.emails.enumerated()), id: \.offset) { _, email in
                    ContactField(
                        label: email.label.isEmpty ? "Email" : "\(email.label) email",
                        value: email.value,
                        link: copied == nil ? nil : URL(string: "mailto:\(email.value)"),
                        linkImage: "envelope",
                        copy: copying("Email address", email.value)
                    )
                }
            }
        }
        if !typed.addresses.isEmpty {
            Section {
                ForEach(Array(typed.addresses.enumerated()), id: \.offset) { _, address in
                    ContactField(
                        label: address.label.isEmpty ? "Address" : "\(address.label) address",
                        value: addressLines(address),
                        copy: copying("Address", addressLines(address))
                    )
                }
            }
        }
        if !typed.websites.isEmpty {
            Section {
                ForEach(Array(typed.websites.enumerated()), id: \.offset) { _, website in
                    ContactField(
                        label: website.label.isEmpty ? "Website" : "\(website.label) website",
                        value: website.value,
                        link: copied == nil ? nil : webLink(website.value),
                        linkImage: "safari",
                        copy: copying("Website", website.value)
                    )
                }
            }
        }
        if !typed.birthday.isEmpty {
            Section {
                ContactField(label: "Birthday", value: birthdayText(typed.birthday))
            }
        }
        if !typed.notes.isEmpty {
            Section("Notes") {
                Text(typed.notes).textSelection(.enabled)
            }
        }
    }

    private func copying(_ what: String, _ value: String) -> (() -> Void)? {
        guard let copied else { return nil }
        return { copied(what, value) }
    }

    /// The job and the company, unless the company is what the contact is called.
    private var work: String {
        [typed.job, typed.company == title ? "" : typed.company].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Only web addresses are opened; one typed without a scheme is taken as https.
    private func webLink(_ url: String) -> URL? {
        let lower = url.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") { return URL(string: url) }
        if url.contains(":") || url.contains(" ") { return nil }
        return URL(string: "https://\(url)")
    }
}

/// One part of a contact: what it is, its value, and what can be done with it.
struct ContactField: View {
    let label: String
    let value: String
    var link: URL?
    var linkImage = ""
    var copy: (() -> Void)?

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).textSelection(.enabled)
            }
            Spacer(minLength: 4)
            if let link {
                Link(destination: link) { Image(systemName: linkImage) }
                    .accessibilityLabel("Open \(label.lowercased())")
            }
            if let copy {
                Button(action: copy) { Image(systemName: "doc.on.doc") }
                    .accessibilityLabel("Copy \(label.lowercased())")
            }
        }
        .padding(.vertical, 2)
    }
}

/// Every version of a contact the server has, newest first; any of them can
/// be looked at and brought back.
struct ContactHistoryView: View {
    @ObservedObject var contacts: ContactsModel
    let id: String

    @State private var versions: [ContactVersion]?
    @State private var problem = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let versions, versions.isEmpty {
                    EmptyState(systemImage: "clock", title: "No history yet.", hint: "This contact has not reached the server yet.")
                } else if let versions {
                    List(versions, id: \.rev) { version in
                        NavigationLink {
                            ContactVersionView(version: version) { typed in
                                contacts.revert(id, to: typed)
                                contacts.say("Version restored.")
                                dismiss()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(stamp(version.at))
                                Text(version.what).font(.footnote).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } else if problem.isEmpty {
                    ProgressView("Loading…")
                } else {
                    EmptyState(systemImage: "wifi.slash", title: "The history could not be loaded.", hint: problem)
                }
            }
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            do {
                versions = try await contacts.history(id)
            } catch {
                problem = words(error)
            }
        }
    }
}

private func stamp(_ milliseconds: Int64) -> String {
    Date(timeIntervalSince1970: Double(milliseconds) / 1000).formatted(date: .abbreviated, time: .shortened)
}

/// One version: what the contact was then.
private struct ContactVersionView: View {
    let version: ContactVersion
    let restore: (TypedContact) -> Void

    var body: some View {
        List {
            if let contact = version.contact {
                Section {
                    ContactField(label: "Name", value: contact.title)
                }
                ContactFields(typed: contact.typed, title: contact.title)
            } else {
                Text(version.deleted ? "The contact was deleted here." : "This version cannot be read.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(stamp(version.at))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if let contact = version.contact {
                Button { restore(contact.typed) } label: {
                    Label("Restore this version", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .padding()
            }
        }
    }
}
