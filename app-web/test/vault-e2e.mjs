// End-to-end test of the password vault: the notes app and the vault on two
// origins of their own, and a real server on a third, as in production.
//
//   cargo build -p mysync-server && sh scripts/build-web.sh
//   node app-web/test/vault-e2e.mjs
//
// Set SHOTS to a folder to keep screenshots.
import { spawn } from 'node:child_process'
import { createHmac } from 'node:crypto'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { extname, join, normalize } from 'node:path'
import assert from 'node:assert/strict'
import { chromium } from 'playwright'

const root = new URL('../..', import.meta.url).pathname
const port = 19000 + Math.floor(Math.random() * 900)
const api = `http://127.0.0.1:${port}`
const notesOrigin = `http://localhost:${port + 1000}`
const vaultOrigin = `http://localhost:${port + 2000}`
const dir = mkdtempSync(join(tmpdir(), 'mysync-vault-e2e-'))
const shots = process.env.SHOTS
const binary = process.env.MYSYNC_BIN || join(root, 'target/debug/mysync')

const types = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.wasm': 'application/wasm', '.svg': 'image/svg+xml', '.png': 'image/png', '.webmanifest': 'application/manifest+json' }
// Set to cut the web apps' hosts off, as when there is no connection.
let webDown = false
const serve = (folder, origin) =>
  createServer((request, response) => {
    if (webDown) return request.socket.destroy()
    const path = normalize(new URL(request.url, origin).pathname).replace(/^\/$/, '/index.html')
    try {
      const body = readFileSync(join(root, 'app-web', folder, path))
      response.writeHead(200, { 'content-type': types[extname(path)] || 'application/octet-stream' }).end(body)
    } catch {
      response.writeHead(404).end()
    }
  }).listen(Number(new URL(origin).port), '127.0.0.1')
const webs = [serve('dist', notesOrigin), serve('dist-vault', vaultOrigin)]

const server = spawn(binary, [], {
  env: { ...process.env, MYSYNC_LISTEN: `127.0.0.1:${port}`, MYSYNC_DATA: join(dir, 'db.sqlite'), MYSYNC_ORIGINS: `${notesOrigin},${vaultOrigin}` },
  stdio: ['ignore', 'inherit', 'inherit'],
})
for (let i = 0; ; i++) {
  try {
    if ((await fetch(`${api}/v1/health`)).ok) break
  } catch {}
  if (i > 100) throw new Error('the server did not start')
  await new Promise((r) => setTimeout(r, 100))
}

const browser = await chromium.launch()
const password = 'correct horse battery'
const eventually = async (check, what) => {
  let last
  for (let i = 0; i < 100; i++) {
    try {
      return await check()
    } catch (error) {
      last = error
      await new Promise((r) => setTimeout(r, 100))
    }
  }
  throw new Error(`${what}: ${last?.message}`)
}
// The code an authenticator shows for the key "12345678901234567890" (RFC 6238).
const KEY = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'
const codeAt = (ms) => {
  const counter = Buffer.alloc(8)
  counter.writeBigUInt64BE(BigInt(Math.floor(ms / 30000)))
  const hash = createHmac('sha1', '12345678901234567890').update(counter).digest()
  return String((hash.readUInt32BE(hash[19] & 15) & 0x7fffffff) % 1e6).padStart(6, '0')
}

