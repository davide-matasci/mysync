import MysyncCore
import SwiftUI

/// The task whose form is open. (A sheet wants something with an id.)
private struct Editing: Identifiable {
    let id: String
}

/// The tasks of one place: a line to add one, what is to do, and under a
/// list what shows from a later day and what was done.
struct TaskListView: View {
    @ObservedObject var tasks: TasksModel
    let place: Place
    /// Called when the list this shows is gone.
    let gone: () -> Void

    @State private var adding = ""
    @State private var editing: Editing?
    @State private var showDone = false
    @State private var showLater = false
    @State private var renaming = false
    @State private var name = ""
    @State private var confirmingDelete = false
    @State private var problem: String?
    @FocusState private var typing: Bool

    /// The list's id when this shows a list, the inbox included.
    private var list: String? {
        if case let .list(id) = place { return id }
        return nil
    }

    private var todo: [TaskItem] {
        switch place {
        case .today: return tasks.due
        case .upcoming: return tasks.upcoming
        case let .list(id): return tasks.open(in: id)
        }
    }

    private var title: String {
        switch place {
        case .today: return "Today"
        case .upcoming: return "Upcoming"
        case let .list(id): return tasks.name(of: id)
        }
    }

    private var nothing: String {
        switch place {
        case .today: return "Nothing is due today."
        case .upcoming: return "Nothing is coming up."
        case .list: return "Nothing to do here."
        }
    }

    var body: some View {
        let todo = todo
        let later = list.map { tasks.later(in: $0) } ?? []
        let done = list.map { tasks.done(in: $0) } ?? []
        List {
            if place != .upcoming {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "plus.circle").font(.title2).foregroundStyle(Color.mysync)
                        TextField(place == .today ? "Add a task for today" : "Add a task", text: $adding)
                            .focused($typing)
                            .submitLabel(.done)
                            .onSubmit(add)
                    }
                }
            }
            Section {
                ForEach(todo, id: \.id) { task in row(task) }
                if todo.isEmpty && tasks.fetching {
                    // Not "nothing to do" while the tasks are still on their way here.
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Fetching your tasks…").foregroundStyle(.secondary)
                    }
                } else if todo.isEmpty {
                    Text(nothing).foregroundStyle(.secondary)
                }
            }
            if !later.isEmpty {
                Section {
                    DisclosureGroup("Later (\(later.count))", isExpanded: $showLater) {
                        ForEach(later, id: \.id) { task in row(task) }
                    }
                }
            }
            if !done.isEmpty {
                Section {
                    DisclosureGroup("Done (\(done.count))", isExpanded: $showDone) {
                        ForEach(done, id: \.id) { task in row(task) }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // The inbox is always there: only a list of one's own has a name to change.
                if let list, !list.isEmpty {
                    Menu {
                        Button {
                            name = tasks.name(of: list)
                            renaming = true
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button(role: .destructive) { confirmingDelete = true } label: { Label("Delete list", systemImage: "trash") }
                    } label: {
                        Label("List", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { TasksStatus(tasks: tasks) }
        .animation(.default, value: tasks.said ?? tasks.status)
        .sheet(item: $editing) { editing in
            TaskEditView(tasks: tasks, id: editing.id)
        }
        .alert("Rename list", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Rename", action: rename)
            Button("Cancel", role: .cancel) {}
        }
        .alert("That did not work", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
        .confirmationDialog("Delete the list “\(title)”?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete list", role: .destructive) {
                if let list { tasks.deleteList(list) }
            }
        } message: {
            Text("Its tasks go to the bin.")
        }
        // Deleted, here or on another device.
        .onChange(of: tasks.lists) { lists in
            if let list, !list.isEmpty, !lists.contains(where: { $0.id == list }) { gone() }
        }
    }

    private func row(_ task: TaskItem) -> some View {
        TaskRow(
            task: task,
            today: tasks.today,
            listName: list == nil ? tasks.name(of: task.list) : nil,
            tick: { task.doneAt == nil ? tasks.complete(task) : tasks.reopen(task.id) },
            open: { editing = Editing(id: task.id) }
        )
        .swipeActions {
            Button(role: .destructive) {
                tasks.trash(task.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func add() {
        guard !adding.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let typed = TypedTask(title: adding, notes: "", list: list ?? "", due: place == .today ? Day.today : "", showsFrom: "", repeats: nil, after: [])
        do {
            try tasks.save(nil, typed)
            adding = ""
            // One after the other, without reaching for the field again.
            typing = true
        } catch {
            problem = sentence(error)
        }
    }

    private func rename() {
        guard let list else { return }
        do {
            try tasks.saveList(list, name)
        } catch {
            problem = sentence(error)
        }
    }
}

/// A task in a list: the circle that ticks it off, and what it is.
struct TaskRow: View {
    let task: TaskItem
    let today: String
    /// The list it is in, where the screen shows more than one.
    let listName: String?
    let tick: () -> Void
    let open: () -> Void

    private var done: Bool { task.doneAt != nil }
    /// Still to do, and held by another task that is.
    private var waiting: Bool { !done && !task.waitingFor.isEmpty }
    /// Still to do, but not yet: it shows from a day that is still to come.
    private var later: Bool {
        guard !done, let from = task.showsFrom else { return false }
        return from > today
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: tick) {
                Image(systemName: done ? "checkmark.circle.fill" : waiting ? "circle.dashed" : "circle")
                    .font(.title2)
                    .foregroundStyle(done ? Color.mysync : Color.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(done ? "Not done: \(task.title)" : "Done: \(task.title)")
            Button(action: open) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title)
                        .strikethrough(done)
                        .foregroundStyle(done || waiting || later ? Color.secondary : Color.primary)
                    if task.conflictOf != nil {
                        Label("Conflict copy", systemImage: "arrow.triangle.branch")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    if let details {
                        details.font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }

    /// When it shows and is due, how it repeats, where it is and what it waits for, in one line.
    private var details: Text? {
        var parts: [Text] = []
        if later, let from = task.showsFrom {
            parts.append(Text("From \(Day.words(from))").foregroundColor(.secondary))
        }
        if let due = task.due, !done {
            parts.append(Text(Day.words(due)).foregroundColor(due < today ? .red : .secondary))
        }
        if !task.repeatText.isEmpty { parts.append(Text(task.repeatText).foregroundColor(.secondary)) }
        if let listName { parts.append(Text(listName).foregroundColor(.secondary)) }
        if waiting {
            parts.append(Text("After: \(task.waitingFor.joined(separator: ", "))").foregroundColor(.secondary))
        }
        guard var line = parts.first else { return nil }
        for part in parts.dropFirst() {
            line = line + Text(" · ").foregroundColor(.secondary) + part
        }
        return line
    }
}
