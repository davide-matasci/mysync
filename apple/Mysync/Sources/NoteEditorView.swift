import MysyncCore
import SwiftUI

/// One note: its title and its text, the Markdown shown as it is.
struct NoteEditorView: View {
    @ObservedObject var notes: NotesModel
    let id: String

    // What the fields show. The replica is what counts: every keystroke is
    // written to it, and so to disk, in the same call that changes these.
    @State private var title = ""
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            TextField("Title", text: Binding(get: { title }, set: { new in
                if new == title { return }
                title = new
                notes.edit(id, title: new)
            }))
            .font(.title2.bold())
            .padding(.horizontal)
            .padding(.vertical, 8)
            Divider()
            MarkdownTextView(text: text) { new in
                text = new
                notes.edit(id, text: new)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { SyncStatus(notes: notes) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(role: .destructive) {
                    notes.trash(id)
                    dismiss()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .onAppear(perform: load)
        .onReceive(notes.changedBySync) { ids in
            if ids.contains(id) { load() }
        }
        .onReceive(notes.$notes) { _ in
            // Deleted, here or on another device.
            if notes.note(id)?.trashedAt != nil || notes.note(id) == nil { dismiss() }
        }
    }

    /// Shows the note as the replica has it; after a sync that is this
    /// device's edits combined with the other device's.
    private func load() {
        guard let note = notes.note(id) else { return }
        title = note.ownTitle
        text = note.text
    }
}
