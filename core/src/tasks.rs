//! Tasks: things to do, in lists, some of them coming round again.
//!
//! A task and a list are encrypted items like a note, each of its own kind,
//! so the notes and the vault never see one. What a task is, when a repeating
//! one is due next and what two devices ticking it off at once come to are
//! decided here, once.
//!
//! A day is written `2026-03-31`. The core has no clock and no time zone:
//! the app says what today is where the user is.

use crate::merge::Fields;
use crate::notes::TRASHED;
use crate::replica::{Content, ItemView};
use crate::{Error, Replica, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeSet;

const TASK: &str = "task";
const LIST: &str = "list";
const DUE: &str = "due";
const DONE: &str = "done";
const LAST_DONE: &str = "last_done";
const REPEAT: &str = "repeat";

/// Whether an item of this kind is the tasks app's.
pub(crate) fn is_theirs(kind: &str) -> bool {
    kind == TASK || kind == LIST
}

/// The fields of which the later value is the right one when two devices
/// changed them at once. Ticking a task off on both must not leave two of
/// it: it is done as of the later moment, and due on the later day.
pub(crate) fn later(kind: &str) -> &'static [&'static str] {
    if kind == TASK {
        &[DUE, DONE, LAST_DONE]
    } else {
        &[]
    }
}

/// A day of the calendar.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
struct Day {
    year: i64,
    month: i64,
    day: i64,
}

fn month_length(year: i64, month: i64) -> i64 {
    match month {
        4 | 6 | 9 | 11 => 30,
        2 if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) => 29,
        2 => 28,
        _ => 31,
    }
}

impl Day {
    /// Reads `2026-03-31`, and nothing else.
    fn parse(text: &str) -> Option<Day> {
        let bytes = text.as_bytes();
        let shaped = bytes.len() == 10
            && bytes.iter().enumerate().all(|(at, b)| if at == 4 || at == 7 { *b == b'-' } else { b.is_ascii_digit() });
        if !shaped {
            return None;
        }
        let number = |from: usize, to: usize| text[from..to].parse::<i64>().ok();
        let (year, month, day) = (number(0, 4)?, number(5, 7)?, number(8, 10)?);
        let real = year >= 1 && (1..=12).contains(&month) && day >= 1 && day <= month_length(year, month);
        real.then_some(Day { year, month, day })
    }

    /// Days since the first of January 1970.
    fn number(self) -> i64 {
        let year = if self.month <= 2 { self.year - 1 } else { self.year };
        let era = year.div_euclid(400);
        let year_of_era = year - era * 400;
        let month = if self.month > 2 { self.month - 3 } else { self.month + 9 };
        let day_of_year = (153 * month + 2) / 5 + self.day - 1;
        era * 146_097 + year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year - 719_468
    }

    fn numbered(number: i64) -> Day {
        let shifted = number + 719_468;
        let era = shifted.div_euclid(146_097);
        let day_of_era = shifted - era * 146_097;
        let year_of_era = (day_of_era - day_of_era / 1460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
        let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
        let month = (5 * day_of_year + 2) / 153;
        let day = day_of_year - (153 * month + 2) / 5 + 1;
        let month = if month < 10 { month + 3 } else { month - 9 };
        Day { year: year_of_era + era * 400 + i64::from(month <= 2), month, day }
    }

    fn months(self) -> i64 {
        self.year * 12 + self.month - 1
    }

    /// So many months on, on the same day of the month; in a month too
    /// short for that, on its last day.
    fn months_on(self, months: i64) -> Day {
        let months = self.months() + months;
        let (year, month) = (months.div_euclid(12), months.rem_euclid(12) + 1);
        Day { year, month, day: self.day.min(month_length(year, month)) }
    }

    fn text(self) -> String {
        format!("{:04}-{:02}-{:02}", self.year, self.month, self.day)
    }
}

fn day(text: &str) -> Result<Day> {
    Day::parse(text).ok_or_else(|| Error::Refused(format!("“{text}” is not a day; one is written like 2026-03-31")))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Unit {
    Day,
    Week,
    Month,
    Year,
}

/// How a task comes round again.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Repeat {
    /// Every so many days, weeks, months or years.
    pub every: u32,
    pub unit: Unit,
    /// Counted from the day it was last done, and not from the day it was
    /// due: three months after the filter was changed, whenever that was.
    #[serde(default)]
    pub after_done: bool,
}

impl Repeat {
    fn read(value: &Value) -> Option<Repeat> {
        let unit = serde_json::from_value(value.get("unit")?.clone()).ok()?;
        let every = u32::try_from(value.get("every")?.as_u64()?).ok().filter(|every| (1..=999).contains(every))?;
        Some(Repeat { every, unit, after_done: value.get("after_done").and_then(Value::as_bool).unwrap_or(false) })
    }

    /// The days or the months from one time to the next.
    fn step(self) -> (i64, bool) {
        let every = i64::from(self.every);
        match self.unit {
            Unit::Day => (every, false),
            Unit::Week => (every * 7, false),
            Unit::Month => (every, true),
            Unit::Year => (every * 12, true),
        }
    }

    /// The first time after `after`, of the times that start at `start`.
    /// Monthly from the 31st is the last day of a shorter month, and the
    /// 31st again in the next long one.
    fn next(self, start: Day, after: Day) -> Day {
        let (step, months) = self.step();
        if !months {
            let times = (after.number() - start.number()).div_euclid(step) + 1;
            return Day::numbered(start.number() + times * step);
        }
        let mut times = (after.months() - start.months()).div_euclid(step) - 1;
        loop {
            let at = start.months_on(times * step);
            if at > after {
                return at;
            }
            times += 1;
        }
    }

