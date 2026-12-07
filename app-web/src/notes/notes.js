// The notes on this device: a thin wrapper around the core's replica that
// stores what the core asks to have stored and runs the sync.

import { clean_tag, describe_query } from '../core/mysync_core.js'
import { core } from '../api.js'
import { Synced } from '../sync.js'

/** Tidies a tag as typed: lower case, no leading #, no commas. */
export const cleanTag = (text) => clean_tag(text)

/** A search from the form: `{ description, blank }`. */
export const describeQuery = (query) => JSON.parse(describe_query(JSON.stringify(query)))

export class Notes extends Synced {
  /** The notes in the bin, the most recently binned first. */
  bin() {
    return JSON.parse(this.replica.bin())
  }

  /** Deleting a note: it goes to the bin, where it stays until restored or the bin is emptied. */
  trash(id) {
    this.replica.trash(id, Date.now())
    this.changed()
  }

  restore(id) {
    this.replica.restore(id, Date.now())
    this.changed()
  }

  /** The same for several notes at once; each gives back how many notes it reached. */
  trashAll(ids) {
    return this.several(() => this.replica.trash_all(JSON.stringify(ids), Date.now()))
  }

  restoreAll(ids) {
    return this.several(() => this.replica.restore_all(JSON.stringify(ids), Date.now()))
  }

  /** Adds a tag to the notes, or takes it off them. */
  tagAll(ids, tag, add) {
    return this.several(() => this.replica.tag_all(JSON.stringify(ids), tag, add, Date.now()))
  }

  several(change) {
    const reached = change()
    if (reached) this.changed()
    return reached
  }

  /** Deletes what is in the bin for good. Returns how many notes went. */
  emptyBin() {
    const gone = this.replica.empty_bin(Date.now())
    this.changed()
    return gone
  }

  /** Every note that is not in the bin, the most recently changed first. */
  list() {
    return JSON.parse(this.replica.notes())
  }

  get(id) {
    const note = this.replica.note(id)
    return note ? JSON.parse(note) : null
  }

  /** The ids of the notes a search finds. */
  matching(query) {
    return new Set(JSON.parse(this.replica.matching(JSON.stringify(query))))
  }

  /** A new note; gives back its id. */
  create({ title = '', text = '', tags = [] } = {}) {
    const id = core(() => this.replica.create_note(title, text, JSON.stringify(tags), Date.now()))
    this.changed()
    return id
  }

  /** Changes some of a note: `{ title, text, tags }`; what is left out stays. */
  patch(id, changes) {
    if (core(() => this.replica.edit_note(id, JSON.stringify(changes), Date.now()))) this.changed()
  }

  /** The account's settings, the same on every device: `{ typingAssistance }`. */
  settings() {
    return JSON.parse(this.replica.settings())
  }

  setSetting(name, value) {
    this.replica.set_setting(name, JSON.stringify(value), Date.now())
    this.changed()
  }

  /**
   * The saved searches, by name: `{ id, name, query, description, count }`.
   * Each is an encrypted item, synced like a note; `query` is null when it cannot be read.
   */
  views() {
    return JSON.parse(this.replica.views())
  }

  /** Saves a search under a name; `id` names the view to change. `query` is JSON text. */
  saveView(id, name, query) {
    const saved = core(() => this.replica.save_view(id || '', name, query, Date.now()))
    this.changed()
    return saved
  }

  /** Deletes a view for good; notes go through `trash` instead. */
  deleteView(id) {
    core(() => this.replica.delete_view(id, Date.now()))
    this.changed()
  }

  /** What importing a backup the core has read would do: `{ headline, facts, fresh, action }`. */
  importSummary(backup) {
    return JSON.parse(this.replica.import_summary(backup))
  }

  /**
   * Takes in the notes of a backup. A note imported before is left alone, so
   * the same file can be imported twice. Returns how many were added.
   */
  importNotes(backup) {
    const added = this.replica.import_notes(backup)
    if (added) this.changed()
    return added
  }

  /** Every tag in use, with the number of notes that carry it. */
  tags() {
    return JSON.parse(this.replica.tags())
  }

  /** Every version of a note the server has, newest first. */
  history(id) {
    return this.versions(id, (answer) => this.link.history(this.replica, id, answer))
  }

  /** The notes whose text links to this note. */
  linkingTo(id) {
    return JSON.parse(this.replica.linking_to(id))
  }

  /**
   * Links first written with the target's title, [[Title]], become links by
   * id. Runs when the notes are opened; the core says which and how.
   */
  convertTitleLinks() {
    if (core(() => this.replica.convert_title_links(Date.now()))) this.changed()
  }
}
