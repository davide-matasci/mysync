// End-to-end test of the account page: the page and the vault on two origins
// of their own, and a real server on a third, as in production.
//
//   cargo build -p mysync-server && sh scripts/build-web.sh
//   node app-web/test/account-e2e.mjs
//
// Built with ACCOUNT_URL set, and run with the same, it also follows the
// vault's link to the page. Set SHOTS to a folder to keep screenshots.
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
const vaultOrigin = `http://localhost:${port + 2000}`
const accountOrigin = process.env.ACCOUNT_URL || `http://localhost:${port + 3000}`
const dir = mkdtempSync(join(tmpdir(), 'mysync-account-e2e-'))
const shots = process.env.SHOTS
const binary = process.env.MYSYNC_BIN || join(root, 'target/debug/mysync')

const types = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.wasm': 'application/wasm', '.svg': 'image/svg+xml', '.png': 'image/png', '.webmanifest': 'application/manifest+json' }
const serve = (folder, origin) =>
  createServer((request, response) => {
    const path = normalize(new URL(request.url, origin).pathname).replace(/^\/$/, '/index.html')
    try {
      const body = readFileSync(join(root, 'app-web', folder, path))
      response.writeHead(200, { 'content-type': types[extname(path)] || 'application/octet-stream' }).end(body)
    } catch {
      response.writeHead(404).end()
    }
  }).listen(Number(new URL(origin).port), '127.0.0.1')
const webs = [serve('dist-vault', vaultOrigin), serve('dist-account', accountOrigin)]

