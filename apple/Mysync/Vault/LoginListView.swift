import MysyncCore
import SwiftUI

/// Every login, by name, with a search field on top.
struct LoginListView: View {
    @ObservedObject var vault: VaultModel
    let lock: () -> Void
    let signOut: () -> Void

    @State private var typed = ""
    /// The login that is open, if one is.
    @State private var path: [String] = []
    @State private var adding = false
    @State private var showBin = false
    @State private var showSettings = false
    /// The report that is open, if one is.
    @State private var shownReport: ShownReport?
    /// The one type the list is narrowed to, if it is: a login's `kind`.
    @State private var kindShown: String?
    @Environment(\.horizontalSizeClass) private var width

    /// On a wide screen the list and the open login are side by side.
    private var sideBySide: Bool { width == .regular }

    var body: some View {
        Group {
            if sideBySide {
                NavigationSplitView {
                    list.navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 440)
                } detail: {
                    NavigationStack {
                        if let id = path.first {
                            opened(id).id(id)
                        } else {
                            EmptyState(systemImage: "key", title: "No login open.", hint: "Choose a login from the list, or add one with +.")
                        }
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack(path: $path) {
                    list.navigationDestination(for: String.self, destination: opened)
                }
            }
        }
        .sheet(isPresented: $adding) {
            LoginEditView(vault: vault, id: nil) { id in
                path = [id]
                // What was added is in the list: one of another type than the list shows ends the narrowing.
                if let kind = kindShown, vault.login(id)?.kind != kind { kindShown = nil }
            }
        }
        .sheet(isPresented: $showBin) { VaultBinView(vault: vault) }
        .sheet(item: $shownReport) { VaultReportsView(vault: vault, start: $0.id) }
        .sheet(isPresented: $showSettings) { VaultSettingsView(vault: vault, signOut: signOut) }
        .alert("Sync", isPresented: Binding(get: { vault.notice != nil }, set: { if !$0 { vault.notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(vault.notice ?? "")
        }
    }

    /// One open login. Deleted, it leaves the screen.
    private func opened(_ id: String) -> some View {
        LoginView(vault: vault, id: id) { path = [] }
    }

    /// The logins, with the search field, the reports and what can be done with them.
    private var list: some View {
        let searching = !typed.trimmingCharacters(in: .whitespaces).isEmpty
        let found = searching ? vault.find(typed) : vault.logins
        // How many there are of each type: of everything, whatever is searched for.
        let counts = Dictionary(grouping: vault.logins, by: \.kind).mapValues(\.count)
        // Only the types there is something of; with one type alone there is nothing to choose.
        let present = ItemType.all.filter { counts[$0.kind] != nil }
        // A type whose last item went no longer narrows anything.
        let kind = kindShown.flatMap { counts[$0] == nil ? nil : $0 }
        let shown = kind.map { kind in found.filter { $0.kind == kind } } ?? found
        return List {
                // Over the list, as in the web vault's sidebar: each type narrows the list to its own.
                if present.count > 1 {
                    Section {
                        TypeRow(name: "All items", systemImage: "square.grid.2x2", count: vault.logins.count, chosen: kind == nil) { kindShown = nil }
                        ForEach(present, id: \.kind) { type in
                            TypeRow(name: type.name, systemImage: type.systemImage, count: counts[type.kind] ?? 0, chosen: kind == type.kind) { kindShown = type.kind }
                        }
                    } header: {
                        Text("Types")
                    }
                }
                Section {
                ForEach(shown, id: \.id) { login in
                    if sideBySide {
                        // Beside the login the row needs no arrow; it shows which one is open.
                        Button { path = [login.id] } label: {
                            LoginRow(login: login)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(path.first == login.id ? Color.mysync.opacity(0.14) : nil)
                    } else {
                        NavigationLink(value: login.id) { LoginRow(login: login) }
                    }
                }
                // With the types above it the list is never bare: said here, not over them.
                if shown.isEmpty && present.count > 1 {
                    Text("Nothing matches.").foregroundStyle(.secondary)
                }
                } header: {
                    if present.count > 1 { Text(ItemType.all.first { $0.kind == kind }?.name ?? "All items") }
                }
                // Under the logins, as in the web vault's sidebar; not in the way of a search.
                if !searching && !vault.logins.isEmpty {
                    Section {
                        ForEach(vault.reports, id: \.id) { report in
                            Button { shownReport = ShownReport(id: report.id) } label: { ReportRow(report: report) }
                                .tint(.primary)
                        }
                    } header: {
                        Text("Reports")
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if vault.logins.isEmpty && vault.fetching {
                    ProgressView("Fetching your logins…")
                } else if vault.logins.isEmpty {
                    EmptyState(systemImage: "key", title: "No logins yet.", hint: "Add one with +, or import them from another password manager in Settings.")
                } else if shown.isEmpty && present.count < 2 {
                    EmptyState(systemImage: "magnifyingglass", title: "No login matches.")
                }
            }
            .navigationTitle("Logins")
            .searchable(text: $typed, prompt: "Search")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                        Button { showBin = true } label: { Label("Bin", systemImage: "trash") }
                        Button(action: lock) { Label("Lock", systemImage: "lock") }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { adding = true } label: { Label("New login", systemImage: "plus") }
                }
            }
            .safeAreaInset(edge: .bottom) {
                // Beside an open login, that login's screen already says how the sync stands.
                if !sideBySide || path.isEmpty { VaultStatus(vault: vault) }
            }
            .animation(.default, value: vault.said ?? vault.status)
    }
}

/// A type of item, as the list of types calls it. Which types there are is
/// the core's (core/src/vault.rs); the web vault names them the same.
private struct ItemType {
    let kind: String
    let name: String
    let systemImage: String

    static let all = [
        ItemType(kind: "login", name: "Logins", systemImage: "key"),
        ItemType(kind: "card", name: "Cards", systemImage: "creditcard"),
        ItemType(kind: "identity", name: "Identities", systemImage: "person.text.rectangle"),
        ItemType(kind: "note", name: "Notes", systemImage: "note.text"),
        ItemType(kind: "ssh", name: "SSH keys", systemImage: "terminal"),
        ItemType(kind: "passkey", name: "Passkeys", systemImage: "person.badge.key"),
    ]
}

/// One type in the list of types: its name, how many there are, and whether the list shows only these.
private struct TypeRow: View {
    let name: String
    let systemImage: String
    let count: Int
    let chosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack {
                Label(name, systemImage: systemImage)
                Spacer()
                Text(String(count)).foregroundStyle(.secondary).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(chosen ? Color.mysync.opacity(0.14) : nil)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct ShownReport: Identifiable {
    let id: String
}

/// A login in a list: its name, and whose it is.
struct LoginRow: View {
    let login: Login

    var body: some View {
        HStack(spacing: 12) {
            Group {
                // A login by its first letter; the rest by what they are.
                switch login.kind {
                case "card": Image(systemName: "creditcard")
                case "identity": Image(systemName: "person.text.rectangle")
                case "note": Image(systemName: "note.text")
                case "passkey": Image(systemName: "person.badge.key")
                case "ssh": Image(systemName: "terminal")
                default: Text(String(login.title.prefix(1)).uppercased())
                }
            }
            .font(.headline)
            .foregroundStyle(Color.mysync)
            .frame(width: 38, height: 38)
            .background(Color.mysync.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                Text(login.title)
                    .font(.headline)
                    .foregroundStyle(login.name.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                // Whose login it is, which card: the core's to say.
                if !login.subtitle.isEmpty {
                    Text(login.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                if login.conflictOf != nil {
                    Label("Conflict copy", systemImage: "arrow.triangle.branch")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// The sync in a few words, or what was just done.
struct VaultStatus: View {
    @ObservedObject var vault: VaultModel

    var body: some View {
        if let status = vault.said ?? vault.status {
            Label(status, systemImage: vault.said == nil ? icon : "checkmark.circle")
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
        switch vault.connection {
        case .ok: return "arrow.triangle.2.circlepath"
        case .offline: return "wifi.slash"
        case .problem: return "exclamationmark.triangle"
        }
    }
}

/// The deleted logins. They stay until the bin is emptied, which is the only
/// thing in the app that deletes for good.
struct VaultBinView: View {
    @ObservedObject var vault: VaultModel
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(vault.bin, id: \.id) { login in
                        HStack {
                            LoginRow(login: login)
                            Spacer()
                            Button("Restore") { vault.restore(login.id) }
                                .buttonStyle(.bordered)
                        }
                    }
                } footer: {
                    Text(vault.bin.isEmpty ? "The bin is empty." : "Logins stay here until you empty the bin.")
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
                        .disabled(vault.bin.isEmpty)
                }
            }
            .confirmationDialog(question, isPresented: $confirming, titleVisibility: .visible) {
                Button("Empty bin", role: .destructive) {
                    vault.emptyBin()
                    dismiss()
                }
            } message: {
                Text("This cannot be undone.")
            }
        }
    }

    private var question: String {
        "Delete \(vault.bin.count == 1 ? "the login" : "the \(vault.bin.count) logins") in the bin for good?"
    }
}
