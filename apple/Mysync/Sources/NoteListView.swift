import MysyncCore
import SwiftUI

struct NoteListView: View {
    @ObservedObject var notes: NotesModel

    var body: some View {
        NavigationStack {
            List(notes.notes, id: \.id) { note in
                NoteRow(note: note)
            }
            .listStyle(.plain)
            .overlay {
                if notes.notes.isEmpty {
                    Text(notes.syncing ? "Fetching your notes…" : "No notes yet.")
                        .foregroundStyle(.secondary)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let status {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                }
            }
            .navigationTitle("Notes")
        }
        .task { await notes.sync() }
    }

    private var status: String? {
        switch notes.connection {
        case .offline: return "Offline"
        case let .problem(text): return text
        case .ok: return nil
        }
    }
}

private struct NoteRow: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(note.title)
                .font(.headline)
                .foregroundStyle(note.untitled ? .secondary : .primary)
                .lineLimit(1)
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
