import MysyncCore
import SwiftUI

struct NoteListView: View {
    @ObservedObject var notes: NotesModel
    let signOut: () -> Void
    @State private var confirmingSignOut = false
    @State private var open: [String] = []
    @State private var showBin = false
    /// Only the notes with this tag are listed.
    @State private var tagFilter: String?

    private var shown: [Note] {
        guard let tagFilter else { return notes.notes }
        return notes.notes.filter { $0.tags.contains(tagFilter) }
    }

    var body: some View {
        NavigationStack(path: $open) {
            List {
                if !notes.tags.isEmpty || !notes.bin.isEmpty {
                    filters
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                }
                ForEach(shown, id: \.id) { note in
                    NavigationLink(value: note.id) { NoteRow(note: note) }
                        .swipeActions {
                            Button(role: .destructive) { notes.trash(note.id) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }
            .listStyle(.plain)
            .animation(.default, value: shown.map(\.id))
            .overlay {
                if shown.isEmpty {
                    if notes.notes.isEmpty && notes.syncing {
                        ProgressView("Fetching your notes…")
                    } else if notes.notes.isEmpty {
                        EmptyState(systemImage: "note.text", title: "No notes yet.", hint: "Tap the pencil to write the first one.")
                    } else {
                        EmptyState(systemImage: "tag", title: "No note matches.")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { SyncStatus(notes: notes) }
            .navigationTitle(tagFilter.map { "#\($0)" } ?? "Notes")
            .navigationDestination(for: String.self) { id in
                NoteEditorView(notes: notes, id: id)
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Section(notes.info.username) {
                            Button(role: .destructive) {
                                // Nothing unsent, nothing to lose: no question.
                                if notes.unsent == 0 { signOut() } else { confirmingSignOut = true }
                            } label: {
                                Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        }
                    } label: {
                        Label("Account", systemImage: "person.crop.circle")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        // As on the web: a note made while a tag is chosen gets that tag.
                        if let id = notes.create(tags: tagFilter.map { [$0] } ?? []) { open = [id] }
                    } label: {
                        Label("New note", systemImage: "square.and.pencil")
                    }
                }
            }
        }
        .onReceive(notes.$tags) { tags in
            // The last note with the chosen tag is gone, and so is the tag.
            if let tagFilter, !tags.contains(where: { $0.tag == tagFilter }) { self.tagFilter = nil }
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

    /// All notes, each tag, and the bin, side by side.
    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { withAnimation { tagFilter = nil } } label: {
                    TagChip(text: "All notes  \(notes.notes.count)", selected: tagFilter == nil)
                }
                ForEach(notes.tags, id: \.tag) { each in
                    Button { withAnimation { tagFilter = tagFilter == each.tag ? nil : each.tag } } label: {
                        TagChip(text: "#\(each.tag)  \(each.count)", selected: tagFilter == each.tag)
                    }
                }
                if !notes.bin.isEmpty {
                    Button { showBin = true } label: {
                        TagChip(text: "Bin  \(notes.bin.count)", systemImage: "trash")
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
}

/// The sync in a few words, floating over the bottom of a screen; gone when
/// all is saved.
struct SyncStatus: View {
    @ObservedObject var notes: NotesModel

    var body: some View {
        if let status = notes.status {
            Label(status, systemImage: icon)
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
        switch notes.connection {
        case .ok: return "arrow.triangle.2.circlepath"
        case .offline: return "wifi.slash"
        case .problem: return "exclamationmark.triangle"
        }
    }
}

struct NoteRow: View {
    let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(note.title)
                    .font(.headline)
                    .foregroundStyle(note.untitled ? .secondary : .primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(when(note.updatedAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !note.preview.isEmpty {
                Text(note.preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if note.conflictOf != nil || !note.tags.isEmpty {
                HStack(spacing: 6) {
                    if note.conflictOf != nil {
                        Label("Conflict copy", systemImage: "arrow.triangle.branch")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    Text(note.tags.map { "#\($0)" }.joined(separator: "  "))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.mysync)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
