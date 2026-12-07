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
                case .open: PickView(model: model)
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
            Text("On a sign-in form, tap a login over the keyboard, or the key to see them all. myvault asks for Face ID, Touch ID or the passcode each time.")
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

/// Every login, those of the site that asks first, with a search field on top.
private struct PickView: View {
    @ObservedObject var model: AutoFillModel
    @State private var typed = ""

    var body: some View {
        let codes = wantsCode
        // Only what has something to fill in.
        let all = model.find(typed).filter { codes ? !$0.totp.isEmpty : !$0.password.isEmpty }
        let here = all.filter { belongs($0.host, to: sites) }
        let rest = all.filter { !belongs($0.host, to: sites) }
        NavigationStack {
            List {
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
                if all.isEmpty {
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
        case let .passwords(sites), let .codes(sites): sites
        default: []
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
            HStack(spacing: 12) {
                Text(String(login.title.prefix(1)).uppercased())
                    .font(.headline)
                    .foregroundStyle(Color.mysync)
                    .frame(width: 38, height: 38)
                    .background(Color.mysync.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text(login.title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    if !login.subtitle.isEmpty {
                        Text(login.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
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
