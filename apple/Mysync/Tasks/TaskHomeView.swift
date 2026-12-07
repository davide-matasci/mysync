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
    @Environment(\.horizontalSizeClass) private var width

    /// On a wide screen the places and the tasks of the open one are side by side.
    private var sideBySide: Bool { width == .regular }

    var body: some View {
        Group {
            if sideBySide {
                NavigationSplitView {
                    places.navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 400)
                } detail: {
                    NavigationStack {
                        if let place = path.first {
                            // A deleted list makes way for what is due today.
                            TaskListView(tasks: tasks, place: place) { path = [.today] }.id(place)
                        } else {
                            EmptyState(systemImage: "checklist", title: "No list open.", hint: "Choose Today, Upcoming or a list.")
                        }
                    }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack(path: $path) {
                    places.navigationDestination(for: Place.self) { place in
                        TaskListView(tasks: tasks, place: place) { path = [] }
                    }
                }
            }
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

    /// The way to one place: a link that pushes it, or beside its tasks a row that shows it is the open one.
    @ViewBuilder
    private func way(to place: Place, systemImage: String, name: String, count: Int) -> some View {
        if sideBySide {
            Button { path = [place] } label: {
                PlaceRow(systemImage: systemImage, name: name, count: count).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowBackground(path.first == place ? Color.mysync.opacity(0.14) : nil)
        } else {
            NavigationLink(value: place) { PlaceRow(systemImage: systemImage, name: name, count: count) }
        }
    }

    /// Today, Upcoming, the inbox and the lists.
    private var places: some View {
        List {
                Section {
                    way(to: .today, systemImage: "sun.max", name: "Today", count: tasks.due.count)
                    way(to: .upcoming, systemImage: "calendar", name: "Upcoming", count: tasks.upcoming.count)
                }
                Section("Lists") {
                    way(to: .list(""), systemImage: "tray", name: "Inbox", count: tasks.inboxCount)
                    ForEach(tasks.lists, id: \.id) { list in
                        way(to: .list(list.id), systemImage: "list.bullet", name: list.name, count: Int(list.openCount))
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
            .safeAreaInset(edge: .bottom) {
                // Beside an open place, that place's screen already says how the sync stands.
                if !sideBySide || path.isEmpty { TasksStatus(tasks: tasks) }
            }
            .animation(.default, value: tasks.said ?? tasks.status)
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
