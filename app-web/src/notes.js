// The notes on this device: a thin wrapper around the core's replica that
// stores what the core asks to have stored and runs the sync.

import { Replica } from './core/mysync_core.js'
import { api } from './api.js'

export { cleanTag } from './tags.js'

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

  list() {
    return JSON.parse(this.replica.list())
      .filter((item) => item.content.type === 'note')
      .map(toNote)
      .sort((a, b) => b.updatedAt - a.updatedAt)
  }

  get(id) {
    const item = this.replica.get(id)
    return item ? toNote(JSON.parse(item)) : null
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

  /** The saved searches, by name. Each is an encrypted item, synced like a note. */
  views() {
    return JSON.parse(this.replica.list())
      .filter((item) => item.content.type === 'view')
      .map((item) => ({ id: item.id, name: String(item.content.fields.name ?? ''), query: String(item.content.fields.query ?? '') }))
      .sort((a, b) => a.name.localeCompare(b.name) || a.id.localeCompare(b.id))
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
    const counts = new Map()
    for (const note of this.list()) for (const tag of note.tags) counts.set(tag, (counts.get(tag) || 0) + 1)
    return [...counts].sort(([a], [b]) => a.localeCompare(b)).map(([tag, count]) => ({ tag, count }))
  }

  remove(id) {
    this.replica.delete(id, Date.now())
    this.changed()
  }

  /** Every version of a note the server has, newest first. */
  async history(id) {
    const revisions = JSON.parse(await api(this.session.server, 'GET', `/v1/items/${id}/revisions`, { token: this.session.token }))
    return revisions.map((revision) => {
      let note = null
      if (!revision.deleted) {
        try {
          note = toNote({ id, content: JSON.parse(this.replica.decrypt(id, revision.blob)), dirty: false })
        } catch {}
      }
      return { rev: revision.rev, at: revision.created_at, deleted: revision.deleted, note }
    })
  }

  /** The notes whose text links to this note. */
  linkingTo(id) {
    return this.list().filter((note) => note.id !== id && note.text.includes(`[[${id}]]`))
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
      const request = this.replica.begin_sync()
      let response
      try {
        response = await api(this.session.server, 'POST', '/v1/sync', { token: this.session.token, body: request })
      } catch (error) {
        // Nothing is lost: every change stays marked as unsent.
        this.replica.abort_sync()
        if (error.status === 401) {
          this.emit('signedout')
          return
        }
        this.connection = error.status === 0 ? 'offline' : 'error'
        this.problem = error.message
        return
      }
      // Anything typed while the request was under way belongs to the merge.
      this.flush()
      const outcome = JSON.parse(this.replica.finish_sync(response))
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

function toNote(item) {
  const { text = '', title = '', tags } = item.content.fields
  return {
    id: item.id,
    text,
    /** What the user typed as the title; may be empty. */
    ownTitle: title,
    /** What to show as the title. */
    title: title.trim() || 'Untitled',
    untitled: !title.trim(),
    /** The beginning of the text, on one line, for the list. */
    preview: text.replace(/\s+/g, ' ').trim().slice(0, 120),
    tags: Array.isArray(tags) ? tags.filter((tag) => typeof tag === 'string') : [],
    createdAt: item.content.created_at,
    updatedAt: item.content.updated_at,
    conflictOf: item.content.conflict_of ?? null,
    unsent: item.dirty,
  }
}