    /// In words: "Every 2 weeks", "Every month, after it is done".
    pub fn text(self) -> String {
        let unit = match self.unit {
            Unit::Day => "day",
            Unit::Week => "week",
            Unit::Month => "month",
            Unit::Year => "year",
        };
        let every = if self.every == 1 { format!("Every {unit}") } else { format!("Every {} {unit}s", self.every) };
        if self.after_done {
            format!("{every}, after it is done")
        } else {
            every
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Task {
    pub id: String,
    pub title: String,
    pub notes: String,
    /// The id of its list; empty in the inbox, where a task without a list
    /// is, and one whose list is gone.
    pub list: String,
    /// The day it is due, if it has one.
    pub due: Option<String>,
    pub repeat: Option<Repeat>,
    /// The same in words; empty when it does not repeat.
    pub repeat_text: String,
    /// When it was ticked off. A repeating task is never done: ticking it
    /// off moves it to the next time.
    pub done_at: Option<i64>,
    /// The day a repeating task was last ticked off.
    pub last_done: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
    /// Set on a conflict copy: the id of the task it collided with.
    pub conflict_of: Option<String>,
    /// Not yet on the server.
    pub unsent: bool,
    /// Set while the task is in the bin: when it was put there.
    pub trashed_at: Option<i64>,
}

impl Task {
    fn of(item: &ItemView, lists: &BTreeSet<String>) -> Task {
        let content: &Content = &item.content;
        let string = |name: &str| content.fields.get(name).and_then(Value::as_str).unwrap_or_default().to_string();
        let a_day = |name: &str| Some(string(name)).filter(|text| Day::parse(text).is_some());
        let repeat = content.fields.get(REPEAT).and_then(Repeat::read);
        Task {
            id: item.id.clone(),
            title: string("title"),
            notes: string("notes"),
            list: Some(string("list")).filter(|list| lists.contains(list)).unwrap_or_default(),
            due: a_day(DUE),
            repeat_text: repeat.map(Repeat::text).unwrap_or_default(),
            repeat,
            done_at: content.fields.get(DONE).and_then(Value::as_i64),
            last_done: a_day(LAST_DONE),
            created_at: content.created_at,
            updated_at: content.updated_at,
            conflict_of: content.conflict_of.clone(),
            unsent: item.dirty,
            trashed_at: content.fields.get(TRASHED).and_then(Value::as_i64),
        }
    }

    fn open(&self) -> bool {
        self.done_at.is_none() && self.trashed_at.is_none()
    }
}

/// A list of tasks.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TaskList {
    pub id: String,
    pub name: String,
    /// How many tasks in it are still to do.
    pub open: usize,
}

/// What a person fills in for a task.
#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct Typed {
    pub title: String,
    pub notes: String,
    /// The id of a list; empty for the inbox.
    pub list: String,
    /// A day, or empty for none.
    pub due: String,
    pub repeat: Option<Repeat>,
}

/// A task as a copy of all tasks holds it: what a person can read, and what
/// it takes to make the same task again.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ExportedTask {
    id: String,
    title: String,
    notes: String,
    due: Option<String>,
    repeat: Option<ExportedRepeat>,
    /// When it was ticked off, like `2024-06-06T07:08:10.000Z`.
    done: Option<String>,
    last_done: Option<String>,
    created: String,
    updated: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ExportedRepeat {
    every: u32,
    unit: Unit,
    after_done: bool,
    /// The day its times are counted from.
    start: Option<String>,
}

#[derive(Serialize)]
struct ExportedList {
    id: String,
    name: String,
    tasks: Vec<ExportedTask>,
}

#[derive(Serialize)]
struct Exported {
    format: &'static str,
    version: u32,
    inbox: Vec<ExportedTask>,
    lists: Vec<ExportedList>,
}

/// The soonest first, those without a day last; the older first among equals.
fn in_order(mut tasks: Vec<Task>) -> Vec<Task> {
    tasks.sort_by(|a, b| {
        (a.due.is_none(), &a.due, a.created_at, &a.id).cmp(&(b.due.is_none(), &b.due, b.created_at, &b.id))
    });
    tasks
}

impl Replica {
    fn list_items(&self) -> Vec<ItemView> {
        self.list().into_iter().filter(|item| item.content.kind == LIST).collect()
    }

    fn every_task(&self) -> Vec<Task> {
        let items = self.list();
        let lists: BTreeSet<String> =
            items.iter().filter(|item| item.content.kind == LIST).map(|item| item.id.clone()).collect();
        items.iter().filter(|item| item.content.kind == TASK).map(|item| Task::of(item, &lists)).collect()
    }

    fn open_tasks(&self) -> Vec<Task> {
        self.every_task().into_iter().filter(Task::open).collect()
    }

    fn task_fields(&self, id: &str) -> Result<Fields> {
        Ok(self.get(id).filter(|item| item.content.kind == TASK).ok_or(Error::NotFound(id.into()))?.content.fields)
    }

    pub fn task(&self, id: &str) -> Option<Task> {
        self.every_task().into_iter().find(|task| task.id == id)
    }

