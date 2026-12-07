import MysyncCore
import SwiftUI

/// The form a task is changed on.
struct TaskEditView: View {
    @ObservedObject var tasks: TasksModel
    let id: String

    @State private var title = ""
    @State private var notes = ""
    @State private var list = ""
    @State private var hasDue = false
    @State private var due = Date()
    /// Whether it shows from a day only, and that day.
    @State private var hasFrom = false
    @State private var showsFrom = Date()
    /// What its rhythm is counted in; nil when it does not repeat.
    @State private var unit: RepeatUnit?
    @State private var every = 1
    @State private var afterDone = false
    /// The ids of the tasks it waits for.
    @State private var after: [String] = []
    @State private var picking = false
    /// The titles of the tasks waiting for this one, and whether it waits
    /// for one of them: as they were when the form opened.
    @State private var blocks: [String] = []
    @State private var inLoop = false
    /// What the form started with, to tell whether anything was typed.
    @State private var before: TypedTask?
    @State private var lastDone: String?
    @State private var problem = ""
    @State private var confirmingDiscard = false
    @Environment(\.dismiss) private var dismiss

    private var typed: TypedTask {
        TypedTask(
            title: title,
            notes: notes,
            list: list,
            due: hasDue ? Day.text(due) : "",
            showsFrom: hasFrom ? Day.text(showsFrom) : "",
            repeats: unit.map { TaskRepeat(every: UInt32(every), unit: $0, afterDone: afterDone) },
            after: after
        )
    }

    private var changed: Bool { before != nil && typed != before }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title, axis: .vertical)
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...)
                }
                Section {
                    Picker("List", selection: $list) {
                        Text("Inbox").tag("")
                        ForEach(tasks.lists, id: \.id) { list in
                            Text(list.name).tag(list.id)
                        }
                    }
                }
                Section {
                    Toggle("Due", isOn: $hasDue)
                    if hasDue {
                        DatePicker("Day", selection: $due, displayedComponents: .date)
                    }
                }
                Section {
                    Toggle("Show from", isOn: $hasFrom)
                    if hasFrom {
                        DatePicker("Day", selection: $showsFrom, displayedComponents: .date)
                    }
                } footer: {
                    if hasFrom {
                        Text("Until that day it is kept out of Today and its list, and waits under Upcoming.")
                    }
                }
                Section {
                    Picker("Repeats", selection: $unit) {
                        Text("Never").tag(RepeatUnit?.none)
                        Text("Daily").tag(RepeatUnit?.some(.day))
                        Text("Weekly").tag(RepeatUnit?.some(.week))
                        Text("Monthly").tag(RepeatUnit?.some(.month))
                        Text("Yearly").tag(RepeatUnit?.some(.year))
                    }
                    if let unit {
                        Stepper("Every \(rhythm(unit))", value: $every, in: 1...999)
                        Picker("Counted", selection: $afterDone) {
                            Text("On fixed days").tag(false)
                            Text("After it is done").tag(true)
                        }
                    }
                } footer: {
                    if let lastDone {
                        Text("Last done \(Day.when(lastDone)).")
                    }
                }
                Section {
                    ForEach(after, id: \.self) { id in
                        if let first = tasks.task(id) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(first.title)
                                if let state = state(of: first) {
                                    Text(state).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .onDelete { after.remove(atOffsets: $0) }
                    Button("Add a task to wait for…") { picking = true }
                } header: {
                    Text("Waiting for")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if inLoop {
                            Text("This task waits for one that waits for it, so neither holds the other. Remove one of the two to set that right.")
                        }
                        if !blocks.isEmpty {
                            Text("Waiting for this one: \(blocks.joined(separator: ", ")).")
                        }
                    }
                }
                if !problem.isEmpty {
                    Section { Text(problem).foregroundStyle(.red) }
                }
                Section {
                    Button("Delete task", role: .destructive) {
                        tasks.trash(id)
                        dismiss()
                    }
                }
            }
            .navigationTitle("Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if changed { confirmingDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(!changed)
                }
            }
            .confirmationDialog("Discard what you typed?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
        }
        .sheet(isPresented: $picking) {
            TaskPickerView(tasks: tasks, except: [id] + after) { after.append($0) }
        }
        // A slip of the finger must not lose what was typed.
        .interactiveDismissDisabled(changed)
        // A task that repeats needs a day to start from.
        .onChange(of: unit) { unit in
            if unit != nil { hasDue = true }
        }
        .onChange(of: hasDue) { hasDue in
            if !hasDue { unit = nil }
        }
        .onAppear(perform: load)
    }

    /// "day", "2 weeks".
    private func rhythm(_ unit: RepeatUnit) -> String {
        let word: String
        switch unit {
        case .day: word = "day"
        case .week: word = "week"
        case .month: word = "month"
        case .year: word = "year"
        }
        return every == 1 ? word : "\(every) \(word)s"
    }

    /// Why a task it was told to wait for does not hold it; nil when it does.
    private func state(of first: TaskItem) -> String? {
        if first.trashedAt != nil { return "In the bin" }
        if first.doneAt != nil { return "Done" }
        if first.repeats != nil { return "Repeats, so it is not waited for" }
        return nil
    }

    private func load() {
        guard before == nil, let task = tasks.task(id) else { return }
        title = task.title
        notes = task.notes
        list = task.list
        hasDue = task.due != nil
        due = task.due.flatMap(Day.date) ?? Date()
        hasFrom = task.showsFrom != nil
        showsFrom = task.showsFrom.flatMap(Day.date) ?? Date()
        unit = task.repeats?.unit
        every = Int(task.repeats?.every ?? 1)
        afterDone = task.repeats?.afterDone ?? false
        lastDone = task.lastDone
        after = task.after
        blocks = task.blocks
        inLoop = task.inLoop
        before = typed
    }

    private func save() {
        do {
            try tasks.save(id, typed)
            tasks.say("Task saved.")
            dismiss()
        } catch {
            // What the core will not store, such as a task with no title.
            problem = sentence(error)
        }
    }
}

/// Finds a task for another to wait for: everything still to do that does
/// not repeat, whichever list it is in.
struct TaskPickerView: View {
    @ObservedObject var tasks: TasksModel
    /// The ids of the tasks not to offer: the task itself, and those chosen.
    let except: [String]
    let pick: (String) -> Void

    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private var offered: [TaskItem] {
        let words = search.trimmingCharacters(in: .whitespaces)
        return tasks.everythingOpen().filter { task in
            task.repeats == nil && !except.contains(task.id)
                && (words.isEmpty || task.title.localizedCaseInsensitiveContains(words))
        }
    }

    var body: some View {
        let offered = offered
        NavigationStack {
            List {
                ForEach(offered, id: \.id) { task in
                    Button {
                        pick(task.id)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.title).foregroundStyle(Color.primary)
                            Text(tasks.name(of: task.list)).font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if offered.isEmpty {
                    Text(search.isEmpty ? "There is no other task to do." : "No task to do with that in its title.")
                        .foregroundStyle(.secondary)
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a task")
            .navigationTitle("Wait for")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
