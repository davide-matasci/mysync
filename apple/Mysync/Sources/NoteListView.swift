import MysyncCore
import SwiftUI

struct NoteListView: View {
    @ObservedObject var notes: NotesModel
    let signOut: () -> Void
    @State private var confirmingSignOut = false
    @State private var open: [String] = []
    @State private var showBin = false

    var body: some View {
        NavigationStack(path: $open) {
            List(notes.notes, id: \.id) { note in
                NavigationLink(value: note.id) { NoteRow(note: note) }
                    .swipeActions {
                        Button("Delete", role: .destructive) { notes.trash(note.id) }
                    }
            }
            .listStyle(.plain)
            .overlay {
                if notes.notes.isEmpty {
                    Text(notes.syncing ? "Fetching your notes…" : "No notes yet.")
                        .foregroundStyle(.secondary)
                }
            }
            .safeAreaInset(edge: .bottom) { SyncStatus(notes: notes) }
            .navigationTitle("Notes")
            .navigationDestination(for: String.self) { id in
                NoteEditorView(notes: notes, id: id)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Section(notes.info.username) {
                            Button("Sign out", role: .destructive) {
                                // Nothing unsent, nothing to lose: no question.
                                if notes.unsent == 0 { signOut() } else { confirmingSignOut = true }
                            }
                        }
                    } label: {
                        Label("Account", systemImage: "person.crop.circle")
                    }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    if !notes.bin.isEmpty {
                        Button("Bin (\(notes.bin.count))") { showBin = true }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        if let id = notes.create() { open = [id] }
                    } label: {
                        Label("New note", systemImage: "square.and.pencil")
                    }
                }
            }
        }
        .sheet(isPresented: $showBin) { BinView(notes: notes) }
        .alert("Sign out?", isPresented: $confirmingSignOut) {
            Button("Sign out anyway", role: .destructive, action: signOut)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(notes.unsent) change\(notes.unsent == 1 ? "" : "s") not yet on the server will be lost if you sign out now.")
        }
        .alert("Sync", isPresented: Binding(get: { notes.notice != nil }, set: { if !$0 { notes.notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(notes.notice ?? "")
        }
    }
}

/// The sync in a few words, at the bottom of a screen; gone when all is saved.
struct SyncStatus: View {
    @ObservedObject var notes: NotesModel

    var body: some View {
        if let status = notes.status {
            Text(status)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
    }
}

struct NoteRow: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(note.title)
                .font(.headline)
                .foregroundStyle(note.untitled ? .secondary : .primary)
                .lineLimit(1)
            if note.conflictOf != nil {
                Text("Conflict copy")
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
            }
            if !note.preview.isEmpty {
                Text(note.preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if !note.tags.isEmpty {
                Text(note.tags.map { "#\($0)" }.joined(separator: " "))
                    .font(.caption)
                    .foregroundStyle(.tint)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}