async function device(name, origin) {
  const context = await browser.newContext({ viewport: { width: 1100, height: 700 }, acceptDownloads: true })
  await context.grantPermissions(['clipboard-read', 'clipboard-write'], { origin })
  const page = await context.newPage()
  page.on('pageerror', (error) => { throw new Error(`${name}: ${error.message}`) })
  page.on('console', (m) => m.type() === 'error' && !/Failed to load resource|ERR_INTERNET_DISCONNECTED/.test(m.text()) && console.error(`${name} console:`, m.text()))
  page.on('dialog', (dialog) => dialog.accept())
  await page.goto(origin)
  return { context, page }
}
const signIn = async (page) => {
  await page.getByLabel('Server').fill(api)
  await page.getByLabel('Username').fill('davide')
  await page.getByLabel('Password').fill(password)
  await page.getByRole('button', { name: 'Sign in' }).click()
  await page.locator('.sidebar').waitFor()
}
const unlock = async (page, with_ = password) => {
  await page.getByText('Locked.').waitFor()
  await page.getByLabel('Password').fill(with_)
  await page.getByRole('button', { name: 'Unlock' }).click()
}
// Waits until the server has everything this device changed.
const saved = async (page, app = 'myvault', store = 'vault') => {
  await page.evaluate(async ([app, store]) => {
    const records = window[app][store]
    for (let i = 0; i < 100 && (records.unsent || records.syncing); i++) {
      await records.syncNow()
      await new Promise((r) => setTimeout(r, 50))
    }
    if (records.unsent) throw new Error('changes were not sent')
  }, [app, store])
}
const sync = (page) => page.evaluate(() => window.myvault.vault.syncNow())
const logins = (page) => page.evaluate(() => window.myvault.vault.logins())
const titles = (page) => page.locator('.notes .title').allInnerTexts()
const field = (page, name) => page.locator(`form.edit [name=${name}]`)
const shot = async (page, name) => shots && page.screenshot({ path: join(shots, `vault-${name}.png`) })

