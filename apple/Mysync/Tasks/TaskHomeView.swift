import MysyncCore
import SwiftUI

/// Where a list of tasks comes from: what is due, what is coming, or a list
/// (the inbox being the list with no id).
enum Place: Hashable {
    case today
    case upcoming
    case list(String)
}

/// The way in: Today, Upcoming, the inbox and the lists.
struct TaskHomeView: View {
    @ObservedObject var tasks: TasksModel
    let signOut: () -> Void

    /// The app opens on what is due today.
    @State private var path: [Place] = [.today]
    @State private var naming = false
    @State private var name = ""
    @State private var problem: String?
    @State private var showBin = false
    @State private var showSettings = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    NavigationLink(value: Place.today) {
                        PlaceRow(systemImage: "sun.max", name: "Today", count: tasks.due.count)
                    }
                    NavigationLink(value: Place.upcoming) {
                        PlaceRow(systemImage: "calendar", name: "Upcoming", count: tasks.upcoming.count)
                    }
                }
                Section("Lists") {
                    NavigationLink(value: Place.list("")) {
                        PlaceRow(systemImage: "tray", name: "Inbox", count: tasks.inboxCount)
                    }
                    ForEach(tasks.lists, id: \.id) { list in
                        NavigationLink(value: Place.list(list.id)) {
                            PlaceRow(systemImage: "list.bullet", name: list.name, count: Int(list.openCount))
                        }
                    }
                    Button {
                        name = ""
                        naming = true
                    } label: {
                        Label("New list", systemImage: "plus")
                    }
                }
                // As on the web: the bin shows when something is in it.
                if !tasks.bin.isEmpty {
                    Section {
                        Button { showBin = true } label: {
                            PlaceRow(systemImage: "trash", name: "Bin", count: tasks.bin.count)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Tasks")
            .navigationDestination(for: Place.self) { place in
                TaskListView(tasks: tasks, place: place) { path = [] }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                        Button { showBin = true } label: { Label("Bin", systemImage: "trash") }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { TasksStatus(tasks: tasks) }
            .animation(.default, value: tasks.said ?? tasks.status)
        }
        .alert("New list", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Add", action: makeList)
            Button("Cancel", role: .cancel) {}
        }
        .alert("That did not work", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
        .sheet(isPresented: $showBin) { TaskBinView(tasks: tasks) }
        .sheet(isPresented: $showSettings) { TaskSettingsView(tasks: tasks, signOut: signOut) }
        .alert("Sync", isPresented: Binding(get: { tasks.notice != nil }, set: { if !$0 { tasks.notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(tasks.notice ?? "")
        }
    }

    private func makeList() {
        do {
            path = [.list(try tasks.saveList(nil, name))]
        } catch {
            problem = sentence(error)
        }
    }
}

/// A way in, and how many tasks are behind it.
struct PlaceRow: View {
    let systemImage: String
    let name: String
    let count: Int

    var body: some View {
        HStack {
            Label(name, systemImage: systemImage)
            Spacer()
            if count > 0 {
                Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// The sync in a few words, what was just done, or the tick or deletion that
/// can still be taken back.
struct TasksStatus: View {
    @ObservedObject var tasks: TasksModel

    var body: some View {
        Group {
            if let done = tasks.undoable {
                HStack(spacing: 14) {
                    Label(done.text, systemImage: "checkmark.circle")
                    Button("Undo") { tasks.undo() }.fontWeight(.semibold)
                }
                .modifier(Capsuled())
            } else if let status = tasks.said ?? tasks.status {
                Label(status, systemImage: tasks.said == nil ? icon : "checkmark.circle")
                    .foregroundStyle(.secondary)
                    .modifier(Capsuled())
            }
        }
        .animation(.default, value: tasks.undoable)
    }

    private var icon: String {
        switch tasks.connection {
        case .ok: return "arrow.triangle.2.circlepath"
        case .offline: return "wifi.slash"
        case .problem: return "exclamationmark.triangle"
        }
    }
}

private struct Capsuled: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
