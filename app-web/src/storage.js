// What this browser remembers: the session, and the encrypted records the
// core asks to have stored.
//
// The session is the whole site's: the notes, the vault and the account page
// are pages of one site, and signing in to one signs in to all.

const SESSION = 'mysync.session'

export function loadSession() {
  try {
    return JSON.parse(localStorage.getItem(SESSION))
  } catch {
    return null
  }
}

// The sign-in this page goes by, to tell its own changes from another page's.
let mine = loadSession()?.token

export function saveSession(session) {
  mine = session?.token
  localStorage.setItem(SESSION, JSON.stringify(session))
}

/**
 * Calls `changed` when another page of the site signs in or out; a page
 * hears nothing of what it stores itself.
 */
export function watchSession(changed) {
  addEventListener('storage', (event) => {
    if (event.key !== SESSION && event.key !== null) return
    if (loadSession()?.token !== mine) changed()
  })
}

// How many changes each app has that the server has not got yet, so that
// signing out anywhere on the site can say what would be lost.
const UNSENT = 'mysync.unsent.'
const unsentKnown = {}

export function setUnsent(app, count) {
  if (unsentKnown[app] === count) return
  unsentKnown[app] = count
  if (count) localStorage.setItem(UNSENT + app, String(count))
  else localStorage.removeItem(UNSENT + app)
}

export const unsentIn = (app) => Number(localStorage.getItem(UNSENT + app)) || 0

export function clearSession() {
  mine = undefined
  localStorage.removeItem(SESSION)
}

// Each app has a database of its own: the apps are pages of one site, and so
// share what the browser keeps, but each is a replica of its own.
const databaseName = ({ server, username }, app) => `${app}:${username}@${new URL(server).host}`

function request(req) {
  return new Promise((resolve, reject) => {
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error)
  })
}

export async function openRecords(session, app = 'mysync') {
  const open = indexedDB.open(databaseName(session, app), 1)
  open.onupgradeneeded = () => open.result.createObjectStore('records')
  const db = await request(open)
  // Signing out removes the database. A page that is still open, or asleep
  // in the background, must not hold that up.
  db.onversionchange = () => db.close()
  return {
    /** All records, as `[[key, value], ...]`. */
    async all() {
      const store = db.transaction('records').objectStore('records')
      const [keys, values] = await Promise.all([request(store.getAllKeys()), request(store.getAll())])
      return keys.map((key, i) => [key, values[i]])
    },
    /** Applies `[{key, value}]` in one transaction; a null value removes. */
    apply(ops) {
      return new Promise((resolve, reject) => {
        const tx = db.transaction('records', 'readwrite')
        const store = tx.objectStore('records')
        for (const { key, value } of ops) {
          if (value === null) store.delete(key)
          else store.put(value, key)
        }
        tx.oncomplete = () => resolve()
        tx.onerror = tx.onabort = () => reject(tx.error)
      })
    },
    close() {
      db.close()
    },
  }
}

export function deleteRecords(session, app = 'mysync') {
  return request(indexedDB.deleteDatabase(databaseName(session, app)))
}