    /// The lists, by name. The inbox is not one of them: it is always there.
    pub fn task_lists(&self) -> Vec<TaskList> {
        let open = self.open_tasks();
        let mut lists: Vec<TaskList> = self
            .list_items()
            .iter()
            .map(|item| TaskList {
                name: item.content.fields.get("name").and_then(Value::as_str).unwrap_or_default().to_string(),
                open: open.iter().filter(|task| task.list == item.id).count(),
                id: item.id.clone(),
            })
            .collect();
        lists.sort_by(|a, b| (a.name.to_lowercase(), &a.id).cmp(&(b.name.to_lowercase(), &b.id)));
        lists
    }

    /// What is still to do in a list, the soonest first; the inbox is `""`.
    pub fn tasks_in(&self, list: &str) -> Vec<Task> {
        in_order(self.open_tasks().into_iter().filter(|task| task.list == list).collect())
    }

    /// What was ticked off in a list, the most recent first.
    pub fn tasks_done_in(&self, list: &str) -> Vec<Task> {
        let mut done: Vec<Task> = self
            .every_task()
            .into_iter()
            .filter(|task| task.list == list && task.done_at.is_some() && task.trashed_at.is_none())
            .collect();
        done.sort_by_key(|task| std::cmp::Reverse(task.done_at));
        done
    }

    /// Everything due today or overdue, whichever list it is in.
    pub fn tasks_due(&self, today: &str) -> Result<Vec<Task>> {
        let today = day(today)?.text();
        Ok(in_order(
            self.open_tasks().into_iter().filter(|task| task.due.as_ref().is_some_and(|due| *due <= today)).collect(),
        ))
    }

    /// Everything due after today, the soonest first.
    pub fn tasks_upcoming(&self, today: &str) -> Result<Vec<Task>> {
        let today = day(today)?.text();
        Ok(in_order(
            self.open_tasks().into_iter().filter(|task| task.due.as_ref().is_some_and(|due| *due > today)).collect(),
        ))
    }

    /// The tasks in the bin, the most recently binned first.
    pub fn task_bin(&self) -> Vec<Task> {
        let mut bin: Vec<Task> = self.every_task().into_iter().filter(|task| task.trashed_at.is_some()).collect();
        bin.sort_by_key(|task| std::cmp::Reverse(task.trashed_at));
        bin
    }

    /// Writes a task: a new one without `id`, else that one changed. Fields
    /// a later version of an app may have added are kept. Says which task it is.
    pub fn save_task(&mut self, id: Option<&str>, typed: &Typed, now: i64) -> Result<String> {
        let mut fields = match id {
            Some(id) => self.task_fields(id)?,
            None => Fields::new(),
        };
        let title = typed.title.split_whitespace().collect::<Vec<_>>().join(" ");
        if title.is_empty() {
            return Err(Error::Refused("a task needs a title".into()));
        }
        let due = typed.due.trim();
        let due = if due.is_empty() { None } else { Some(day(due)?) };
        if let Some(repeat) = typed.repeat {
            if !(1..=999).contains(&repeat.every) {
                return Err(Error::Refused("a task repeats every 1 to 999 days, weeks, months or years".into()));
            }
            if due.is_none() {
                return Err(Error::Refused("a task that repeats needs a day to start from".into()));
            }
        }
        // A list that was deleted on another device meanwhile: the inbox.
        let list = if self.list_items().iter().any(|item| item.id == typed.list) { typed.list.as_str() } else { "" };

        // The times of a repeating task are counted from the day that was
        // typed, which stays where it is while the due day moves on.
        let was = fields.get(REPEAT).cloned().unwrap_or(Value::Null);
        let same_times = typed.repeat.is_some()
            && Repeat::read(&was) == typed.repeat
            && fields.get(DUE).and_then(Value::as_str).and_then(Day::parse) == due
            && was.get("start").and_then(Value::as_str).and_then(Day::parse).is_some();
        match (typed.repeat, due) {
            (Some(repeat), Some(due)) if !same_times => {
                let stored = json!({ "every": repeat.every, "unit": repeat.unit, "after_done": repeat.after_done, "start": due.text() });
                fields.insert(REPEAT.into(), stored);
            }
            (Some(_), _) => {}
            (None, _) => {
                fields.remove(REPEAT);
            }
        }
        if typed.repeat.is_some() {
            fields.remove(DONE);
        }
        fields.insert("title".into(), title.into());
        fields.insert("notes".into(), typed.notes.trim_end().into());
        fields.insert("list".into(), list.into());
        match due {
            Some(due) => fields.insert(DUE.into(), due.text().into()),
            None => fields.remove(DUE),
        };
        match id {
            Some(id) => self.update(id, fields, now).map(|_| id.to_string()),
            None => self.create(TASK, fields, now),
        }
    }

    /// Ticks a task off. One that repeats is due again instead: at its next
    /// time after today, however many it missed, or so long after today when
    /// it counts from the day it is done.
    pub fn complete_task(&mut self, id: &str, now: i64, today: &str) -> Result<()> {
        let today = day(today)?;
        let mut fields = self.task_fields(id)?;
        match fields.get(REPEAT).and_then(Repeat::read) {
            Some(repeat) => {
                let due = fields.get(DUE).and_then(Value::as_str).and_then(Day::parse).unwrap_or(today);
                let start = fields[REPEAT].get("start").and_then(Value::as_str).and_then(Day::parse).unwrap_or(due);
                let next =
                    if repeat.after_done { repeat.next(today, today) } else { repeat.next(start, due.max(today)) };
                fields.insert(DUE.into(), next.text().into());
                fields.insert(LAST_DONE.into(), today.text().into());
            }
            None if fields.contains_key(DONE) => return Ok(()),
            None => {
                fields.insert(DONE.into(), now.into());
            }
        }
        self.update(id, fields, now).map(|_| ())
    }

