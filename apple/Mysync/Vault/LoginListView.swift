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

    var body: some View {
        let shown = typed.trimmingCharacters(in: .whitespaces).isEmpty ? vault.logins : vault.find(typed)
        NavigationStack(path: $path) {
            List {
                ForEach(shown, id: \.id) { login in
                    NavigationLink(value: login.id) { LoginRow(login: login) }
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
            .navigationDestination(for: String.self) { id in
                LoginView(vault: vault, id: id) { path = [] }
            }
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
            .safeAreaInset(edge: .bottom) { VaultStatus(vault: vault) }
            .animation(.default, value: vault.said ?? vault.status)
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
