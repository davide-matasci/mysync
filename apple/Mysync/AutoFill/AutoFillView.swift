import MysyncCore
import SwiftUI
import UIKit

/// What the extension shows: the lock, then the logins to pick from.
struct AutoFillView: View {
    @ObservedObject var model: AutoFillModel

    var body: some View {
        Group {
            if model.asked == .setup {
                SetupView { model.answer(.setUp) }
            } else {
                switch model.stage {
                case .locked: LockedView(model: model)
                case .opening: ProgressView()
                case let .problem(words): ProblemView(words: words) { model.answer(.cancelled) }
                case .open:
                    if case let .newPasskey(site, user, _, _) = model.asked {
                        NewPasskeyView(site: site, user: user, save: model.makePasskey) { model.answer(.cancelled) }
                    } else {
                        PickView(model: model)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .tint(.mysync)
    }
}

/// The vault, closed, as in the app.
private struct LockedView: View {
    @ObservedObject var model: AutoFillModel

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "lock.fill")
                .font(.system(size: 52))
                .foregroundStyle(Color.mysync)
            Text("myvault is locked").font(.title2.bold())
            Button {
                Task { await model.unlock() }
            } label: {
                Label("Unlock", systemImage: "faceid")
                    .fontWeight(.semibold)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 10)
            Spacer()
            Button("Cancel") { model.answer(.cancelled) }
                .padding(.bottom, 20)
        }
        // Asks at once, so that filling in is one glance.
        .task { await model.unlock() }
    }
}

private struct ProblemView: View {
    let words: String
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "key")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Color.mysync.opacity(0.7))
            Text(words)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
            Button("Close", action: cancel).padding(.bottom, 20)
        }
    }
}

/// Shown once, when myvault is turned on in the iPhone's Settings.
private struct SetupView: View {
    let done: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "key.fill")
                .font(.system(size: 52))
                .foregroundStyle(Color.mysync)
            Text("myvault fills in your passwords").font(.title2.bold()).multilineTextAlignment(.center)
            Text("On a sign-in form, tap a login over the keyboard, or the key to see them all. Where a site offers a passkey, myvault can keep it and sign in with it. myvault asks for Face ID, Touch ID or the passcode each time.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(action: done) {
                Text("Done").fontWeight(.semibold).padding(.horizontal, 18).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 10)
            Spacer()
        }
        .padding(.horizontal, 32)
    }
}

/// A site offers a passkey: where it will be kept, and for whom, before it is made.
private struct NewPasskeyView: View {
    let site: String
    let user: String
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "person.badge.key.fill")
                .font(.system(size: 52))
                .foregroundStyle(Color.mysync)
            Text("Save a passkey for \(site)?").font(.title2.bold()).multilineTextAlignment(.center)
            if !user.isEmpty {
                Text(user).foregroundStyle(.secondary).lineLimit(1)
            }
            Text("It signs you in to \(site) without a password, with Face ID, Touch ID or the passcode. It is kept in myvault, encrypted like your logins; open myvault afterwards to send it to your other devices.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(action: save) {
                Text("Save passkey").fontWeight(.semibold).padding(.horizontal, 18).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 10)
            Spacer()
            Button("Cancel", action: cancel).padding(.bottom, 20)
        }
        .padding(.horizontal, 32)
    }
}

/// Every login, those of the site that asks first, with a search field on top.
/// On a site that takes a passkey, its passkeys come before them.
private struct PickView: View {
    @ObservedObject var model: AutoFillModel
    @State private var typed = ""

    var body: some View {
        let codes = wantsCode
        // Only what has something to fill in.
        let all = model.find(typed).filter { codes ? !$0.totp.isEmpty : !$0.password.isEmpty }
        let here = all.filter { belongs($0.host, to: sites) }
        let rest = all.filter { !belongs($0.host, to: sites) }
        let passkeys = offered
        NavigationStack {
            List {
                if !passkeys.isEmpty, case let .passkeys(_, site, hash, _) = model.asked {
                    Section("Passkeys for \(site)") {
                        ForEach(passkeys, id: \.id) { passkey in
                            Button {
                                model.sign(passkey.id, hash)
                            } label: {
                                PickRow(symbol: "person.badge.key", letter: "", title: passkey.title, subtitle: passkey.userName)
                            }
                        }
                    }
                }
                if !here.isEmpty {
                    Section(sites.first.map { "For \($0)" } ?? "For this site") {
                        ForEach(here, id: \.id) { row($0, code: codes) }
                    }
                }
                if !rest.isEmpty {
                    Section(here.isEmpty ? "" : "All logins") {
                        ForEach(rest, id: \.id) { row($0, code: codes) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if all.isEmpty, passkeys.isEmpty {
                    Text(empty).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(32)
                }
            }
            .navigationTitle(codes ? "One-time codes" : "Logins")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $typed, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.answer(.cancelled) }
                }
            }
        }
    }

    private var wantsCode: Bool {
        if case .codes = model.asked { return true }
        return false
    }

    private var sites: [String] {
        switch model.asked {
        case let .passwords(sites), let .codes(sites), let .passkeys(sites, _, _, _): sites
        default: []
        }
    }

    /// The passkeys the site that asks takes: its own, those it names if it
    /// names any, and of them those that fit what was typed.
    private var offered: [Passkey] {
        guard case let .passkeys(_, site, _, allowed) = model.asked else { return [] }
        let words = typed.lowercased().split(separator: " ")
        return model.passkeys.filter { passkey in
            passkey.rpId == site && (allowed.isEmpty || allowed.contains(passkey.credentialId))
                && words.allSatisfy { "\(passkey.title)\n\(passkey.userName)".lowercased().contains($0) }
        }
    }

    private var empty: String {
        if !typed.trimmingCharacters(in: .whitespaces).isEmpty { return "No login matches." }
        return wantsCode ? "No login has a key for one-time codes." : "No logins yet. Add them in myvault."
    }

    private func row(_ login: Login, code: Bool) -> some View {
        Button {
            model.answer(code ? .code(login) : .password(login))
        } label: {
            PickRow(symbol: "", letter: String(login.title.prefix(1)).uppercased(), title: login.title, subtitle: login.subtitle)
        }
    }
}

/// One line to pick: a login by its first letter, a passkey by its sign.
private struct PickRow: View {
    let symbol: String
    let letter: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if symbol.isEmpty { Text(letter) } else { Image(systemName: symbol) }
            }
            .font(.headline)
            .foregroundStyle(Color.mysync)
            .frame(width: 38, height: 38)
            .background(Color.mysync.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

extension Color {
    /// The web app's green, lighter in the dark (the apps' is in Shared/Theme.swift).
    static let mysync = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.50, green: 0.77, blue: 0.68, alpha: 1)
            : UIColor(red: 0.18, green: 0.36, blue: 0.31, alpha: 1)
    })
}
