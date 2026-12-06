import MysyncCore
import SwiftUI

/// The deleted notes. They stay until the bin is emptied, which is the only
/// thing in the app that deletes for good.
struct BinView: View {
    @ObservedObject var notes: NotesModel
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(notes.bin, id: \.id) { note in
                        HStack {
                            NoteRow(note: note)
                            Spacer()
                            Button("Restore") { notes.restore(note.id) }
                                .buttonStyle(.bordered)
                        }
                    }
                } footer: {
                    Text(notes.bin.isEmpty ? "The bin is empty." : "Notes stay here until you empty the bin.")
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
