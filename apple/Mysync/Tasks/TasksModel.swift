import Combine
import Foundation
import MysyncCore

/// A day as the core writes it, `2026-03-31`, where the user is. The core
/// has no clock and no time zone: the app says what today is.
enum Day {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    static func text(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static var today: String { text(Date()) }

    /// Noon of that day, so that no change of the clocks moves it to another.
    static func date(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    /// In words: "Today", "Tomorrow", "Yesterday", else "Tue 31 Mar", with
    /// the year when it is another.
    static func words(_ text: String) -> String {
        guard let date = date(text) else { return text }
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInTomorrow(date) { return "Tomorrow" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
        let style = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
        return date.formatted(sameYear ? style : style.year())
    }

    /// The same inside a sentence: "today", "tomorrow", "on Tue 31 Mar".
    static func when(_ text: String) -> String {
        let said = words(text)
        return ["Today", "Tomorrow", "Yesterday"].contains(said) ? said.lowercased() : "on \(said)"
    }
}

/// What was just done and can still be taken back, and what to say.
struct Undoable: Equatable {
    enum What: Equatable {
        /// A tick: the task as it was before.
        case tick(TaskItem)
        /// A task put in the bin.
        case trash(String)
    }

    let what: What
    let text: String
}

/// The tasks on this device: what the core knows about tasks, on top of the
/// replica and the sync the apps share (SyncedModel). The web app's
/// counterpart is app-web/src/tasks/tasks.js.
@MainActor
final class TasksModel: SyncedModel {
    override var app: SyncedApp { .tasks }

    /// The lists, by name. The inbox is not one of them: it is always there.
    @Published private(set) var lists: [TaskList] = []
    /// Everything for today, whichever list it is in: due today or overdue,
    /// or showing from today or a day before.
    @Published private(set) var due: [TaskItem] = []
    /// Everything that comes after today, the soonest first: what shows
    /// from a later day, and what is due on one.
    @Published private(set) var upcoming: [TaskItem] = []
    /// How many tasks without a list are still to do.
    @Published private(set) var inboxCount = 0
    /// The tasks in the bin, the most recently binned first.
    @Published private(set) var bin: [TaskItem] = []
    /// The day the lists above were read for.
    @Published private(set) var today = Day.today
    /// The tick or the deletion that was just made, while it can be taken back.
    @Published private(set) var undoable: Undoable?
    private var forgetting: Task<Void, Never>?

    func task(_ id: String) -> TaskItem? {
        replica.task(id: id)
    }

    /// What is to do in a list today, the soonest first; the inbox is "".
    /// A task that shows from a later day is not among it.
    func open(in list: String) -> [TaskItem] {
        (try? replica.tasksIn(list: list, today: today)) ?? []
    }

    /// The tasks of a list that show from a later day, the first to show first.
    func later(in list: String) -> [TaskItem] {
        (try? replica.tasksLaterIn(list: list, today: today)) ?? []
    }

    /// What was ticked off in a list, the most recent first.
    func done(in list: String) -> [TaskItem] {
        replica.tasksDoneIn(list: list)
    }

    /// Everything still to do, whichever list it is in and whether it shows
    /// yet or not, by title.
    func everythingOpen() -> [TaskItem] {
        replica.tasksOpen()
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    func name(of list: String) -> String {
        lists.first { $0.id == list }?.name ?? "Inbox"
    }

    /// Stores what was filled in: a new task without an id, otherwise that
    /// task changed. Throws what the core refuses, in words.
    @discardableResult
    func save(_ id: String?, _ typed: TypedTask) throws -> String {
        let saved = try replica.saveTask(id: id, typed: typed, now: now())
        stored()
        return saved
    }

    /// Ticks a task off; one that repeats is due again instead. Either can
    /// be taken back for a few seconds.
    func complete(_ task: TaskItem) {
        change { try replica.completeTask(id: task.id, now: now(), today: Day.today) }
        guard let after = replica.task(id: task.id) else { return }
        let text: String
        if task.repeats != nil, let due = after.due {
            text = "Due again \(Day.when(due))."
        } else {
            text = "Done."
        }
        offerUndo(Undoable(what: .tick(task), text: text))
    }

    /// Shows what was done for a few seconds, with the way back.
    private func offerUndo(_ done: Undoable) {
        undoable = done
        forgetting?.cancel()
        forgetting = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled { self?.undoable = nil }
        }
    }

    /// Takes the last tick or deletion back.
    func undo() {
        guard let undoable else { return }
        forgetting?.cancel()
        self.undoable = nil
        switch undoable.what {
        case let .tick(before): change { try replica.untickTask(before: before, now: now()) }
        case let .trash(id): change { try replica.restoreTask(id: id, now: now()) }
        }
    }

    /// Makes a task that was ticked off one to do again.
    func reopen(_ id: String) {
        change { try replica.reopenTask(id: id, now: now()) }
    }

    /// Deleting: the task goes to the bin and stays there, unless it is
    /// taken back in the next few seconds.
    func trash(_ id: String) {
        change { try replica.trashTask(id: id, now: now()) }
        if bin.contains(where: { $0.id == id }) { offerUndo(Undoable(what: .trash(id), text: "In the bin.")) }
    }

    func restore(_ id: String) {
        change { try replica.restoreTask(id: id, now: now()) }
    }

    /// The only thing that deletes for good.
    func emptyBin() {
        change { _ = try replica.emptyTaskBin(now: now()) }
    }

    /// Makes a list, without an id, or gives that one another name. Throws
    /// what the core refuses, in words.
    @discardableResult
    func saveList(_ id: String?, _ name: String) throws -> String {
        let saved = try replica.saveTaskList(id: id, name: name, now: now())
        stored()
        return saved
    }

    /// Deletes a list; its tasks go to the bin.
    func deleteList(_ id: String) {
        change { _ = try replica.deleteTaskList(id: id, now: now()) }
    }

    /// Every task that is not in the bin, done or not, as JSON. Nothing in it
    /// is encrypted.
    func exportJson() -> Data {
        Data(replica.exportTasksJson().utf8)
    }

    /// How many tasks that copy holds.
    var exportCount: Int {
        ([""] + lists.map(\.id)).reduce(replica.tasksOpen().count) { $0 + replica.tasksDoneIn(list: $1).count }
    }

    override func refresh() {
        super.refresh()
        today = Day.today
        lists = (try? replica.taskLists(today: today)) ?? []
        due = (try? replica.tasksDue(today: today)) ?? []
        upcoming = (try? replica.tasksUpcoming(today: today)) ?? []
        inboxCount = ((try? replica.tasksIn(list: "", today: today)) ?? []).count
        bin = replica.taskBin()
    }

    /// Only what touched a task is this app's to say.
    override func synced(_ outcome: SyncOutcome) {
        if !outcome.taskNotice.isEmpty { notice = outcome.taskNotice }
    }
}

/// "1 task", "3 tasks".
func howManyTasks(_ count: some BinaryInteger) -> String {
    "\(count) task\(count == 1 ? "" : "s")"
}

/// What the core says, as a sentence.
func sentence(_ error: Error) -> String {
    let text = words(error)
    return text.hasSuffix(".") ? text : text.prefix(1).uppercased() + text.dropFirst() + "."
}
