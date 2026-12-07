// The contacts on this device: the same replica and sync as the notes app
// (notes.js), with what the core knows about contacts on top.

import { read_vcards } from '../core/mysync_core.js'
import { core } from '../api.js'
import { Synced } from '../sync.js'

/** Reads a vCard file; fails with the reason when it is not one. */
export const readVcards = (bytes) => core(() => read_vcards(bytes))

export class Contacts extends Synced {
  /** Every contact that is not in the bin, by name; with `text`, those a search finds. */
  contacts(text = '') {
    return JSON.parse(text.trim() ? this.replica.find_contacts(text) : this.replica.contacts())
  }

  contactBin() {
    return JSON.parse(this.replica.contact_bin())
  }

  contact(id) {
    const contact = id && this.replica.contact(id)
    return contact ? JSON.parse(contact) : null
  }

  /**
   * Writes a contact, a new one without `id`; `typed` is `{ given, family,
   * middle, nickname, company, job, phones, emails, websites, addresses, birthday,
   * notes }`. Says which contact it is.
   */
  saveContact(id, typed) {
    const saved = core(() => this.replica.save_contact(id || '', JSON.stringify(typed), Date.now()))
    this.changed()
    return saved
  }

  /** Says that a contact is the user's own card, or no longer is. One at most is; it leads the list. */
  setMyContact(id, mine) {
    core(() => this.replica.set_my_contact(id, mine, Date.now()))
    this.changed()
  }

  /** Deleting a contact: it goes to the bin, where it stays until restored or the bin is emptied. */
  trashContact(id) {
    this.replica.trash_contact(id, Date.now())
    this.changed()
  }

  restoreContact(id) {
    this.replica.restore_contact(id, Date.now())
    this.changed()
  }

  /** Deletes the contacts in the bin for good. Returns how many went. */
  emptyContactBin() {
    const gone = this.replica.empty_contact_bin(Date.now())
    this.changed()
    return gone
  }

  /** Every version of a contact the server has, newest first. */
  contactHistory(id) {
    return this.versions(id, (answer) => this.link.contact_history(this.replica, id, answer))
  }

  /** Puts a contact back the way a version from its history had it. */
  revertContact(id, version) {
    core(() => this.replica.revert_contact(id, JSON.stringify(version), Date.now()))
    this.changed()
  }

  /** What importing a file the core has read would do: `{ headline, facts, fresh, action }`. */
  contactImportSummary(file) {
    return JSON.parse(this.replica.contact_import_summary(file))
  }

  /** Takes in the contacts of a file that are not here yet. Returns how many were added. */
  importContacts(file) {
    const added = this.replica.import_contacts(file, Date.now())
    if (added) this.changed()
    return added
  }

  /** Every contact as a vCard file; nothing in it is encrypted. */
  exportVcf() {
    return this.replica.export_contacts_vcf()
  }
}
