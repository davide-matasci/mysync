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
            LoginEditView(vault: vault, id: nil) { path = [$0] }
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
        let shown = typed.trimmingCharacters(in: .whitespaces).isEmpty ? vault.logins : vault.find(typed)
        return List {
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
                // Under the logins, as in the web vault's sidebar; not in the way of a search.
                if shown.count == vault.logins.count && !vault.logins.isEmpty {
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
                } else if shown.isEmpty {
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
