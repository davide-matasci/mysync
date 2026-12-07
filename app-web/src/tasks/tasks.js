// The tasks on this device: the same replica and sync as the notes app
// (notes.js), with what the core knows about tasks on top.

import { core } from '../api.js'
import { Synced } from '../sync.js'

const two = (n) => String(n).padStart(2, '0')

/** The day as the core writes it, `2026-03-31`, where the user is. */
export const dayOf = (date) => `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}`

export const today = () => dayOf(new Date())

const noon = (day) => {
  const [year, month, date] = day.split('-').map(Number)
  return new Date(year, month - 1, date, 12)
}

/** A day in words: "Today", "Tomorrow", "Yesterday", else "Tue 31 Mar", with the year when it is another. */
export function dayText(day, now = today()) {
  const days = Math.round((noon(day) - noon(now)) / 86400000)
  if (days === 0) return 'Today'
  if (days === 1) return 'Tomorrow'
  if (days === -1) return 'Yesterday'
  const options = { weekday: 'short', day: 'numeric', month: 'short' }
  if (day.slice(0, 4) !== now.slice(0, 4)) options.year = 'numeric'
  return noon(day).toLocaleDateString(undefined, options)
}

/** The same inside a sentence: "today", "tomorrow", "on Tue 31 Mar". */
export function whenText(day, now = today()) {
  const text = dayText(day, now)
  return /^(Today|Tomorrow|Yesterday)$/.test(text) ? text.toLowerCase() : `on ${text}`
}

export class Tasks extends Synced {
  task(id) {
    const task = id && this.replica.task(id)
    return task ? JSON.parse(task) : null
  }

  /** The lists, by name: `[{ id, name, open }]`, `open` being how many are to do today. The inbox is not one of them. */
  lists() {
    return JSON.parse(this.replica.task_lists(today()))
  }

  /** What is to do in a list today, the soonest first; the inbox is `''`. A task that shows from a later day is not among it. */
  tasksIn(list) {
    return JSON.parse(this.replica.tasks_in(list, today()))
  }

  /** The tasks of a list that show from a later day, the first to show first. */
  laterIn(list) {
    return JSON.parse(this.replica.tasks_later_in(list, today()))
  }

  doneIn(list) {
    return JSON.parse(this.replica.tasks_done_in(list))
  }

  /** Everything for today: due today or overdue, or showing from today or a day before. */
  due() {
    return JSON.parse(this.replica.tasks_due(today()))
  }

  /** Everything that comes after today: what shows from a later day, and what is due on one. */
  upcoming() {
    return JSON.parse(this.replica.tasks_upcoming(today()))
  }

  bin() {
    return JSON.parse(this.replica.task_bin())
  }

  /** Everything still to do, whichever list it is in and whether it shows yet or not, by title. */
  open() {
    return JSON.parse(this.replica.tasks_open()).sort((a, b) => a.title.localeCompare(b.title))
  }

  /**
   * Writes a task, a new one without `id`; `typed` is `{ title, notes, list, due, from, repeat, after }`.
   * `from` is the day it shows from, `''` for none; without it the day stays as it is.
   * `after` is the ids of the tasks it waits for; without it they stay as they are.
   */
  saveTask(id, typed) {
    const saved = core(() => this.replica.save_task(id || '', JSON.stringify(typed), Date.now()))
    this.changed()
    return saved
  }

  /** Ticks a task off; one that repeats is due again instead. */
  complete(id) {
    this.replica.complete_task(id, Date.now(), today())
    this.changed()
  }

  /** Takes a tick back; `before` is the task as it was. */
  untick(before) {
    this.replica.untick_task(before.id, before.due || '', before.lastDone || '', before.from || '', Date.now())
    this.changed()
  }

  reopen(id) {
    this.replica.reopen_task(id, Date.now())
    this.changed()
  }

  trashTask(id) {
    this.replica.trash_task(id, Date.now())
    this.changed()
  }

  restoreTask(id) {
    this.replica.restore_task(id, Date.now())
    this.changed()
  }

  /** Deletes the tasks in the bin for good. Returns how many went. */
  emptyBin() {
    const gone = this.replica.empty_task_bin(Date.now())
    this.changed()
    return gone
  }

  /** Makes a list, without `id`, or gives that one another name. */
  saveList(id, name) {
    const saved = core(() => this.replica.save_task_list(id || '', name, Date.now()))
    this.changed()
    return saved
  }

  /** Every task that is not in the bin, done or not, as JSON. Nothing in it is encrypted. */
  exportJson() {
    return this.replica.export_tasks_json()
  }

  /** Deletes a list; its tasks go to the bin. Returns how many. */
  deleteList(id) {
    const binned = this.replica.delete_task_list(id, Date.now())
    this.changed()
    return binned
  }
}
