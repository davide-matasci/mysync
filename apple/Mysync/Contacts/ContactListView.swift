import MysyncCore
import SwiftUI

/// Every contact, by name after the user's own, with a search field on top.
struct ContactListView: View {
    @ObservedObject var contacts: ContactsModel
    let signOut: () -> Void

    @State private var typed = ""
    /// The contact that is open, if one is.
    @State private var path: [String] = []
    @State private var adding = false
    @State private var showBin = false
    @State private var showSettings = false
    @Environment(\.horizontalSizeClass) private var width

    /// On a wide screen the list and the open contact are side by side.
    private var sideBySide: Bool { width == .regular }

    var body: some View {
        Group {
            if sideBySide {
                NavigationSplitView {
                    list.navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 440)
                } detail: {
                    NavigationStack {
                        if let id = path.first {
                            card(id).id(id)
                        } else {
                            EmptyState(systemImage: "person.crop.circle", title: "No contact open.", hint: "Choose a contact from the list, or add one with +.")
                        }
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack(path: $path) {
                    list.navigationDestination(for: String.self, destination: card)
                }
            }
        }
        .sheet(isPresented: $adding) {
            ContactEditView(contacts: contacts, id: nil) { path = [$0] }
        }
        .sheet(isPresented: $showBin) { ContactBinView(contacts: contacts) }
        .sheet(isPresented: $showSettings) { ContactSettingsView(contacts: contacts, signOut: signOut) }
        .alert("Sync", isPresented: Binding(get: { contacts.notice != nil }, set: { if !$0 { contacts.notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(contacts.notice ?? "")
        }
    }

    /// One open contact. Deleted, it leaves the screen.
    private func card(_ id: String) -> some View {
        ContactView(contacts: contacts, id: id) { path = [] }
    }

    /// The contacts, with the search field and what can be done with them.
    private var list: some View {
        let shown = typed.trimmingCharacters(in: .whitespaces).isEmpty ? contacts.contacts : contacts.find(typed)
        return List {
                ForEach(shown, id: \.id) { contact in
                    if sideBySide {
                        // Beside the contact the row needs no arrow; it shows which one is open.
                        Button { path = [contact.id] } label: {
                            ContactRow(contact: contact)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(path.first == contact.id ? Color.mysync.opacity(0.14) : nil)
                    } else {
                        NavigationLink(value: contact.id) { ContactRow(contact: contact) }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if contacts.contacts.isEmpty && contacts.fetching {
                    ProgressView("Fetching your contacts…")
                } else if contacts.contacts.isEmpty {
                    EmptyState(systemImage: "person.crop.circle", title: "No contacts yet.", hint: "Add one with +, or import a vCard file from another address book in Settings.")
                } else if shown.isEmpty {
                    EmptyState(systemImage: "magnifyingglass", title: "No contact matches.")
                }
            }
            .navigationTitle("Contacts")
            .searchable(text: $typed, prompt: "Search")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                        Button { showBin = true } label: { Label("Bin", systemImage: "trash") }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { adding = true } label: { Label("New contact", systemImage: "plus") }
                }
            }
            .safeAreaInset(edge: .bottom) {
                // Beside an open contact, that contact's screen already says how the sync stands.
                if !sideBySide || path.isEmpty { ContactsStatus(contacts: contacts) }
            }
            .animation(.default, value: contacts.said ?? contacts.status)
    }
}

/// A contact in a list: its name, and what tells it from another of that name.
struct ContactRow: View {
    let contact: Contact

    var body: some View {
        HStack(spacing: 12) {
            Text(String(contact.title.prefix(1)).uppercased())
                .font(.headline)
                .foregroundStyle(Color.mysync)
                .frame(width: 38, height: 38)
                .background(Color.mysync.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(contact.title).font(.headline).lineLimit(1)
                    if contact.me {
                        // The user's own card.
                        Text("Me")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.mysync, in: Capsule())
                    }
                }
                if !under.isEmpty {
                    Text(under).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if contact.conflictOf != nil {
                    Label("Conflict copy", systemImage: "arrow.triangle.branch")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var under: String {
        let typed = contact.typed
        let named = !typed.given.isEmpty || !typed.family.isEmpty
        if named && !typed.company.isEmpty { return typed.company }
        return typed.phones.first?.value ?? typed.emails.first?.value ?? ""
    }
}

/// The sync in a few words, or what was just done.
struct ContactsStatus: View {
    @ObservedObject var contacts: ContactsModel

    var body: some View {
        if let status = contacts.said ?? contacts.status {
            Label(status, systemImage: contacts.said == nil ? icon : "checkmark.circle")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var icon: String {
        switch contacts.connection {
        case .ok: return "arrow.triangle.2.circlepath"
        case .offline: return "wifi.slash"
        case .problem: return "exclamationmark.triangle"
        }
    }
}

/// The deleted contacts. They stay until the bin is emptied, which is the
/// only thing in the app that deletes for good.
struct ContactBinView: View {
    @ObservedObject var contacts: ContactsModel
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(contacts.bin, id: \.id) { contact in
                        HStack {
                            ContactRow(contact: contact)
                            Spacer()
                            Button("Restore") { contacts.restore(contact.id) }
                                .buttonStyle(.bordered)
                        }
                    }
                } footer: {
                    Text(contacts.bin.isEmpty ? "The bin is empty." : "Contacts stay here until you empty the bin.")
                }
            }
            .navigationTitle("Bin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Empty bin", role: .destructive) { confirming = true }
                        .disabled(contacts.bin.isEmpty)
                }
            }
            .confirmationDialog("Delete \(howManyContacts(contacts.bin.count)) for good?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Empty bin", role: .destructive) {
                    contacts.emptyBin()
                    dismiss()
                }
            } message: {
                Text("This cannot be undone.")
            }
        }
    }
}
