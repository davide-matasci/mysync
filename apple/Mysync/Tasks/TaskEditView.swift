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
    /// What its rhythm is counted in; nil when it does not repeat.
    @State private var unit: RepeatUnit?
    @State private var every = 1
    @State private var afterDone = false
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
            repeats: unit.map { TaskRepeat(every: UInt32(every), unit: $0, afterDone: afterDone) }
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
                    Picker("Repeats", selection: $unit) {
                        Text("Never").tag(RepeatUnit?.none)
                        Text("In days").tag(RepeatUnit?.some(.day))
                        Text("In weeks").tag(RepeatUnit?.some(.week))
                        Text("In months").tag(RepeatUnit?.some(.month))
                        Text("In years").tag(RepeatUnit?.some(.year))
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
                if !problem.isEmpty {
                    Section { Text(problem).foregroundStyle(.red) }
                }
                Section {
                    Button("Delete task", role: .destructive) {
                        tasks.trash(id)
                        tasks.say("In the bin.")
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

    private func load() {
        guard before == nil, let task = tasks.task(id) else { return }
        title = task.title
        notes = task.notes
        list = task.list
        hasDue = task.due != nil
        due = task.due.flatMap(Day.date) ?? Date()
        unit = task.repeats?.unit
        every = Int(task.repeats?.every ?? 1)
        afterDone = task.repeats?.afterDone ?? false
        lastDone = task.lastDone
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
