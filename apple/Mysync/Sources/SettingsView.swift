import CoreImage.CIFilterBuiltins
import MysyncCore
import SwiftUI
import UniformTypeIdentifiers

/// The account: how typing behaves, the password, two-step sign-in, signing out.
struct SettingsView: View {
    @ObservedObject var notes: NotesModel
    let signOut: () -> Void

    /// Whether two-step sign-in is on; nil until the server has said.
    @State private var twoStep: Bool?
    @State private var twoStepProblem = ""
    /// What was just done on one of the screens below.
    @State private var done = ""
    @State private var confirmingSignOut = false
    /// The copy of all notes about to be saved, while the system asks where.
    @State private var export: ZipFile?
    @State private var choosingBackup = false
    /// A backup that has been read, while the screen says what is in it.
    @State private var found: FoundBackup?
    @State private var importProblem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if !done.isEmpty {
                    Section {
                        Label(done, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.mysync)
                    }
                }
                Section {
                    Toggle("Spelling and autocorrect", isOn: Binding(
                        get: { notes.settings.typingAssistance },
                        set: { notes.setTypingAssistance($0) }
                    ))
                } header: {
                    Text("Typing")
                } footer: {
                    Text("Let the keyboard check spelling, correct and capitalise while you type. Applies to all your devices.")
                }
                Section {
                    Button {
                        export = ZipFile(data: notes.exportZip())
                    } label: {
                        Label("Export all notes", systemImage: "square.and.arrow.up")
                    }
                    .disabled(notes.notes.isEmpty)
                    Button { choosingBackup = true } label: {
                        Label("Import from Standard Notes", systemImage: "square.and.arrow.down")
                    }
                    // On the row, not the form: the form already has the sheet that saves the export.
                    .fileImporter(isPresented: $choosingBackup, allowedContentTypes: [.zip, .plainText, .json]) { result in
                        if case let .success(url) = result { read(url) }
                    }
                } header: {
                    Text("Backup")
                } footer: {
                    Text("The export is a zip with one Markdown file per note, readable without mysync; keep one somewhere that is not this device or your server. To import, choose a decrypted Standard Notes backup: the zip, or the “Standard Notes Backup and Import File.txt” inside it.")
                }
                Section {
                    NavigationLink {
                        PasswordView(notes: notes) { finished($0) }
                    } label: {
                        Label("Change password", systemImage: "key")
                    }
                    NavigationLink {
                        TwoStepView(notes: notes, on: twoStep ?? false) { text in
                            finished(text)
                            Task { await checkTwoStep() }
                        }
                    } label: {
                        HStack {
                            Label("Two-step sign-in", systemImage: "lock.shield")
                            Spacer()
                            if let twoStep {
                                Text(twoStep ? "On" : "Off").foregroundStyle(.secondary)
                            } else if twoStepProblem.isEmpty {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(twoStep == nil)
                } header: {
                    Text("Security")
                } footer: {
                    Text(twoStepProblem.isEmpty
                        ? "Changing the password signs your other devices out; they sign in again with the new one. With two-step sign-in, signing in also asks for a code from an authenticator app."
                        : twoStepProblem)
                }
                Section {
                    Button(role: .destructive) {
                        // Nothing unsent, nothing to lose: no question.
                        if notes.unsent == 0 { signOut() } else { confirmingSignOut = true }
                    } label: {
                        Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text("Signed in as \(notes.info.username) on \(URL(string: notes.info.server)?.host ?? notes.info.server). The myvault app on this device shares this sign-in: signing out here signs it out too.")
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
                Button("Sign out anyway", role: .destructive, action: signOut)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(notes.unsent) change\(notes.unsent == 1 ? "" : "s") not yet on the server will be lost if you sign out now.")
            }
            .fileExporter(
                isPresented: Binding(get: { export != nil }, set: { if !$0 { export = nil } }),
                document: export,
                contentType: .zip,
                defaultFilename: "mysync-notes-\(Date().formatted(.iso8601.year().month().day()))"
            ) { result in
                switch result {
                case .success: finished("Exported \(howMany(notes.notes.count)). The file is not encrypted: keep it somewhere safe.")
                case let .failure(error) where (error as? CocoaError)?.code == .userCancelled: break
                case let .failure(error): finished("The export could not be saved (\(error.localizedDescription)).")
                }
            }
            .sheet(item: $found) { found in
                ImportView(summary: found.summary) {
                    let added = notes.importNotes(found.backup)
                    finished("Imported \(howMany(added)).")
                }
            }
            .alert("Import", isPresented: Binding(get: { importProblem != nil }, set: { if !$0 { importProblem = nil } })) {
                Button("OK") {}
            } message: {
                Text(importProblem ?? "")
            }
            .task { await checkTwoStep() }
        }
    }

    /// Reads the chosen file; what it holds and what would come of it is the core's to say.
    private func read(_ url: URL) {
        Task {
            do {
                let backup = try await Task.detached {
                    // A file from the Files app is only readable between these two calls.
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try readBackup(file: Data(contentsOf: url), now: now())
                }.value
                found = FoundBackup(backup: backup, summary: notes.importSummary(backup))
            } catch {
                importProblem = words(error)
            }
        }
    }

    private func finished(_ text: String) {
        withAnimation { done = text }
    }

    private func checkTwoStep() async {
        do {
            twoStep = try await notes.twoStepOn()
            twoStepProblem = ""
        } catch {
            twoStepProblem = "Two-step sign-in cannot be checked right now (\(words(error)))."
        }
    }
}

private struct FoundBackup: Identifiable {
    let id = UUID()
    let backup: Backup
    let summary: ImportSummary
}

/// Says what is in a backup, and imports it once that is confirmed.
private struct ImportView: View {
    let summary: ImportSummary
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(summary.headline).font(.headline)
                    ForEach(summary.facts, id: \.self) { fact in
                        Label(fact, systemImage: "info.circle")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Titles, tags, dates and links between notes are kept. Nothing is changed in Standard Notes.")
                }
                Section {
                    FormButton(title: summary.action, busy: false) {
                        confirm()
                        dismiss()
                    }
                    .disabled(summary.fresh == 0)
                }
            }
            .navigationTitle("Import from Standard Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A zip as the system's "save to" sheet takes it.
private struct ZipFile: FileDocument {
    static let readableContentTypes = [UTType.zip]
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

/// A wide button for the one thing a form does, with a spinner while it runs.
private struct FormButton: View {
    let title: String
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                if busy { ProgressView().tint(.white) }
                Text(title).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }
}

private struct PasswordView: View {
    let notes: NotesModel
    let finished: (String) -> Void

    @State private var current = ""
    @State private var new = ""
    @State private var again = ""
    @State private var busy = false
    @State private var message = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                SecureField("Current password", text: $current)
                    .textContentType(.password)
            }
            Section {
                SecureField("New password", text: $new)
                    .textContentType(.newPassword)
                SecureField("Repeat new password", text: $again)
                    .textContentType(.newPassword)
            } footer: {
                Text(message.isEmpty
                    ? "Nobody can reset this password for you: if you forget it, your notes cannot be recovered."
                    : message)
            }
            Section {
                FormButton(title: "Change password", busy: busy, action: change)
                    .disabled(busy || current.isEmpty || new.isEmpty || again.isEmpty)
            }
        }
        .navigationTitle("Change password")
    }

