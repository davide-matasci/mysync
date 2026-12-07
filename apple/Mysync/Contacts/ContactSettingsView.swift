import MysyncCore
import SwiftUI
import UniformTypeIdentifiers

/// Bringing contacts in and out, and the way to the account.
struct ContactSettingsView: View {
    @ObservedObject var contacts: ContactsModel
    let signOut: () -> Void

    /// What was just done.
    @State private var done = ""
    /// The copy of all contacts about to be saved, while the system asks where.
    @State private var export: VcfFile?
    @State private var choosingFile = false
    /// A file that has been read, while the screen says what is in it.
    @State private var found: FoundContacts?
    @State private var importProblem: String?
    /// Whether the iPhone's own Contacts app shows the contacts.
    @State private var inSystem = false
    @State private var switching = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if !done.isEmpty {
                    Section {
                        Label(done, systemImage: "checkmark.circle.fill").foregroundStyle(Color.mysync)
                    }
                }
                Section {
                    Button { choosingFile = true } label: {
                        Label("Import contacts", systemImage: "square.and.arrow.down")
                    }
                    // On the row, not the form: the form already has the sheet that saves the export.
                    .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.vCard, .plainText]) { result in
                        if case let .success(url) = result { read(url) }
                    }
                    Button { export = VcfFile(data: contacts.exportVcf()) } label: {
                        Label("Export all contacts", systemImage: "square.and.arrow.up")
                    }
                    .disabled(contacts.contacts.isEmpty)
                } header: {
                    Text("Other address books")
                } footer: {
                    Text("To import, choose a vCard file (.vcf), as the Contacts app, Google and others export them; photos are left out. The export is a vCard file other address books read. It is not encrypted.")
                }
                Section {
                    Toggle(isOn: Binding(get: { inSystem }, set: { show($0) })) {
                        Label("Show in the Contacts app", systemImage: "person.crop.rectangle.stack")
                    }
                    .disabled(!SystemContacts.possible || switching)
                } header: {
                    Text("iPhone")
                } footer: {
                    Text(SystemContacts.possible
                        ? "Your contacts appear in the iPhone’s own Contacts app, and Phone, Messages and Mail know their names. They are decrypted on this iPhone only. There they can be read but not changed: change a contact here."
                        : SystemContacts.why)
                }
                Section {
                    NavigationLink {
                        AccountView(
                            account: contacts.account,
                            info: contacts.info,
                            warning: signOutWarning(unsent: contacts.unsent, kept: "contacts"),
                            signOut: signOut
                        )
                    } label: {
                        Label("Account", systemImage: "person.crop.circle")
                    }
                } footer: {
                    Text("Password, two-step sign-in and signing out, for all the mysync apps alike.")
                }
            }
            .onAppear { inSystem = SystemContacts.isOn }
            // The switch has a twin in the iPhone's Settings: coming back
            // from there, this one says what that one says.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                if !switching { inSystem = SystemContacts.isOn }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileExporter(
                isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
                document: export,
                contentType: .vCard,
                defaultFilename: "mycontacts-\(Date().formatted(.iso8601.year().month().day()))"
            ) { result in
                switch result {
                case .success: finished("Exported \(howManyContacts(contacts.contacts.count)). The file is not encrypted.")
                case let .failure(error) where (error as? CocoaError)?.code == .userCancelled: break
                case let .failure(error): importProblem = words(error)
                }
            }
            .alert(found?.summary.headline ?? "", isPresented: Binding(get: { found != nil }, set: { if !$0 { found = nil } }), presenting: found) { found in
                if found.summary.fresh > 0 {
                    Button(found.summary.action) {
                        finished("Imported \(howManyContacts(contacts.importContacts(found.file))).")
                    }
                }
                Button(found.summary.fresh > 0 ? "Cancel" : "OK", role: .cancel) {}
            } message: { found in
                Text(found.summary.facts.joined(separator: "\n"))
            }
            .alert("That did not work", isPresented: Binding(get: { importProblem != nil }, set: { if !$0 { importProblem = nil } })) {
                Button("OK") {}
            } message: {
                Text(importProblem ?? "")
            }
        }
    }

    /// What is in the file is the core's to say.
    private func read(_ url: URL) {
        Task {
            do {
                let file = try await Task.detached {
                    // A file from the Files app is only readable between these two calls.
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try readVcards(file: Data(contentsOf: url))
                }.value
                found = FoundContacts(file: file, summary: contacts.importSummary(file))
            } catch {
                importProblem = words(error)
            }
        }
    }

    /// Turning it on is the system's to allow: it may ask first.
    private func show(_ on: Bool) {
        switching = true
        Task {
            do {
                try await SystemContacts.turn(on: on)
            } catch {
                // The system does not always ask, and then says no by itself.
                if SystemContacts.isOn != on {
                    importProblem = on
                        ? "The iPhone did not turn this on. You can turn it on yourself: open the iPhone’s Settings, then Apps, Contacts, Providers, and switch on mycontacts."
                        : "The iPhone did not turn this off. You can turn it off yourself: open the iPhone’s Settings, then Apps, Contacts, Providers, and switch off mycontacts."
                }
            }
            inSystem = SystemContacts.isOn
            switching = false
        }
    }

    private func finished(_ text: String) {
        withAnimation { done = text }
    }
}

private struct FoundContacts {
    let file: ContactFile
    let summary: ImportSummary
}

private struct VcfFile: FileDocument {
    static let readableContentTypes = [UTType.vCard]
    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
