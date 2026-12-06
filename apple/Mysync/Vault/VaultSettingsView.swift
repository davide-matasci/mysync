import MysyncCore
import SwiftUI
import UniformTypeIdentifiers

/// Bringing logins in and out, and signing out.
struct VaultSettingsView: View {
    @ObservedObject var vault: VaultModel
    let signOut: () -> Void

    /// What was just done.
    @State private var done = ""
    @State private var confirmingSignOut = false
    @State private var confirmingExport = false
    /// The copy of all logins about to be saved, while the system asks where.
    @State private var export: CsvFile?
    @State private var choosingFile = false
    /// A file that has been read, while the screen says what is in it.
    @State private var found: FoundLogins?
    @State private var importProblem: String?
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
                        Label("Import logins", systemImage: "square.and.arrow.down")
                    }
                    // On the row, not the form: the form already has the sheet that saves the export.
                    .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json, .commaSeparatedText, .plainText]) { result in
                        if case let .success(url) = result { read(url) }
                    }
                    Button { confirmingExport = true } label: {
                        Label("Export all logins", systemImage: "square.and.arrow.up")
                    }
                    .disabled(vault.logins.isEmpty)
                } header: {
                    Text("Other password managers")
                } footer: {
                    Text("To import, choose the unencrypted .json or .csv export of Bitwarden, or the .csv export of 1Password, Chrome, Firefox or Safari; delete that file afterwards. The export is a .csv file other password managers read.")
                }
                Section {
                } footer: {
                    Text("The vault locks when the app has been out of sight for a minute, and opens with Face ID, Touch ID or this device’s passcode. A device without a passcode cannot lock it.\n\nThe password and two-step sign-in are the account’s: change them in the mysync notes app or on the web.")
                }
                Section {
                    Button { confirmingSignOut = true } label: {
                        Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right").foregroundStyle(.red)
                    }
                } footer: {
                    Text("Signed in as \(vault.info.username) on \(URL(string: vault.info.server)?.host ?? vault.info.server)")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Sign out?", isPresented: $confirmingSignOut) {
                Button("Sign out", role: .destructive, action: signOut)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(signOutWarning(unsent: vault.unsent))
            }
            .alert("Export without encryption?", isPresented: $confirmingExport) {
                Button("Export") { export = CsvFile(data: vault.exportCsv()) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Anyone who gets the file can read every password in it. Keep it somewhere safe, and delete it when you no longer need it.")
            }
            .fileExporter(
                isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
                document: export,
                contentType: .commaSeparatedText,
                defaultFilename: "myvault-logins-\(Date().formatted(.iso8601.year().month().day()))"
            ) { result in
                switch result {
                case .success: finished("Exported \(count(vault.logins.count)). The file is not encrypted.")
                case let .failure(error) where (error as? CocoaError)?.code == .userCancelled: break
                case let .failure(error): importProblem = words(error)
                }
            }
            .alert(found?.summary.headline ?? "", isPresented: Binding(get: { found != nil }, set: { if !$0 { found = nil } }), presenting: found) { found in
                if found.summary.fresh > 0 {
                    Button(found.summary.action) {
                        finished("Imported \(count(vault.importLogins(found.file))).")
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
                    return try readLogins(file: Data(contentsOf: url))
                }.value
                found = FoundLogins(file: file, summary: vault.importSummary(file))
            } catch {
                importProblem = words(error)
            }
        }
    }

    private func finished(_ text: String) {
        withAnimation { done = text }
    }

    private func count(_ logins: some BinaryInteger) -> String {
        "\(logins) login\(logins == 1 ? "" : "s")"
    }
}

private struct FoundLogins {
    let file: LoginFile
    let summary: ImportSummary
}

private struct CsvFile: FileDocument {
    static let readableContentTypes = [UTType.commaSeparatedText]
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
