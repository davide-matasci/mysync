import MysyncCore
import SwiftUI

/// One note: its title, its tags and its text, the Markdown shown as it is.
struct NoteEditorView: View {
    @ObservedObject var notes: NotesModel
    let id: String

    // What the fields show. The replica is what counts: every keystroke is
    // written to it, and so to disk, in the same call that changes these.
    @State private var title = ""
    @State private var text = ""
    @State private var tags: [String] = []
    @State private var conflict = false
    @State private var addingTag = false
    @State private var newTag = ""
    @FocusState private var tagFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if conflict { conflictBanner }
            TextField("Title", text: Binding(get: { title }, set: { new in
                if new == title { return }
                title = new
                notes.edit(id, title: new)
            }), axis: .vertical)
            .font(.title2.bold())
            .padding(.horizontal)
            .padding(.top, 8)
            tagRow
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

    /// The note's tags, each removable, and a way to add one.
    private var tagRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tags, id: \.self) { tag in
                    Menu {
                        Button(role: .destructive) { setTags(tags.filter { $0 != tag }) } label: {
                            Label("Remove tag", systemImage: "minus.circle")
                        }
                    } label: {
                        TagChip(text: "#\(tag)")
                    }
                }
                if addingTag {
                    TextField("tag", text: $newTag)
                        .focused($tagFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .font(.footnote.weight(.medium))
                        .frame(minWidth: 70)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .overlay(Capsule().strokeBorder(Color.mysync.opacity(0.5)))
                        .onSubmit { addTag(newTag) }
                    // Tags already in use that fit what is typed so far.
                    ForEach(suggestions, id: \.self) { tag in
                        Button { addTag(tag) } label: { TagChip(text: "#\(tag)", systemImage: "plus") }
                            .buttonStyle(.plain)
                            .opacity(0.75)
                    }
                } else {
                    Button {
                        addingTag = true
                        tagFocused = true
                    } label: {
                        TagChip(text: tags.isEmpty ? "Add tag" : "Tag", systemImage: "plus")
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
        .onChange(of: tagFocused) { focused in
            if !focused { addTag(newTag) }
        }
    }

    private var suggestions: [String] {
        let typed = cleanTag(text: newTag)
        return notes.tags.map(\.tag).filter { !tags.contains($0) && (typed.isEmpty || $0.hasPrefix(typed)) }.prefix(6).map { $0 }
    }

    private var conflictBanner: some View {
        Label {
            Text("**Conflict copy.** This note was changed on two devices at once and the changes could not be combined. This is the version from this device; the other note has the other one. Copy over what you want to keep, then delete this copy.")
                .font(.footnote)
        } icon: {
            Image(systemName: "arrow.triangle.branch")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.orange)
        .background(Color.orange.opacity(0.12))
    }

    /// Adds what was typed, in the form the core gives every tag.
    private func addTag(_ typed: String) {
        let tag = cleanTag(text: typed)
        newTag = ""
        addingTag = false
        if !tag.isEmpty && !tags.contains(tag) { setTags(tags + [tag]) }
    }

    private func setTags(_ new: [String]) {
        notes.setTags(id, new)
        tags = notes.note(id)?.tags ?? new
    }

    /// Shows the note as the replica has it; after a sync that is this
    /// device's edits combined with the other device's.
    private func load() {
        guard let note = notes.note(id) else { return }
        title = note.ownTitle
        text = note.text
        tags = note.tags
        conflict = note.conflictOf != nil
    }
}
