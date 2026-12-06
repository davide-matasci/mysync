import MysyncCore
import SwiftUI

struct SignInView: View {
    @ObservedObject var app: AppModel

    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var code = ""
    @State private var askForCode = false
    @State private var busy = false
    @State private var message = ""
    @FocusState private var codeFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "lock.doc.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(Color.mysync)
                        Text("mysync").font(.largeTitle.bold())
                        Text("Your notes, encrypted on this device.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .listRowBackground(Color.clear)
                }
                Section {
                    TextField("Server", text: $server, prompt: Text("sync.example.org"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                    TextField("Username", text: $username)
                        .textContentType(.username)
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                    if askForCode {
                        TextField("Code from your authenticator app", text: $code)
                            .keyboardType(.numberPad)
                            .textContentType(.oneTimeCode)
                            .focused($codeFocused)
                    }
                } footer: {
                    Text(message.isEmpty ? app.problem : message)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { if !busy { signIn() } }

                Section {
                    Button(action: signIn) {
                        HStack {
                            if busy { ProgressView().tint(.white) }
                            Text("Sign in").fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || server.isEmpty || username.isEmpty || password.isEmpty)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            .navigationBarHidden(true)
            .onAppear {
                if server.isEmpty { (server, username) = (app.server, app.username) }
            }
        }
    }

    private func signIn() {
        busy = true
        message = "Signing in…"
        let (server, username, password, code) = (server, username, password, code)
        Task {
            defer { busy = false }
            do {
                // Stretching the password takes a second or two: not on the main thread.
                let info = try await Task.detached {
                    let steps = SignIn(server: serverUrl(text: server), username: username)
                    let params = await send(steps.paramsRequest())
                    let login = await send(try steps.loginRequest(password: password, code: code, params: params))
                    return try steps.session(login: login)
                }.value
                try app.signedIn(info)
            } catch let MysyncError.Failed(_, _, _, codeRequired, wrongCode) where codeRequired || wrongCode {
                // The password was right; what is missing is the second step.
                askForCode = true
                self.code = ""
                codeFocused = true
                message = wrongCode ? "That code is not right, or was used already. Wait for the next one." : "Enter the code from your authenticator app."
            } catch let MysyncError.Failed(status, text, _, _, _) {
                askForCode = false
                message = status == 401 ? "Wrong username or password." : text
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
