// The notes on this device: a thin wrapper around the core's replica that
// stores what the core asks to have stored and runs the sync.

import { Replica, Session, clean_tag, describe_query } from './core/mysync_core.js'
import { core, send } from './api.js'

/** Tidies a tag as typed: lower case, no leading #, no commas. */
export const cleanTag = (text) => clean_tag(text)

/** A search from the form: `{ description, blank }`. */
export const describeQuery = (query) => JSON.parse(describe_query(JSON.stringify(query)))

const EDIT_SYNC_DELAY = 1500
const IDLE_SYNC_INTERVAL = 20000

export const DEFAULT_SETTINGS = {
  /** Let the browser check spelling, autocorrect and capitalise while typing. */
  typingAssistance: true,
}

export class Notes extends EventTarget {
  /** @param {{ session: object, records: object, stored: Array }} options */
  constructor({ session, records, stored }) {
    super()
    this.session = session
    this.records = records
    /** The session as the core holds it: writes the requests and reads the answers. */
    this.link = new Session(JSON.stringify(session))
    this.replica = new Replica(session.masterKey, JSON.stringify(stored))
    this.syncing = false
    this.again = false
    this.timer = null
    /** 'ok' | 'offline' | 'error' */
    this.connection = 'ok'
    this.problem = ''
    this.writes = Promise.resolve()
    /** Set by the interface: writes the editor's text into the replica. */
    this.flush = () => {}
    this.stopped = false
  }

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

  get unsent() {
    return this.replica.unsent()
  }

  create(text = '') {
    const id = this.replica.create('note', JSON.stringify({ text }), Date.now())
    this.changed()
    return id
  }

  /** Changes some of a note's fields: `{ title, text, tags }`. */
  patch(id, changes) {
    const item = this.replica.get(id)
    if (!item) return
    const fields = { ...JSON.parse(item).content.fields, ...changes }
    if (this.replica.update(id, JSON.stringify(fields), Date.now())) this.changed()
  }

  /**
   * The account's settings: one encrypted item, synced like a note. Should
   * two devices each have created one, the older is the one that counts.
   */
  settingsItem() {
    const items = JSON.parse(this.replica.list()).filter((item) => item.content.type === 'settings')
    items.sort((a, b) => a.content.created_at - b.content.created_at || a.id.localeCompare(b.id))
    return items[0] ?? null
  }

  settings() {
    return { ...DEFAULT_SETTINGS, ...this.settingsItem()?.content.fields }
  }

  setSetting(name, value) {
    const item = this.settingsItem()
    if (item) this.replica.update(item.id, JSON.stringify({ ...item.content.fields, [name]: value }), Date.now())
    else this.replica.create('settings', JSON.stringify({ [name]: value }), Date.now())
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
    const fields = JSON.stringify({ name, query })
    if (id && this.replica.get(id)) this.replica.update(id, fields, Date.now())
    else id = this.replica.create('view', fields, Date.now())
    this.changed()
    return id
  }

  /** Where the imported notes came from, one entry each. */
  sources() {
    return JSON.parse(this.replica.list()).filter((item) => item.content.type === 'note' && item.content.fields.source).map((item) => item.content.fields.source)
  }

  /**
   * Takes in notes read from another app's export (see import.js). A note
   * imported before is left alone, so the same file can be imported twice.
   * Returns how many were added.
   */
  importNotes(incoming) {
    const have = new Map()
    for (const item of JSON.parse(this.replica.list())) {
      if (item.content.type === 'note' && item.content.fields.source) have.set(item.content.fields.source, item.id)
    }
    // First an empty note each, so that every link has an id to point to.
    const fresh = incoming.filter((note) => !have.has(note.source))
    for (const note of fresh) have.set(note.source, this.replica.create('note', '{}', note.createdAt))
    for (const note of fresh) {
      const fields = { title: note.title, text: note.text((source) => have.get(source) ?? null), tags: note.tags, source: note.source }
      this.replica.update(have.get(note.source), JSON.stringify(fields), Math.max(note.updatedAt, note.createdAt))
    }
    if (fresh.length) this.changed()
    return fresh.length
  }

