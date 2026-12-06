import MysyncCore
import SwiftUI

/// The way to the account.
struct TaskSettingsView: View {
    @ObservedObject var tasks: TasksModel
    let signOut: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        AccountView(
                            account: tasks.account,
                            info: tasks.info,
                            warning: signOutWarning(unsent: tasks.unsent, kept: "tasks"),
                            signOut: signOut
                        )
                    } label: {
                        Label("Account", systemImage: "person.crop.circle")
                    }
                } footer: {
                    Text("Password, two-step sign-in and signing out, for mynotes, myvault and mytasks alike.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// The deleted tasks. They stay until the bin is emptied, which is the only
/// thing in the app that deletes for good.
struct TaskBinView: View {
    @ObservedObject var tasks: TasksModel
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(tasks.bin, id: \.id) { task in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(task.title)
                                if !task.repeatText.isEmpty {
                                    Text(task.repeatText).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("Restore") { tasks.restore(task.id) }
                                .buttonStyle(.bordered)
                        }
                    }
                } footer: {
                    Text(tasks.bin.isEmpty ? "The bin is empty." : "Tasks stay here until you empty the bin. One whose list is gone comes back to the inbox.")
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
                        .disabled(tasks.bin.isEmpty)
                }
            }
            .confirmationDialog("Delete \(howManyTasks(tasks.bin.count)) for good?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Empty bin", role: .destructive) {
                    tasks.emptyBin()
                    dismiss()
                }
            } message: {
                Text("This cannot be undone.")
            }
        }
    }
}