    private func change() {
        // What a password must be is the core's to say.
        if let problem = newPasswordProblem(password: new, repeat: again) {
            message = problem
            return
        }
        busy = true
        message = "Making the new keys…"
        Task {
            defer { busy = false }
            do {
                try await notes.changePassword(current: current, new: new)
                finished("Your password is changed. Your other devices will ask for the new one.")
                dismiss()
            } catch let MysyncError.Failed(status, text, _, _, _) {
                message = status == 401 ? "The current password is not right." : text
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

private struct TwoStepView: View {
    let notes: NotesModel
    /// Whether it is on now: this screen turns it the other way.
    let on: Bool
    let finished: (String) -> Void

    @State private var setup: TwoStepSetup?
    @State private var code = ""
    @State private var busy = false
    @State private var message = ""
    @FocusState private var codeFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if on {
                Section {
                    codeField
                } footer: {
                    Text(message.isEmpty ? "Signing in will ask for your password only." : message)
                }
            } else if let setup {
                Section {
                    VStack(spacing: 14) {
                        if let image = qrCode(setup.uri) {
                            Image(uiImage: image)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 180, height: 180)
                                .padding(10)
                                .background(.white, in: RoundedRectangle(cornerRadius: 12))
                                .accessibilityLabel("QR code for the authenticator app")
                        }
                        Text(grouped(setup.secret))
                            .font(.system(.footnote, design: .monospaced))
                            .multilineTextAlignment(.center)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    if let url = URL(string: setup.uri) {
                        Link(destination: url) {
                            Label("Open in an authenticator app", systemImage: "arrow.up.forward.app")
                        }
                    }
                    Button {
                        UIPasteboard.general.string = setup.secret
                        message = "The key is copied."
                    } label: {
                        Label("Copy the key", systemImage: "doc.on.doc")
                    }
                } footer: {
                    Text("Add the account to an authenticator app: open it from here, scan the code from another screen, or type the key in by hand.")
                }
                Section {
                    codeField
                } header: {
                    Text("Then enter the code the app shows")
                } footer: {
                    Text(message.isEmpty
                        ? "If you lose the app, you cannot sign in on a new device; whoever runs the server can turn this off again (mysync two-step-off)."
                        : message)
                }
            } else {
                Section {
                    if message.isEmpty {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else {
                        Text(message).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(on ? "Turn off two-step sign-in" : "Turn on two-step sign-in")
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            // The number pad has no key to send with, and covers the button below.
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else {
                    Button(on ? "Turn off" : "Turn on", action: turn)
                        .fontWeight(.semibold)
                        .disabled(code.isEmpty || !(on || setup != nil))
                }
            }
        }
        .task {
            if on || setup != nil { return }
            do {
                setup = try await notes.twoStepSetup()
            } catch {
                message = words(error)
            }
        }
    }

    private var codeField: some View {
        TextField("Code from your authenticator app", text: $code)
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            .focused($codeFocused)
            .onChange(of: code) { new in
                // What was said about the last code is not about this one.
                if !new.isEmpty { message = "" }
            }
    }

    private func turn() {
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                try await notes.setTwoStep(!on, code: code)
                finished(on ? "Two-step sign-in is off." : "Two-step sign-in is on.")
                dismiss()
            } catch let MysyncError.Failed(_, _, _, _, wrongCode) where wrongCode {
                message = "That code is not right, or was used already. Wait for the next one."
                code = ""
                codeFocused = true
            } catch {
                message = words(error)
            }
        }
    }

    /// The key in groups of four, easier to type in by hand.
    private func grouped(_ secret: String) -> String {
        stride(from: 0, to: secret.count, by: 4).map { start in
            String(secret.dropFirst(start).prefix(4))
        }.joined(separator: " ")
    }

    private func qrCode(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
