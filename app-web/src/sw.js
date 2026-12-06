// Keeps a copy of the app in the browser, so that it opens with no
// connection. Only the app's own files pass through here: the notes are in
// the browser's database already, and requests to the server are left alone.
//
// The build fills in BUILD and FILES; the page comes first in FILES.
const BUILD = '__BUILD__'
const FILES = ['__FILES__']

const cache = `mysync-${BUILD}`
const page = new URL('./', self.location).href
// The account page is no use without the server; it is left to the network.
const account = new URL('account/', self.location).href
const kept = new Set(FILES.map((file) => new URL(file, self.location).href))

// A new version fetches all of its files before it takes over, so the copy
// is always of one version, never a mix of two.
self.addEventListener('install', (event) => {
  event.waitUntil(
    (async () => {
      const store = await caches.open(cache)
      await store.addAll(FILES.map((file) => new Request(file, { cache: 'reload' })))
      await self.skipWaiting()
    })(),
  )
})

self.addEventListener('activate', (event) => {
  event.waitUntil(
    (async () => {
      for (const name of await caches.keys()) {
        if (name.startsWith('mysync-') && name !== cache) await caches.delete(name)
      }
      await self.clients.claim()
    })(),
  )
})

self.addEventListener('fetch', (event) => {
  const { request } = event
  if (request.method !== 'GET') return
  if (request.url.startsWith(account)) return
  if (request.mode === 'navigate') event.respondWith(openPage(request))
  else if (kept.has(request.url)) event.respondWith(keptFile(request))
})

// The page comes from the network when there is one, so that reloading
// brings the newest version; the copy is for when there is none, or when it
// does not answer in time.
async function openPage(request) {
  const copy = await caches.match(page, { cacheName: cache })
  try {
    const fresh = await fetch(request.url, { signal: AbortSignal.timeout(4000) })
    if (fresh.ok || !copy) return fresh
  } catch (error) {
    if (!copy) throw error
  }
  return copy
}

// Every other file has its content in its name (or never changes), so the
// copy is as good as the network's.
async function keptFile(request) {
  return (await caches.match(request.url, { cacheName: cache })) || fetch(request)
}
