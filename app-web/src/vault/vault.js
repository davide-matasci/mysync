// The logins on this device: the same replica and sync as the notes app
// (notes.js), with what the core knows about logins on top.

import { login_details, read_logins, totp_code, generate_password, generate_ssh_key } from '../core/mysync_core.js'
import { core } from '../api.js'
import { Synced } from '../sync.js'

/** The one-time code for a login's key right now: `{ code, secondsLeft, period }`, or null. */
export const totpCode = (key) => {
  const code = key && totp_code(key, Date.now())
  return code ? JSON.parse(code) : null
}

/** A random password; `options` is `{ length, upper, digits, symbols }`. */
export const generatePassword = (options) => generate_password(JSON.stringify(options))

/** A new Ed25519 pair of SSH keys, as OpenSSH writes them: `{ privateKey, publicKey }`; `comment` is what the public key says it is for. */
export const generateSshKey = (comment) => JSON.parse(core(() => generate_ssh_key(comment)))

/** The lines a new `card`, `identity` or `ssh` key has, all empty: `[{ key, label, value, secret, long }]`; none for a `login` or a `note`. */
export const loginDetails = (kind) => JSON.parse(login_details(kind))

/** Reads another password manager's file; fails with the reason when it is not one. */
export const readLogins = (bytes) => core(() => read_logins(bytes))

export class Vault extends Synced {
  /** Every login that is not in the bin, by name; with `text`, those a search finds. */
  logins(text = '') {
    return JSON.parse(text.trim() ? this.replica.find_logins(text) : this.replica.logins())
  }

  loginBin() {
    return JSON.parse(this.replica.login_bin())
  }

  login(id) {
    const login = id && this.replica.login(id)
    return login ? JSON.parse(login) : null
  }

  /** What looking through every login finds: `[{ id, title, about, summary, groups }]`, each group `{ title, detail, logins }`. Worked out here; nothing of it is sent. */
  reports() {
    return JSON.parse(this.replica.login_reports())
  }

  /** Writes a login, a new one without `id`; `typed` is `{ name, username, email, phone, password, url, totp, notes }`, with `kind` and `details` (`[{ key, value }]`) for a card, an identity or a note. */
  saveLogin(id, typed) {
    const saved = core(() => this.replica.save_login(id || '', JSON.stringify(typed), Date.now()))
    this.changed()
    return saved
  }

  /** Deleting a login: it goes to the bin, where it stays until restored or the bin is emptied. */
  trashLogin(id) {
    this.replica.trash_login(id, Date.now())
    this.changed()
  }

  restoreLogin(id) {
    this.replica.restore_login(id, Date.now())
    this.changed()
  }

  /** Deletes the logins in the bin for good. Returns how many went. */
  emptyLoginBin() {
    const gone = this.replica.empty_login_bin(Date.now())
    this.changed()
    return gone
  }

  /** Every version of a login the server has, newest first. */
  loginHistory(id) {
    return this.versions(id, (answer) => this.link.login_history(this.replica, id, answer))
  }

  /** Puts a login back the way a version from its history had it. */
  revertLogin(id, version) {
    core(() => this.replica.revert_login(id, JSON.stringify(version), Date.now()))
    this.changed()
  }

  /** What importing a file the core has read would do: `{ headline, facts, fresh, action }`. */
  loginImportSummary(file) {
    return JSON.parse(this.replica.login_import_summary(file))
  }

  /** Takes in the logins of a file that are not here yet. Returns how many were added. */
  importLogins(file) {
    const added = this.replica.import_logins(file, Date.now())
    if (added) this.changed()
    return added
  }

  /** Every login as a CSV file; nothing in it is encrypted. */
  exportCsv() {
    return this.replica.export_logins_csv()
  }
}
