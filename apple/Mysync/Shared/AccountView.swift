import CoreImage.CIFilterBuiltins
import MysyncCore
import SwiftUI

/// The account's own requests to the server, for every app.
struct Account {
    let session: Session

    /// Sets a new password. The account's key stays; it is wrapped with the
    /// new password, so this session and what is on this device stay as they are.
    func changePassword(current: String, new: String) async throws {
        let session = session
        // Stretching two passwords takes a few seconds: not on the main thread.
        try await Task.detached {
            let params = await send(session.passwordParamsRequest())
            try check(response: await send(try session.passwordRequest(current: current, new: new, params: params)))
        }.value
    }

    /// Signs the account out everywhere but here. The devices it signs out
    /// keep what they hold and send it after signing in again.
    func signOutOthers() async throws {
        try check(response: await send(session.logoutOthersRequest()))
    }

    /// What the server says of the account: whether two-step sign-in is on,
    /// and how many items it holds (nil from a server too old to say).
    func state() async throws -> (twoStep: Bool, items: UInt64?) {
        let response = await send(session.accountRequest())
        return (try session.twoStepOn(response: response), try session.storedItems(response: response))
    }

    /// Starts turning two-step sign-in on: the key for the authenticator app.
    func twoStepSetup() async throws -> TwoStepSetup {
        try session.twoStepSetup(response: await send(try session.twoStepSetupRequest()))
    }

    /// Turns two-step sign-in on or off; either takes a code from the app.
    func setTwoStep(_ on: Bool, code: String) async throws {
        let request = on ? try session.twoStepEnableRequest(code: code) : try session.twoStepDisableRequest(code: code)
        try check(response: await send(request))
    }
}

/// What signing out does, said before it is done. `kept` is what this app
/// holds ("notes", "logins", "tasks", "contacts").
func signOutWarning(unsent: some BinaryInteger, kept: String) -> String {
    let lost = unsent == 0 ? "" : "\(unsent) change\(unsent == 1 ? "" : "s") not yet on the server will be lost. "
    return lost + "The other mysync apps on this device are signed out too. Your \(kept) stay on the server."
}

/// The account, the same screen in every app: its password, two-step
/// sign-in, and signing out.
struct AccountView: View {
    let account: Account
    let info: SessionInfo
    /// What to say before signing out.
    let warning: String
    let signOut: () -> Void

    /// Whether two-step sign-in is on; nil until the server has said.
    @State private var twoStep: Bool?
    @State private var twoStepProblem = ""
    /// How many items the account holds on the server; nil until it has said,
    /// and from a server too old to say.
    @State private var items: UInt64?
    /// What was just done on one of the screens below.
    @State private var done = ""
    @State private var confirmingSignOut = false
    @State private var confirmingOthers = false
    @State private var othersProblem = ""
    /// When each app last synced on this device.
    @State private var synced: [SyncedApp: Date] = [:]

    var body: some View {
        Form {
            if !done.isEmpty {
                Section {
                    Label(done, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.mysync)
                }
            }
            Section {
                NavigationLink {
                    PasswordView(account: account) { finished($0) }
                } label: {
                    Label("Change password", systemImage: "key")
                }
                NavigationLink {
                    TwoStepView(account: account, on: twoStep ?? false) { text in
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
                    ? "One password for your notes, logins and tasks. Changing it signs your other devices out; they sign in again with the new one. With two-step sign-in, signing in also asks for a code from an authenticator app."
                    : twoStepProblem)
            }
            Section {
                ForEach(SyncedApp.allCases, id: \.self) { app in
                    LabeledContent(app.name, value: synced[app].map { "Synced \(syncedWhen($0))" } ?? "Not synced yet")
                }
            } header: {
                Text("This device")
            } footer: {
                Text("When each mysync app last synced with the server. Each syncs on its own while it is open.")
            }
            if let items {
                Section {
                    LabeledContent("Items", value: items.formatted())
                } header: {
                    Text("On the server")
                } footer: {
                    Text("Everything your account keeps on the server: your notes, logins, tasks and contacts together, and what the apps keep with them, such as your settings and saved searches.")
                }
            }
            Section {
                Button {
                    confirmingOthers = true
                } label: {
                    Label("Sign out other devices", systemImage: "iphone.slash")
                }
            } footer: {
                Text(othersProblem.isEmpty
                    ? "For a phone that is lost or a browser left signed in: ends every sign-in but this one. If someone may know your password, change it instead."
                    : othersProblem)
            }
            Section {
                Button(role: .destructive) {
                    confirmingSignOut = true
                } label: {
                    Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                        .foregroundStyle(.red)
                }
            } footer: {
                Text("Signed in as \(info.username) on \(URL(string: info.server)?.host ?? info.server). The mynotes, myvault and mytasks apps on this device share this sign-in.")
            }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Sign out?", isPresented: $confirmingSignOut) {
            Button("Sign out", role: .destructive, action: signOut)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(warning)
        }
        .alert("Sign out other devices?", isPresented: $confirmingOthers) {
            Button("Sign them out", role: .destructive) { Task { await signOutOthers() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They keep their notes, logins and tasks, and ask for your password again. This device stays signed in.")
        }
        .task { await checkTwoStep() }
        .task {
            // The app syncs while the screen is open: it follows.
            while !Task.isCancelled {
                synced = SyncTimes.load(for: info)
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func signOutOthers() async {
        do {
            try await account.signOutOthers()
            othersProblem = ""
            finished("Your other devices are signed out.")
        } catch {
            othersProblem = "That did not work (\(words(error)))."
        }
    }

    private func finished(_ text: String) {
        withAnimation { done = text }
    }

    private func checkTwoStep() async {
        do {
            let state = try await account.state()
            twoStep = state.twoStep
            items = state.items
            twoStepProblem = ""
        } catch {
            twoStepProblem = "Two-step sign-in cannot be checked right now (\(words(error)))."
        }
    }
}

/// A wide button for the one thing a form does, with a spinner while it runs.
struct FormButton: View {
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
    let account: Account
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
                    ? "Nobody can reset this password for you: if you forget it, your notes, logins and tasks cannot be recovered."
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
                try await account.changePassword(current: current, new: new)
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
    let account: Account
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
                        copy(setup.secret)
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
                setup = try await account.twoStepSetup()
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
                try await account.setTwoStep(!on, code: code)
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