try {
  // The account is made in the notes app, which also writes a note.
  const notes = await device('notes', notesOrigin)
  await notes.page.getByLabel('Server').fill(api)
  await notes.page.getByLabel('Server').blur()
  await notes.page.getByRole('button', { name: 'Create an account' }).click()
  await notes.page.getByLabel('Username').fill('davide')
  await notes.page.getByLabel('Password', { exact: true }).fill(password)
  await notes.page.getByLabel('Repeat password').fill(password)
  await notes.page.getByRole('button', { name: 'Create account' }).click()
  await notes.page.getByRole('button', { name: 'New note' }).first().click()
  await notes.page.locator('.cm-content').click()
  await notes.page.keyboard.type('a note, not a login')
  await saved(notes.page, 'mysync', 'notes')

  // The vault signs in to the same account, and sees no note.
  const a = await device('A', vaultOrigin)
  await shot(a.page, '1-sign-in')
  await signIn(a.page)
  await a.page.getByText('No logins yet.').waitFor()
  // What the browser keeps cannot open anything: the key is not in it.
  const masterKey = await notes.page.evaluate(() => JSON.parse(localStorage.getItem('mysync.session')).masterKey)
  const kept = await a.page.evaluate(() => JSON.stringify({ ...localStorage, ...sessionStorage }))
  assert.ok(masterKey && !kept.includes(masterKey) && !kept.includes(password), 'neither the key nor the password is kept')

  // A new login, with a made-up password and a key for one-time codes.
  await a.page.getByRole('button', { name: 'New login' }).first().click()
  await field(a.page, 'name').fill('Bank')
  await field(a.page, 'username').fill('ann')
  await a.page.getByRole('button', { name: 'Make one up' }).click()
  const made = await field(a.page, 'password').inputValue()
  assert.equal(made.length, 20)
  await field(a.page, 'url').fill('www.bank.example/login')
  await field(a.page, 'totp').fill('not a key!')
  await a.page.getByRole('button', { name: 'Save', exact: true }).click()
  await a.page.locator('form.edit .message', { hasText: 'The key for one-time codes cannot be read' }).waitFor()
  await shot(a.page, '2-edit')
  await field(a.page, 'totp').fill(KEY)
  await a.page.getByRole('button', { name: 'Save', exact: true }).click()
  await a.page.locator('.login h2', { hasText: 'Bank' }).waitFor()
  assert.deepEqual(await titles(a.page), ['Bank'])
  // The password is not shown until asked for; the code is the authenticator's.
  assert.ok(!(await a.page.locator('.login').innerText()).includes(made))
  const shown = (await a.page.locator('.value.code').innerText()).replace(' ', '')
  assert.ok([codeAt(Date.now()), codeAt(Date.now() - 30000)].includes(shown), `the code ${shown} is the one for now`)
  await a.page.getByRole('button', { name: 'Show', exact: true }).click()
  assert.ok((await a.page.locator('.login').innerText()).includes(made))
  assert.equal(await a.page.locator('.row a').getAttribute('href'), 'https://www.bank.example/login')
  await shot(a.page, '3-login')
  await a.page.getByRole('button', { name: 'Copy password' }).click()
  await a.page.getByText('Password copied. The clipboard is cleared in 30 seconds.').waitFor()
  assert.equal(await a.page.evaluate(() => navigator.clipboard.readText()), made)
  await saved(a.page)

  // The notes app, synced, still has one note and nothing else to show.
  await notes.page.evaluate(() => window.mysync.notes.syncNow())
  await eventually(async () => assert.equal(await notes.page.evaluate(() => window.mysync.notes.replica.logins()).then((json) => JSON.parse(json).length), 1), 'the login reaches the notes app’s replica')
  assert.equal(await notes.page.evaluate(() => window.mysync.notes.list().length), 1)
  assert.equal(await notes.page.locator('.notes .title').count(), 1)
  assert.equal(await a.page.evaluate(() => window.myvault.vault.list().length), 1, 'the note is in the vault’s replica too, unseen')

  // Locking: a wrong password does not open it, the right one does, with no server asked.
  await a.page.getByRole('button', { name: 'Lock', exact: true }).click()
  await unlock(a.page, 'wrong horse battery')
  await a.page.getByText('Wrong password.').waitFor()
  await shot(a.page, '4-locked')
  await unlock(a.page)
  await a.page.locator('.notes .title', { hasText: 'Bank' }).waitFor()

  // A second device gets the login and changes its password; the first has the history.
  const b = await device('B', vaultOrigin)
  await signIn(b.page)
  await b.page.locator('.notes .title', { hasText: 'Bank' }).click()
  await b.page.getByRole('button', { name: 'Edit', exact: true }).click()
  await field(b.page, 'password').fill('changed on B')
  await b.page.getByRole('button', { name: 'Save', exact: true }).click()
  await saved(b.page)
  await sync(a.page)
  await eventually(async () => assert.equal((await logins(a.page))[0].password, 'changed on B'), 'the change reaches A')
  await a.page.locator('.notes .title', { hasText: 'Bank' }).click()
  await a.page.getByRole('button', { name: 'History' }).click()
  await a.page.locator('.versions .what', { hasText: 'Changed: password' }).waitFor()
  await a.page.locator('.versions li', { hasText: 'Created' }).click()
  await shot(a.page, '5-history')
  await a.page.getByRole('button', { name: 'Restore this version' }).click()
  assert.equal((await logins(a.page))[0].password, made)

  // Deleting puts it in the bin, from where it comes back.
  await a.page.getByRole('button', { name: 'Delete', exact: true }).click()
  await a.page.getByText('No logins yet.').waitFor()
  await a.page.getByRole('button', { name: 'Bin (1)' }).click()
  await a.page.locator('.notes .title', { hasText: 'Bank' }).click()
  await a.page.getByRole('button', { name: 'Restore', exact: true }).click()
  assert.deepEqual(await titles(a.page), ['Bank'])

  // Another password manager's file comes in once, however often it is chosen.
  const file = { name: 'passwords.csv', mimeType: 'text/csv', buffer: Buffer.from('name,url,username,password,note\nShop,https://shop.example,ann,"p,w",\nMail,mail.example,ann@mail.example,secret,two\n') }
  for (const expected of ['Import 2 logins', 'Nothing new to import']) {
    await a.page.getByRole('button', { name: 'Settings' }).click()
    await a.page.getByLabel('File of logins').setInputFiles(file)
    const go = a.page.getByRole('button', { name: expected })
    await go.waitFor()
    if (await go.isEnabled()) await go.click()
    else await a.page.getByRole('button', { name: 'Close' }).click()
  }
  assert.deepEqual(await titles(a.page), ['Bank', 'Mail', 'Shop'])
  await a.page.getByLabel('Search logins').fill('shop')
  assert.deepEqual(await titles(a.page), ['Shop'])
  await a.page.getByLabel('Search logins').fill('secret')
  await a.page.getByText('No login matches.').waitFor()
  await a.page.getByLabel('Search logins').fill('')
  await shot(a.page, '6-list')

  // The export is a file other password managers read.
  await a.page.getByRole('button', { name: 'Settings' }).click()
  const [download] = await Promise.all([a.page.waitForEvent('download'), a.page.getByRole('button', { name: 'Export…' }).click()])
  const exported = readFileSync(await download.path(), 'utf8')
  assert.ok(exported.startsWith('folder,favorite,type,name,') && exported.includes(`www.bank.example/login,ann,${made.includes(',') || made.includes('"') ? '"' : ''}`) && exported.includes('"p,w"'), 'the export has the logins')
  await saved(a.page)

  // With no connection the vault still opens, unlocks and takes a new login.
  await a.page.evaluate(() => navigator.serviceWorker.ready)
  await eventually(async () => assert.ok(await a.page.evaluate(() => !!navigator.serviceWorker.controller)), 'the copy of the app is ready')
  webDown = true
  await a.context.setOffline(true)
  await a.page.reload()
  await unlock(a.page)
  await a.page.locator('.notes .title', { hasText: 'Bank' }).waitFor()
  await a.page.getByRole('button', { name: 'New login' }).first().click()
  await field(a.page, 'name').fill('Made offline')
  await field(a.page, 'password').fill('x')
  await a.page.getByRole('button', { name: 'Save', exact: true }).click()
  await a.page.locator('.status', { hasText: 'Offline — 1 change waiting' }).waitFor()

  // Left alone, the vault locks itself; what was being typed is kept.
  await a.page.getByRole('button', { name: 'New login' }).first().click()
  await field(a.page, 'name').fill('Half typed')
  await a.page.evaluate(() => { window.myvault.idle.since = 0 })
  await a.page.getByText('Locked after 5 minutes without use.').waitFor({ timeout: 15000 })
  await unlock(a.page)
  await a.page.locator('.notes .title', { hasText: 'Half typed' }).waitFor()
  assert.deepEqual(await titles(a.page), ['Bank', 'Half typed', 'Made offline', 'Mail', 'Shop'])
  webDown = false
  await a.context.setOffline(false)
  await saved(a.page)
  await sync(b.page)
  await eventually(async () => assert.equal((await logins(b.page)).length, 5), 'everything reaches B')

  if (shots) {
    // On a phone: the list, then the login alone.
    await a.page.setViewportSize({ width: 390, height: 760 })
    await shot(a.page, '7-phone-list')
    await a.page.locator('.notes .title', { hasText: 'Bank' }).click()
    await shot(a.page, '8-phone-login')
  }

  // Installable: the page names a manifest, and the manifest an icon.
  const manifest = await (await fetch(`${vaultOrigin}/manifest.webmanifest`)).json()
  assert.equal(manifest.name, 'myvault')
  assert.equal((await fetch(`${vaultOrigin}/${manifest.icons[1].src}`)).status, 200)

  // Signing out leaves nothing of the account's data in the browser.
  await b.page.getByRole('button', { name: 'Settings' }).click()
  await b.page.getByRole('button', { name: 'Sign out' }).click()
  await b.page.getByRole('button', { name: 'Sign in' }).waitFor()
  assert.deepEqual(await b.page.evaluate(async () => [(await indexedDB.databases()).length, Object.keys(JSON.parse(localStorage.getItem('myvault.locked'))).sort()]), [0, ['server', 'username']])

  console.log('vault e2e: all checks passed')
} finally {
  await browser.close()
  server.kill()
  for (const web of webs) web.close()
  rmSync(dir, { recursive: true, force: true })
}