    /// Takes a tick back: the task is to do again, due on the day it was due
    /// before and last done when it was then (empty for never). The days a
    /// repeating task's times are counted from stay as they are.
    pub fn untick_task(&mut self, id: &str, due: &str, last_done: &str, now: i64) -> Result<()> {
        let mut fields = self.task_fields(id)?;
        fields.remove(DONE);
        for (name, text) in [(DUE, due), (LAST_DONE, last_done)] {
            if text.is_empty() {
                fields.remove(name);
            } else {
                fields.insert(name.into(), day(text)?.text().into());
            }
        }
        self.update(id, fields, now).map(|_| ())
    }

    /// Makes a task that was ticked off one to do again.
    pub fn reopen_task(&mut self, id: &str, now: i64) -> Result<()> {
        let mut fields = self.task_fields(id)?;
        fields.remove(DONE);
        self.update(id, fields, now).map(|_| ())
    }

    /// Deleting a task puts it in the bin, on every device; it stays there
    /// until it is restored or the bin is emptied.
    pub fn trash_task(&mut self, id: &str, now: i64) -> Result<()> {
        let mut fields = self.task_fields(id)?;
        fields.insert(TRASHED.into(), now.into());
        self.update(id, fields, now).map(|_| ())
    }

    /// Takes a task back out of the bin; into the inbox if its list is gone.
    pub fn restore_task(&mut self, id: &str, now: i64) -> Result<()> {
        let mut fields = self.task_fields(id)?;
        fields.remove(TRASHED);
        self.update(id, fields, now).map(|_| ())
    }

    /// Deletes the tasks in the bin for good. Notes and logins in their
    /// bins are not touched.
    pub fn empty_task_bin(&mut self, now: i64) -> Result<usize> {
        let bin = self.task_bin();
        for task in &bin {
            self.delete(&task.id, now)?;
        }
        Ok(bin.len())
    }

    /// Makes a list, without `id`, or gives that one another name. Says which list it is.
    pub fn save_task_list(&mut self, id: Option<&str>, name: &str, now: i64) -> Result<String> {
        let name = name.split_whitespace().collect::<Vec<_>>().join(" ");
        if name.is_empty() {
            return Err(Error::Refused("a list needs a name".into()));
        }
        let taken = |list: &TaskList| Some(list.id.as_str()) != id && list.name.to_lowercase() == name.to_lowercase();
        if self.task_lists().iter().any(taken) {
            return Err(Error::Refused(format!("there is a list called “{name}” already")));
        }
        match id {
            Some(id) => {
                let item = self.get(id).filter(|item| item.content.kind == LIST).ok_or(Error::NotFound(id.into()))?;
                let mut fields = item.content.fields;
                fields.insert("name".into(), name.into());
                self.update(id, fields, now).map(|_| id.to_string())
            }
            None => self.create(LIST, json!({ "name": name }).as_object().cloned().unwrap_or_default(), now),
        }
    }

    /// Deletes a list. Its tasks go to the bin, done or not; says how many.
    /// One restored from there, or added to the list on another device
    /// meanwhile, is in the inbox.
    pub fn delete_task_list(&mut self, id: &str, now: i64) -> Result<usize> {
        self.get(id).filter(|item| item.content.kind == LIST).ok_or(Error::NotFound(id.into()))?;
        let inside: Vec<Task> =
            self.every_task().into_iter().filter(|task| task.list == id && task.trashed_at.is_none()).collect();
        for task in &inside {
            self.trash_task(&task.id, now)?;
        }
        self.delete(id, now)?;
        Ok(inside.len())
    }

    /// Every task that is not in the bin, done or not, as JSON: the inbox,
    /// then each list with its tasks, those still to do first. Nothing in it
    /// is encrypted.
    pub fn export_tasks_json(&self) -> String {
        let tasks_of = |list: &str| -> Vec<ExportedTask> {
            let tasks = self.tasks_in(list).into_iter().chain(self.tasks_done_in(list));
            tasks
                .map(|task| {
                    let stored = self.get(&task.id).and_then(|item| item.content.fields.get(REPEAT).cloned());
                    let start = stored.as_ref().and_then(|repeat| repeat.get("start")).and_then(Value::as_str);
                    ExportedTask {
                        repeat: task.repeat.map(|repeat| ExportedRepeat {
                            every: repeat.every,
                            unit: repeat.unit,
                            after_done: repeat.after_done,
                            start: start.filter(|day| Day::parse(day).is_some()).map(String::from),
                        }),
                        id: task.id,
                        title: task.title,
                        notes: task.notes,
                        due: task.due,
                        done: task.done_at.map(crate::export::iso),
                        last_done: task.last_done,
                        created: crate::export::iso(task.created_at),
                        updated: crate::export::iso(task.updated_at),
                    }
                })
                .collect()
        };
        let exported = Exported {
            format: "mytasks",
            version: 1,
            inbox: tasks_of(""),
            lists: self
                .task_lists()
                .into_iter()
                .map(|list| ExportedList { tasks: tasks_of(&list.id), id: list.id, name: list.name })
                .collect(),
        };
        // Plain structs of strings and numbers: there is nothing in them JSON cannot say.
        serde_json::to_string_pretty(&exported).unwrap_or_default() + "\n"
    }