  /** Every tag in use, with the number of notes that carry it. */
  tags() {
    return JSON.parse(this.replica.tags())
  }

  /** Deletes an item for good; notes go through `trash` instead. */
  remove(id) {
    this.replica.delete(id, Date.now())
    this.changed()
  }

  /** Every version of a note the server has, newest first. */
  async history(id) {
    const answer = await send(this.link.history_request(id))
    return JSON.parse(core(() => this.link.history(this.replica, id, answer)))
  }

  /** The notes whose text links to this note. */
  linkingTo(id) {
    return JSON.parse(this.replica.linking_to(id))
  }

  /**
   * Links were first written with the target's title, [[Title]]. This turns
   * those that name an existing note into links by id. Runs when the notes
   * are opened; it can go once no such link is left anywhere.
   */
  convertTitleLinks() {
    const notes = this.list()
    const byTitle = new Map()
    for (const note of [...notes].reverse()) if (!note.untitled) byTitle.set(note.ownTitle.trim().toLowerCase(), note.id)
    for (const note of notes) {
      const text = note.text.replace(/\[\[([^\[\]\n]+)\]\]/g, (whole, title) => {
        const id = byTitle.get(title.trim().toLowerCase())
        return id ? `[[${id}]]` : whole
      })
      if (text !== note.text) this.patch(note.id, { text })
    }
  }

  changed() {
    this.persist()
    this.emit('change')
    this.syncSoon(EDIT_SYNC_DELAY)
  }

  /** Stores what the core wants stored, one batch after another. */
  persist() {
    const ops = JSON.parse(this.replica.drain_persist())
    if (!ops.length) return this.writes
    this.writes = this.writes
      .then(() => this.records.apply(ops))
      .catch((error) => {
        this.connection = 'error'
        this.problem = `Changes cannot be saved in this browser (${error?.message || error}).`
        this.emit('status')
      })
    return this.writes
  }

  start() {
    const wake = () => document.visibilityState === 'visible' && this.syncSoon(0)
    document.addEventListener('visibilitychange', wake)
    window.addEventListener('online', wake)
    const interval = setInterval(wake, IDLE_SYNC_INTERVAL)
    this.stop = () => {
      this.stopped = true
      clearTimeout(this.timer)
      clearInterval(interval)
      document.removeEventListener('visibilitychange', wake)
      window.removeEventListener('online', wake)
    }
    this.syncSoon(0)
  }

  syncSoon(delay) {
    if (this.stopped) return
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.syncNow(), delay)
  }

  async syncNow() {
    if (this.stopped) return
    if (this.syncing) {
      this.again = true
      return
    }
    this.syncing = true
    this.emit('status')
    try {
      this.flush()
      const response = await send(core(() => this.link.sync_request(this.replica)))
      // Anything typed while the request was under way belongs to the merge.
      this.flush()
      let outcome
      try {
        outcome = JSON.parse(core(() => this.link.finish_sync(this.replica, response)))
      } catch (error) {
        // Nothing is lost: every change stays marked as unsent.
        if (error.status === 401) {
          this.emit('signedout')
          return
        }
        this.connection = error.unreachable ? 'offline' : 'error'
        this.problem = error.message
        return
      }
      await this.persist()
      if (this.connection !== 'error' || !this.problem.startsWith('Changes cannot be saved')) {
        this.connection = 'ok'
        this.problem = ''
      }
      if (outcome.more_to_push) this.again = true
      this.emit('synced', outcome)
    } catch (error) {
      this.connection = 'error'
      this.problem = String(error?.message || error)
    } finally {
      this.syncing = false
      this.emit('status')
      if (this.again) {
        this.again = false
        this.syncSoon(0)
      }
    }
  }

  emit(type, detail) {
    this.dispatchEvent(new CustomEvent(type, { detail }))
  }
}
