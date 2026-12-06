import MysyncCore
import SwiftUI

/// The deleted notes. They stay until the bin is emptied, which is the only
/// thing in the app that deletes for good.
struct BinView: View {
    @ObservedObject var notes: NotesModel
    @State private var confirming = false
    @State private var editMode = EditMode.inactive
    @State private var picked = Set<String>()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(selection: $picked) {
                Section {
                    ForEach(notes.bin, id: \.id) { note in
                        HStack {
                            NoteRow(note: note)
                            if editMode != .active {
                                Spacer()
                                Button("Restore") { notes.restore(note.id) }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                } footer: {
                    Text(notes.bin.isEmpty ? "The bin is empty." : "Notes stay here until you empty the bin.")
                }
            }
            .environment(\.editMode, $editMode)
            .safeAreaInset(edge: .bottom) {
                if editMode == .active {
                    Button {
                        let count = notes.restoreAll(Array(picked))
                        picked = []
                        editMode = .inactive
                        notes.say("\(howMany(count)) restored.")
                    } label: {
                        Label("Restore \(howMany(picked.count))", systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(picked.isEmpty)
                    .padding()
                }
            }
            .navigationTitle("Bin")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(editMode == .active ? "Cancel" : "Select") {
                        withAnimation {
                            picked = []
                            editMode = editMode == .active ? .inactive : .active
                        }
                    }
                    .disabled(notes.bin.isEmpty)
                }
                ToolbarItem(placement: .destructiveAction) {
                    Button("Empty bin", role: .destructive) { confirming = true }
                        .disabled(notes.bin.isEmpty)
                }
            }
            .confirmationDialog(question, isPresented: $confirming, titleVisibility: .visible) {
                Button("Empty bin", role: .destructive) {
                    notes.emptyBin()
                    dismiss()
                }
            } message: {
                Text("This cannot be undone.")
            }
        }
    }

    private var question: String {
        "Delete \(notes.bin.count == 1 ? "the note" : "the \(notes.bin.count) notes") in the bin for good?"
    }
}