    /// What to tell the user of the tasks about a sync; empty when nothing.
    /// Only what touched a task or a list is theirs to say.
    pub fn task_sync_notice(&self, outcome: &crate::SyncOutcome) -> String {
        let ours = |id: &String| self.get(id).is_some_and(|item| is_theirs(&item.content.kind));
        if outcome.conflicts.iter().any(|c| ours(&c.id) || ours(&c.copy_id)) {
            "A task was changed on two devices at once. Both versions were kept; look for “Conflict copy”.".into()
        } else if outcome.refused.iter().any(ours) {
            "The server offered a deletion or an older version of a task that did not come from your devices. Your version was kept.".into()
        } else {
            crate::notes::rolled_back_notice(outcome)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::crypto;
    use crate::replica::testing::MemoryServer;

    const KEY: crypto::Key = [7; 32];

    fn replica() -> Replica {
        Replica::load(crypto::generate_key().unwrap(), std::iter::empty()).unwrap()
    }

    fn typed(title: &str, due: &str) -> Typed {
        Typed { title: title.into(), due: due.into(), ..Typed::default() }
    }

    fn every(every: u32, unit: Unit) -> Option<Repeat> {
        Some(Repeat { every, unit, after_done: false })
    }

    fn repeating(title: &str, due: &str, repeat: Option<Repeat>) -> Typed {
        Typed { repeat, ..typed(title, due) }
    }

    fn titles(tasks: &[Task]) -> Vec<&str> {
        tasks.iter().map(|task| task.title.as_str()).collect()
    }

    fn due(replica: &Replica, id: &str) -> String {
        replica.task(id).unwrap().due.unwrap()
    }

    fn sync(replica: &mut Replica, server: &mut MemoryServer) -> crate::SyncOutcome {
        loop {
            let request = replica.begin_sync().unwrap();
            let outcome = replica.finish_sync(&server.sync(&request)).unwrap();
            if !outcome.more {
                return outcome;
            }
        }
    }

    #[test]
    fn days_are_read_and_counted() {
        for bad in
            ["", "2026-3-31", "2026-02-30", "2025-02-29", "2026-13-01", "2026-00-10", "31-03-2026", "2026-03-31 "]
        {
            assert_eq!(Day::parse(bad), None, "{bad}");
        }
        assert_eq!(Day::parse("1970-01-01").unwrap().number(), 0);
        assert_eq!(Day::parse("2000-03-01").unwrap().number(), 11_017);
        for text in ["1970-01-01", "1999-12-31", "2024-02-29", "2026-12-06", "2100-03-01"] {
            let day = Day::parse(text).unwrap();
            assert_eq!(Day::numbered(day.number()).text(), text);
            assert_eq!(Day::numbered(day.number() + 1).number(), day.number() + 1);
        }
        let end = Day::parse("2026-01-31").unwrap();
        assert_eq!(end.months_on(1).text(), "2026-02-28");
        assert_eq!(end.months_on(2).text(), "2026-03-31");
        assert_eq!(end.months_on(-2).text(), "2025-11-30");
        assert_eq!(Day::parse("2024-02-29").unwrap().months_on(12).text(), "2025-02-28");
    }

    #[test]
    fn a_task_is_written_and_read() {
        let mut replica = replica();
        let home = replica.save_task_list(None, "  Home ", 1).unwrap();
        let id = replica
            .save_task(
                None,
                &Typed {
                    title: " Call\nthe  plumber ".into(),
                    notes: "about the tap\n".into(),
                    list: home.clone(),
                    ..typed("", "2026-03-02")
                },
                2,
            )
            .unwrap();
        let task = replica.task(&id).unwrap();
        assert_eq!((task.title.as_str(), task.notes.as_str()), ("Call the plumber", "about the tap"));
        assert_eq!(
            (task.list.as_str(), task.due.as_deref(), task.repeat, task.done_at),
            (home.as_str(), Some("2026-03-02"), None, None)
        );
        assert_eq!(replica.task_lists(), [TaskList { id: home.clone(), name: "Home".into(), open: 1 }]);

        // What is refused, in words fit to show.
        let refused = |replica: &mut Replica, typed: Typed| match replica.save_task(None, &typed, 3) {
            Err(Error::Refused(why)) => why,
            other => panic!("{other:?}"),
        };
        assert_eq!(refused(&mut replica, typed("  ", "")), "a task needs a title");
        assert!(refused(&mut replica, typed("x", "tomorrow")).contains("is not a day"));
        assert!(refused(&mut replica, repeating("x", "", every(1, Unit::Week))).contains("needs a day"));
        assert!(refused(&mut replica, repeating("x", "2026-01-01", every(0, Unit::Week))).contains("1 to 999"));
        assert!(matches!(replica.save_task_list(None, "home", 3), Err(Error::Refused(_))));
        assert!(matches!(replica.save_task_list(None, " ", 3), Err(Error::Refused(_))));
        assert_eq!(replica.save_task_list(Some(&home), "House", 3).unwrap(), home);

        // Fields a later version of an app added are kept.
        let mut fields = replica.get(&id).unwrap().content.fields;
        fields.insert("colour".into(), "red".into());
        replica.update(&id, fields, 4).unwrap();
        replica.save_task(Some(&id), &typed("Call the plumber", ""), 5).unwrap();
        let fields = replica.get(&id).unwrap().content.fields;
        assert_eq!(
            (fields["colour"].as_str(), fields.get("due"), fields["list"].as_str()),
            (Some("red"), None, Some(""))
        );
    }

    #[test]
    fn tasks_are_shown_by_list_and_by_day() {
        let mut replica = replica();
        let home = replica.save_task_list(None, "Home", 1).unwrap();
        let add = |replica: &mut Replica, title: &str, due: &str, list: &str, now: i64| {
            replica.save_task(None, &Typed { list: list.into(), ..typed(title, due) }, now).unwrap()
        };
        add(&mut replica, "someday", "", "", 1);
        add(&mut replica, "late", "2026-03-01", &home, 2);
        let today = add(&mut replica, "today", "2026-03-10", "", 3);
        add(&mut replica, "today too", "2026-03-10", &home, 4);
        add(&mut replica, "soon", "2026-03-11", "", 5);
        add(&mut replica, "later", "2026-04-01", &home, 6);

        assert_eq!(titles(&replica.tasks_due("2026-03-10").unwrap()), ["late", "today", "today too"]);
        assert_eq!(titles(&replica.tasks_upcoming("2026-03-10").unwrap()), ["soon", "later"]);
        assert_eq!(titles(&replica.tasks_in("")), ["today", "soon", "someday"]);
        assert_eq!(titles(&replica.tasks_in(&home)), ["late", "today too", "later"]);
        assert!(replica.tasks_due("10 March").is_err());

        // Done: out of what is to do, and back.
        replica.complete_task(&today, 20, "2026-03-10").unwrap();
        replica.complete_task(&today, 25, "2026-03-11").unwrap();
        assert_eq!(replica.task(&today).unwrap().done_at, Some(20), "ticked off once");
        assert_eq!(titles(&replica.tasks_due("2026-03-10").unwrap()), ["late", "today too"]);
        assert_eq!(titles(&replica.tasks_done_in("")), ["today"]);
        assert_eq!(replica.task_lists()[0].open, 3);
        replica.reopen_task(&today, 30).unwrap();
        assert!(replica.tasks_done_in("").is_empty());
        assert_eq!(titles(&replica.tasks_in("")), ["today", "soon", "someday"]);
    }

    #[test]
    fn a_repeating_task_is_due_again_when_it_is_ticked_off() {
        let mut replica = replica();
        let mut tick = |typed: Typed, days: &[&str]| -> Vec<String> {
            let id = replica.save_task(None, &typed, 1).unwrap();
            days.iter()
                .map(|today| {
                    replica.complete_task(&id, 2, today).unwrap();
                    let task = replica.task(&id).unwrap();
                    assert_eq!((task.done_at, task.last_done.as_deref()), (None, Some(*today)));
                    task.due.unwrap()
                })
                .collect()
        };
        // On the day, early, late, and three weeks late: the next Monday after.
        let weekly = repeating("bins", "2026-03-02", every(1, Unit::Week));
        assert_eq!(
            tick(weekly.clone(), &["2026-03-02", "2026-03-05", "2026-03-18", "2026-04-13"]),
            ["2026-03-09", "2026-03-16", "2026-03-23", "2026-04-20"]
        );
        assert_eq!(tick(weekly, &["2026-02-27"]), ["2026-03-09"], "done early, the time it was done for is over");
        assert_eq!(
            tick(repeating("water", "2026-03-02", every(3, Unit::Day)), &["2026-03-02", "2026-03-09"]),
            ["2026-03-05", "2026-03-11"]
        );
        // The 31st is the last day of a shorter month and the 31st again after it.
        assert_eq!(
            tick(
                repeating("rent", "2026-01-31", every(1, Unit::Month)),
                &["2026-01-31", "2026-02-27", "2026-03-31", "2026-07-01"]
            ),
            ["2026-02-28", "2026-03-31", "2026-04-30", "2026-07-31"]
        );
        assert_eq!(
            tick(repeating("leap", "2024-02-29", every(1, Unit::Year)), &["2024-02-29", "2025-03-01", "2027-06-01"]),
            ["2025-02-28", "2026-02-28", "2028-02-29"]
        );
        assert_eq!(tick(repeating("tax", "2026-03-15", every(2, Unit::Year)), &["2026-03-01"]), ["2028-03-15"]);
        // Counted from the day it is done, whenever it was due.
        let after = |every, unit| Some(Repeat { every, unit, after_done: true });
        assert_eq!(
            tick(repeating("filter", "2026-01-10", after(3, Unit::Month)), &["2026-01-02", "2026-11-30"]),
            ["2026-04-02", "2027-02-28"]
        );
        assert_eq!(tick(repeating("sheets", "2026-01-10", after(2, Unit::Week)), &["2026-01-20"]), ["2026-02-03"]);
    }

    #[test]
    fn the_times_are_counted_from_the_day_that_was_typed() {
        let mut replica = replica();
        let monthly = every(1, Unit::Month);
        let id = replica.save_task(None, &repeating("rent", "2026-01-31", monthly), 1).unwrap();
        replica.complete_task(&id, 2, "2026-01-31").unwrap();
        // Another title, the day as it is now: still the 31st after February.
        replica.save_task(Some(&id), &repeating("the rent", "2026-02-28", monthly), 3).unwrap();
        replica.complete_task(&id, 4, "2026-02-28").unwrap();
        assert_eq!(due(&replica, &id), "2026-03-31");
        // Another day typed: counted from that one.
        replica.save_task(Some(&id), &repeating("the rent", "2026-04-05", monthly), 5).unwrap();
        replica.complete_task(&id, 6, "2026-04-05").unwrap();
        assert_eq!(due(&replica, &id), "2026-05-05");
        // Another rhythm: counted from the day it is due now.
        replica.save_task(Some(&id), &repeating("the rent", "2026-05-05", every(2, Unit::Week)), 7).unwrap();
        replica.complete_task(&id, 8, "2026-05-05").unwrap();
        assert_eq!(due(&replica, &id), "2026-05-19");

        let task = replica.task(&id).unwrap();
        assert_eq!((task.repeat_text.as_str(), task.last_done.as_deref()), ("Every 2 weeks", Some("2026-05-05")));
        assert_eq!(Repeat { every: 1, unit: Unit::Month, after_done: true }.text(), "Every month, after it is done");
        // A tick taken back: due when it was, and still counted from the 5th.
        replica.complete_task(&id, 8, "2026-05-20").unwrap();
        assert_eq!(due(&replica, &id), "2026-06-02");
        replica.untick_task(&id, "2026-05-19", "2026-05-05", 8).unwrap();
        let task = replica.task(&id).unwrap();
        assert_eq!((task.due.as_deref(), task.last_done.as_deref()), (Some("2026-05-19"), Some("2026-05-05")));
        assert!(replica.untick_task(&id, "soon", "", 8).is_err());

        // No longer repeating: ticked off like any other. Repeating again: to do again.
        replica.save_task(Some(&id), &typed("the rent", "2026-05-19"), 9).unwrap();
        replica.complete_task(&id, 10, "2026-05-19").unwrap();
        assert_eq!(replica.task(&id).unwrap().done_at, Some(10));
        replica.save_task(Some(&id), &repeating("the rent", "2026-06-01", monthly), 11).unwrap();
        assert_eq!(replica.task(&id).unwrap().done_at, None);
    }

    #[test]
    fn two_devices_ticking_a_task_off_leave_one_task() {
        let (mut server, mut a, mut b) = (MemoryServer::default(), Replica::new(KEY), Replica::new(KEY));
        let after = Some(Repeat { every: 1, unit: Unit::Week, after_done: true });
        let once = a.save_task(None, &typed("once", "2026-03-02"), 1).unwrap();
        let weekly = a.save_task(None, &repeating("weekly", "2026-03-02", every(1, Unit::Week)), 1).unwrap();
        let counted = a.save_task(None, &repeating("counted", "2026-03-02", after), 1).unwrap();
        sync(&mut a, &mut server);
        sync(&mut b, &mut server);

        // Ticked off on both, a day apart, and one renamed here meanwhile.
        for (replica, now, today) in [(&mut a, 10, "2026-03-08"), (&mut b, 20, "2026-03-09")] {
            for id in [&once, &weekly, &counted] {
                replica.complete_task(id, now, today).unwrap();
            }
        }
        a.save_task(Some(&once), &typed("once only", "2026-03-02"), 11).unwrap();
        sync(&mut a, &mut server);
        let outcome = sync(&mut b, &mut server);
        assert!(outcome.conflicts.is_empty() && b.task_sync_notice(&outcome).is_empty());
        sync(&mut a, &mut server);
        for replica in [&a, &b] {
            assert_eq!(replica.every_task().len(), 3);
            let task = replica.task(&once).unwrap();
            assert_eq!((task.title.as_str(), task.done_at), ("once only", Some(20)));
            assert_eq!(due(replica, &weekly), "2026-03-16", "the later of the two next times");
            let task = replica.task(&counted).unwrap();
            assert_eq!((task.due.as_deref(), task.last_done.as_deref()), (Some("2026-03-16"), Some("2026-03-09")));
        }
    }

    #[test]
    fn a_deleted_list_leaves_its_tasks_in_the_bin_and_newcomers_in_the_inbox() {
        let (mut server, mut a, mut b) = (MemoryServer::default(), Replica::new(KEY), Replica::new(KEY));
        let home = a.save_task_list(None, "Home", 1).unwrap();
        let in_home = |title: &str| Typed { list: home.clone(), ..typed(title, "") };
        let old = a.save_task(None, &in_home("old"), 1).unwrap();
        let done = a.save_task(None, &in_home("done"), 1).unwrap();
        a.complete_task(&done, 2, "2026-03-02").unwrap();
        a.save_task(None, &typed("elsewhere", ""), 1).unwrap();
        sync(&mut a, &mut server);
        sync(&mut b, &mut server);

        assert_eq!(a.delete_task_list(&home, 10).unwrap(), 2);
        b.save_task(None, &in_home("new there"), 11).unwrap();
        sync(&mut a, &mut server);
        sync(&mut b, &mut server);
        sync(&mut a, &mut server);
        for replica in [&a, &b] {
            assert!(replica.task_lists().is_empty());
            assert_eq!(titles(&replica.tasks_in("")), ["elsewhere", "new there"]);
            assert_eq!(replica.task_bin().len(), 2);
        }
        // Back out of the bin, it is in the inbox; the bin is emptied for good.
        a.restore_task(&old, 20).unwrap();
        assert_eq!(a.task(&old).unwrap().list, "");
        assert_eq!(a.empty_task_bin(21).unwrap(), 1);
        assert!(a.task(&done).is_none());
        // A list that is gone is not one a task can be put in.
        let id = a.save_task(None, &in_home("late"), 22).unwrap();
        assert_eq!(a.get(&id).unwrap().content.fields["list"], "");
    }

    #[test]
    fn all_tasks_are_exported_as_json_but_for_the_bin() {
        let mut replica = replica();
        assert_eq!(
            serde_json::from_str::<Value>(&replica.export_tasks_json()).unwrap(),
            json!({ "format": "mytasks", "version": 1, "inbox": [], "lists": [] })
        );
        let home = replica.save_task_list(None, "Home", 1).unwrap();
        replica.save_task_list(None, "Empty", 1).unwrap();
        let rent = Typed { list: home.clone(), notes: "to the landlord".into(), ..typed("rent", "2026-01-31") };
        let rent =
            replica.save_task(None, &Typed { repeat: every(1, Unit::Month), ..rent }, 1_704_153_600_000).unwrap();
        replica.complete_task(&rent, 1_717_657_690_000, "2026-01-31").unwrap();
        let paint = replica.save_task(None, &Typed { list: home.clone(), ..typed("paint", "") }, 2).unwrap();
        replica.complete_task(&paint, 1_717_657_690_000, "2026-02-01").unwrap();
        let someday = replica.save_task(None, &typed("someday", ""), 3).unwrap();
        let binned = replica.save_task(None, &typed("thrown away", ""), 4).unwrap();
        replica.trash_task(&binned, 5).unwrap();

        let text = replica.export_tasks_json();
        assert!(
            text.starts_with("{\n  \"format\": \"mytasks\",\n  \"version\": 1,\n  \"inbox\": [")
                && text.ends_with("}\n")
        );
        let plain = |id: &str, title: &str, done: Value, created: &str, updated: &str| {
            json!({
                "id": id, "title": title, "notes": "", "due": null, "repeat": null, "done": done, "lastDone": null,
                "created": created, "updated": updated,
            })
        };
        let expected = json!({
            "format": "mytasks",
            "version": 1,
            "inbox": [plain(&someday, "someday", Value::Null, "1970-01-01T00:00:00.003Z", "1970-01-01T00:00:00.003Z")],
            "lists": [
                { "id": replica.task_lists()[0].id, "name": "Empty", "tasks": [] },
                { "id": home, "name": "Home", "tasks": [
                    {
                        "id": rent, "title": "rent", "notes": "to the landlord", "due": "2026-02-28",
                        "repeat": { "every": 1, "unit": "month", "afterDone": false, "start": "2026-01-31" },
                        "done": null, "lastDone": "2026-01-31",
                        "created": "2024-01-02T00:00:00.000Z", "updated": "2024-06-06T07:08:10.000Z",
                    },
                    plain(&paint, "paint", "2024-06-06T07:08:10.000Z".into(), "1970-01-01T00:00:00.002Z", "2024-06-06T07:08:10.000Z"),
                ] },
            ],
        });
        assert_eq!(serde_json::from_str::<Value>(&text).unwrap(), expected);
    }

    #[test]
    fn tasks_notes_and_logins_do_not_see_each_other() {
        use crate::replica::Conflict;
        let mut replica = replica();
        let note = replica.create_note("A note", "x", &[], 1).unwrap();
        let list = replica.save_task_list(None, "Home", 1).unwrap();
        let task = replica.save_task(None, &typed("A task", ""), 1).unwrap();
        assert_eq!(replica.notes().len(), 1);
        assert!(replica.logins().is_empty());
        assert_eq!(replica.every_task().len(), 1);
        assert!(replica.task(&note).is_none() && replica.task(&list).is_none());
        assert!(replica.trash_task(&note, 2).is_err() && replica.delete_task_list(&task, 2).is_err());
        assert!(replica.complete_task(&list, 2, "2026-03-02").is_err());

        // Each bin is emptied on its own.
        replica.trash(&note, 3).unwrap();
        replica.trash_task(&task, 3).unwrap();
        assert_eq!(replica.empty_bin(4).unwrap(), 1);
        assert_eq!(replica.task_bin().len(), 1);

        // And each app says only what is its own about a sync.
        let conflict = |id: &String| crate::SyncOutcome {
            conflicts: vec![Conflict { id: id.clone(), copy_id: id.clone() }],
            ..Default::default()
        };
        let said = |outcome: crate::SyncOutcome| {
            (
                replica.note_sync_notice(&outcome),
                replica.login_sync_notice(&outcome),
                replica.task_sync_notice(&outcome),
            )
        };
        let (notes, logins, tasks) = said(conflict(&task));
        assert!(notes.is_empty() && logins.is_empty() && tasks.starts_with("A task was changed on two devices"));
        let (notes, logins, tasks) = said(crate::SyncOutcome { refused: vec![list.clone()], ..Default::default() });
        assert!(notes.is_empty() && logins.is_empty() && tasks.contains("of a task that"));
        let (notes, _, tasks) = said(crate::SyncOutcome { server_rolled_back: true, ..Default::default() });
        assert!(notes == tasks && tasks.starts_with("The server had lost recent changes"));
    }
}
