// What this browser remembers: the session, and the encrypted records the
// core asks to have stored.

const SESSION = 'mysync.session'

export function loadSession() {
  try {
    return JSON.parse(localStorage.getItem(SESSION))
  } catch {
    return null
  }
}

export function saveSession(session) {
  localStorage.setItem(SESSION, JSON.stringify(session))
}

export function clearSession() {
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
