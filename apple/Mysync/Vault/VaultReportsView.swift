import MysyncCore
import SwiftUI

/// The reports on the logins, opened from under the list of logins: what one
/// found, then a login it is about; back from a report are all of them. What
/// a report looks for and says is the core's; the web vault shows the same
/// ones (app-web/src/vault/main.js).
struct VaultReportsView: View {
    @ObservedObject var vault: VaultModel

    @State private var path: [Step]
    @Environment(\.dismiss) private var dismiss

    /// `start` is the id of the report to open at once.
    init(vault: VaultModel, start: String) {
        self.vault = vault
        _path = State(initialValue: [.report(start)])
    }

    enum Step: Hashable {
        case report(String)
        case login(String)
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(vault.reports, id: \.id) { report in
                        NavigationLink(value: Step.report(report.id)) {
                            ReportRow(report: report)
                        }
                    }
                } footer: {
                    Text("Worked out on this device from your logins; nothing about them is sent anywhere.")
                }
            }
            .navigationTitle("Reports")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Step.self) { step in
                switch step {
                case let .report(id):
                    VaultReportView(vault: vault, id: id)
                case let .login(id):
                    LoginView(vault: vault, id: id) {
                        if path.last == step { path.removeLast() }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// What one report found: each thing, with the logins it is about.
private struct VaultReportView: View {
    @ObservedObject var vault: VaultModel
    let id: String

    var body: some View {
        // Read at every change, so that a login put right leaves the report at once.
        let report = vault.reports.first { $0.id == id }
        List {
            if let report {
                Section {
                    Text(report.summary)
                } footer: {
                    Text(report.about)
                }
                ForEach(Array(report.groups.enumerated()), id: \.offset) { _, group in
                    Section {
                        ForEach(group.logins, id: \.id) { login in
                            NavigationLink(value: VaultReportsView.Step.login(login.id)) { LoginRow(login: login) }
                        }
                    } header: {
                        Text(group.title).textCase(nil)
                    } footer: {
                        Text(group.detail)
                    }
                }
            }
        }
        .navigationTitle(report?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A report in a list: its name, what it found, and how many things.
struct ReportRow: View {
    let report: LoginReport

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(report.title).font(.headline)
                Text(report.summary).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if !report.groups.isEmpty {
                Text("\(report.groups.count)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.15), in: Capsule())
            }
        }
        .padding(.vertical, 2)
    }
}