const server = spawn(binary, [], {
  env: { ...process.env, MYSYNC_LISTEN: `127.0.0.1:${port}`, MYSYNC_DATA: join(dir, 'db.sqlite'), MYSYNC_ORIGINS: `${vaultOrigin},${accountOrigin}` },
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
const first = 'correct horse battery'
const second = 'staple gun and a ladder'
let shot = 0
const picture = async (page, name) => shots && page.screenshot({ path: join(shots, `account-${String(++shot).padStart(2, '0')}-${name}.png`) })

async function open(name, url) {
  const context = await browser.newContext({ viewport: { width: 1000, height: 700 } })
  const page = await context.newPage()
  page.on('pageerror', (error) => { throw new Error(`${name}: ${error.message}`) })
  page.on('console', (m) => m.type() === 'error' && !/Failed to load resource/.test(m.text()) && console.error(`${name} console:`, m.text()))
  page.on('dialog', (dialog) => dialog.accept())
  await page.goto(url)
  return page
}
const fill = async (page, password, username = 'davide') => {
  await page.getByLabel('Server').fill(api)
  await page.getByLabel('Username').fill(username)
  await page.getByLabel('Password', { exact: true }).fill(password)
}
const codeAt = (secret, step) => {
  const counter = Buffer.alloc(8)
  counter.writeBigUInt64BE(BigInt(step))
  const digest = createHmac('sha1', secret).update(counter).digest()
  return String((digest.readUInt32BE(digest[19] & 15) & 0x7fffffff) % 1000000).padStart(6, '0')
}

try {
  // An account is made on the page; nothing about it is kept in the browser.
  const account = await open('account', accountOrigin)
  await account.getByLabel('Server').fill(api)
  await account.getByLabel('Server').blur()
  await account.getByRole('button', { name: 'Create an account' }).click()
  await picture(account, 'create')
  await fill(account, first)
  await account.getByLabel('Repeat password').fill('something else')
  await account.getByRole('button', { name: 'Create account' }).click()
  await account.getByText('The two passwords are not the same.').waitFor()
  await account.getByLabel('Repeat password').fill(first)
  await account.getByRole('button', { name: 'Create account' }).click()
  await account.getByText('Signed in as davide').waitFor()
  await account.getByText('Off: signing in asks for your password only.').waitFor()
  await picture(account, 'signed-in')
  assert.deepEqual(await account.evaluate(async () => [localStorage.length, sessionStorage.length, (await indexedDB.databases()).length]), [0, 0, 0], 'the page keeps nothing')
  await account.reload()
  await account.getByRole('button', { name: 'Sign in' }).waitFor()

  // The vault signs in with that account, and its settings lead to the page.
  const vault = await open('vault', vaultOrigin)
  await fill(vault, first)
  await vault.getByRole('button', { name: 'Sign in' }).click()
  await vault.locator('.sidebar').waitFor()
  if (process.env.ACCOUNT_URL) {
    await vault.getByRole('button', { name: 'Settings' }).click()
    const [linked] = await Promise.all([vault.context().waitForEvent('page'), vault.getByRole('link', { name: 'on the account page' }).click()])
    await linked.getByRole('button', { name: 'Sign in' }).waitFor()
    assert.equal(await linked.getByLabel('Server').inputValue(), api)
    assert.equal(await linked.getByLabel('Username').inputValue(), 'davide')
    assert.equal(linked.url(), `${accountOrigin}/`, 'the account is taken out of the address')
    await linked.close()
    console.log('account e2e: followed the link from the vault')
  }

  // A wrong password is told; the right one opens the account.
  await fill(account, 'not the password')
  await account.getByRole('button', { name: 'Sign in' }).click()
  await account.getByText('Wrong username or password.').waitFor()
  await fill(account, first)
  await account.getByRole('button', { name: 'Sign in' }).click()
  await account.getByText('Signed in as davide').waitFor()

  // A new password: the page asks for it again, and so does everything else.
  await account.getByRole('button', { name: 'Change…' }).click()
  await account.getByLabel('Current password').fill('not the password')
  await account.getByLabel('New password', { exact: true }).fill(second)
  await account.getByLabel('Repeat new password').fill(second)
  await picture(account, 'password')
  await account.getByRole('button', { name: 'Change password' }).click()
  await account.getByText('The current password is not right.').waitFor()
  await account.getByLabel('Current password').fill(first)
  await account.getByRole('button', { name: 'Change password' }).click()
  await account.getByText('Your password is changed. Every device, and this page, will ask for the new one.').waitFor()
  await picture(account, 'password-changed')
  await account.getByLabel('Password', { exact: true }).fill(first)
  await account.getByRole('button', { name: 'Sign in' }).click()
  await account.getByText('Wrong username or password.').waitFor()
  await account.getByLabel('Password', { exact: true }).fill(second)
  await account.getByRole('button', { name: 'Sign in' }).click()
  await account.getByText('Signed in as davide').waitFor()
  // The vault that was signed in is signed out by the server.
  await vault.reload()
  await vault.getByText('Locked.').waitFor()
  await vault.getByLabel('Password').fill(first)
  await vault.getByRole('button', { name: 'Unlock' }).click()
  await vault.getByRole('button', { name: 'Sign in' }).waitFor()
  await fill(vault, second)
  await vault.getByRole('button', { name: 'Sign in' }).click()
  await vault.locator('.sidebar').waitFor()

  // Two-step sign-in, on: the next sign-in asks for a code.
  await account.getByRole('button', { name: 'Turn on…' }).click()
  const key = (await account.locator('.secret').innerText()).replace(/\s/g, '')
  const bits = [...key].map((c) => 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'.indexOf(c).toString(2).padStart(5, '0')).join('')
  const secret = Buffer.from(bits.match(/.{8}/g).map((byte) => parseInt(byte, 2)))
  const step = Math.floor(Date.now() / 30000)
  await picture(account, 'two-step')
  await account.getByLabel('Then enter the code the app shows').fill('000000')
  await account.getByRole('button', { name: 'Turn on', exact: true }).click()
  await account.getByText('That code is not right').waitFor()
  await account.getByLabel('Then enter the code the app shows').fill(codeAt(secret, step - 1))
  await account.getByRole('button', { name: 'Turn on', exact: true }).click()
  await account.getByText('Two-step sign-in is on.').waitFor()
  await account.getByText('On: signing in asks for a code').waitFor()
  await picture(account, 'two-step-on')
  await account.getByRole('button', { name: 'Sign out' }).click()
  await account.getByLabel('Password', { exact: true }).fill(second)
  await account.getByRole('button', { name: 'Sign in' }).click()
  await account.getByText('Enter the code from your authenticator app.').waitFor()
  await account.getByLabel('Code from your authenticator app').fill(codeAt(secret, step))
  await account.getByRole('button', { name: 'Sign in' }).click()
  await account.getByText('On: signing in asks for a code').waitFor()

  // And off again.
  await account.getByRole('button', { name: 'Turn off…' }).click()
  await account.getByLabel('Code from your authenticator app').fill(codeAt(secret, step + 1))
  await account.getByRole('button', { name: 'Turn off', exact: true }).click()
  await account.getByText('Off: signing in asks for your password only.').waitFor()

  // Signing out ends the session on the server: only the vault's is left.
  await account.getByRole('button', { name: 'Sign out' }).click()
  await account.getByRole('button', { name: 'Sign in' }).waitFor()

  console.log('account e2e: all checks passed')
} finally {
  await browser.close()
  server.kill()
  for (const web of webs) web.close()
  rmSync(dir, { recursive: true, force: true })
}
