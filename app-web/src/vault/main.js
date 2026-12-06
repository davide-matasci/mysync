import init, { locked_logout_request } from '../core/mysync_core.js'
import { signInLocked, unlockSession, endSession } from '../account.js'
import { send, serverUrl } from '../api.js'
import { h } from '../dom.js'
import { deleteRecords, openRecords } from '../storage.js'
import { claimTab, releaseTab } from '../tab.js'
import { Vault, generatePassword, readLogins, totpCode } from './vault.js'

const root = document.getElementById('app')
const show = (...content) => root.replaceChildren(...content)

// What this browser keeps between visits is the sign-in with the key put
// away (client.rs, `Locked`): the key itself is only ever in memory, and
// comes back from the password.
const LOCKED = 'myvault.locked'
// What to say on the screen that follows a reload.
const NOTICE = 'myvault.notice'
/** The vault locks after this long without a key press or a click. */
const LOCK_AFTER = 5 * 60 * 1000
const CLEAR_CLIPBOARD_AFTER = 30 * 1000

function loadLocked() {
  try {
    return JSON.parse(localStorage.getItem(LOCKED))
  } catch {
    return null
  }
}
const saveLocked = (locked) => localStorage.setItem(LOCKED, JSON.stringify(locked))

function takeNotice() {
  const notice = sessionStorage.getItem(NOTICE) || ''
  sessionStorage.removeItem(NOTICE)
  return notice
}

async function boot() {
  // Keeps a copy of the app in the browser, so it opens with no connection (sw.js).
  if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js').catch(() => {})
  await init({ module_or_path: WASM_FILE })
  const locked = loadLocked()
  if (locked?.token) showUnlock(locked, takeNotice())
  else showSignIn(locked, takeNotice())
}

/** A password field that the browser's own password manager leaves alone. */
const secretInput = (props = {}) => h('input', { type: 'password', autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', 'data-1p-ignore': true, 'data-lpignore': 'true', ...props })

function showSignIn(last, notice = '') {
  const server = h('input', { type: 'url', name: 'server', inputmode: 'url', autocapitalize: 'none', spellcheck: 'false', required: true, placeholder: 'https://sync.example.org', value: last?.server || DEFAULT_SERVER })
  const name = h('input', { type: 'text', name: 'username', autocomplete: 'username', autocapitalize: 'none', spellcheck: 'false', required: true, value: last?.username || '' })
  const password = h('input', { type: 'password', name: 'password', autocomplete: 'current-password', required: true })
  const code = h('input', { type: 'text', name: 'code', inputmode: 'numeric', autocomplete: 'one-time-code', maxlength: '7', placeholder: '123456', autocapitalize: 'none', spellcheck: 'false' })
  const codeRow = h('label.hidden', {}, 'Code from your authenticator app', code)
  const message = h('p.message', { role: 'status' }, notice)
  const submit = h('button.primary', { type: 'submit' }, 'Sign in')

  async function onsubmit(event) {
    event.preventDefault()
    submit.disabled = true
    message.textContent = 'Signing in…'
    try {
      const { session, locked } = await signInLocked(serverUrl(server.value), name.value, password.value, code.value)
      saveLocked(locked)
      await openVault(session, locked)
    } catch (error) {
      submit.disabled = false
      if (error?.data?.code_required || error?.data?.wrong_code) {
        // The password was right; what is missing is the second step.
        codeRow.classList.remove('hidden')
        message.textContent = error.data.wrong_code ? 'That code is not right, or was used already. Wait for the next one.' : 'Enter the code from your authenticator app.'
        code.value = ''
        code.focus()
        return
      }
      codeRow.classList.add('hidden')
      message.textContent = error?.status === 401 || /wrong password/i.test(error?.message) ? 'Wrong username or password.' : error?.message || String(error)
    }
  }

  show(
    h('form.signin', { onsubmit },
      h('h1', {}, 'myvault'),
      h('p.hint', {}, 'Your passwords, kept in your mysync account. Sign in with the same server, username and password as for your notes.'),
      h('label', {}, 'Server', server),
      h('label', {}, 'Username', name),
      h('label', {}, 'Password', password),
      codeRow,
      submit,
      message,
    ),
  )
  ;(!server.value ? server : name.value ? password : name).focus()
}

/** Signed in, and locked: the password opens the vault, without asking the server. */
function showUnlock(locked, notice = '') {
  const password = h('input', { type: 'password', name: 'password', autocomplete: 'current-password', required: true })
  const message = h('p.message', { role: 'status' }, notice)
  const submit = h('button.primary', { type: 'submit' }, 'Unlock')

  async function onsubmit(event) {
    event.preventDefault()
    submit.disabled = true
    message.textContent = 'Unlocking…'
    try {
      await openVault(await unlockSession(locked, password.value), locked)
    } catch (error) {
      submit.disabled = false
      message.textContent = /wrong password/i.test(error?.message) ? 'Wrong password.' : error?.message || String(error)
      password.select()
    }
  }

  async function signOut() {
    if (!confirm('Sign out of myvault in this browser?\n\nLogins changed here that have not reached the server yet would be lost.')) return
    send(locked_logout_request(JSON.stringify(locked)))
    await forget(locked)
    showSignIn(locked)
  }

  show(
    h('form.signin', { onsubmit },
      h('h1', {}, 'myvault'),
      h('p.who', {}, 'Locked. Signed in as ', h('strong', {}, locked.username), ' on ', new URL(locked.server).host, '.'),
      // For the browser's password manager, which wants to see the username.
      h('input.hidden', { type: 'text', name: 'username', autocomplete: 'username', value: locked.username, readonly: true }),
      h('label', {}, 'Password', password),
      submit,
      message,
      h('button.link', { type: 'button', onclick: signOut }, 'Sign out'),
    ),
  )
  password.focus()
}

/** Signing out: nothing of the account stays in this browser but its address and name. */
async function forget(locked) {
  saveLocked({ server: locked.server, username: locked.username })
  await deleteRecords(locked).catch(() => {})
}

async function openVault(session, locked) {
  // Asks the browser not to clear what is kept here when it runs short of space.
  navigator.storage?.persist?.().catch(() => {})
  let records
  let vault
  try {
    records = await openRecords(session)
    vault = new Vault({ session, records, stored: await records.all() })
  } catch (error) {
    records?.close()
    throw new Error(`The logins stored in this browser could not be opened (${error?.message || error}).`)
  }

  let openId = null
  let inBin = false
  /** While a login is being written: `{ id }`, the id null for a new one. */
  let editing = null
  let revealed = false
  let codeTimer = null

  const status = h('button.status', { type: 'button', title: 'Sync now', onclick: () => vault.syncNow() })
  const search = h('input', { type: 'search', placeholder: 'Search', 'aria-label': 'Search logins', autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', oninput: () => renderList() })
  const list = h('ul.notes')
  const banner = h('div.banner.hidden')
  const toast = h('div.toast.hidden', { role: 'status' })
  const body = h('div.login')
  const editButton = h('button', { type: 'button', onclick: () => edit(openId) }, 'Edit')
  const historyButton = h('button', { type: 'button', onclick: () => showHistory() }, 'History')
  const deleteButton = h('button.danger', { type: 'button', onclick: () => deleteOpen() }, 'Delete')
  const empty = h('div.empty', {}, h('p', {}, 'No login selected.'), h('button.primary', { type: 'button', onclick: () => edit(null) }, 'New login'))
  const pane = h('main.pane', {},
    h('header.bar', {},
      h('button.back', { type: 'button', 'aria-label': 'Back to the list', onclick: () => select(null) }, '‹ Logins'),
      h('span.spacer'),
      editButton,
      historyButton,
      deleteButton,
    ),
    banner,
    body,
  )
  const shell = h('div.shell', {},
    h('aside.sidebar', {},
      h('header.bar', {}, search, h('button.primary', { type: 'button', onclick: () => edit(null) }, 'New login')),
      list,
      h('footer.bar', {}, status, h('span.spacer'), h('button.link', { type: 'button', onclick: () => lock() }, 'Lock'), h('button.link', { type: 'button', onclick: () => showSettings() }, 'Settings')),
    ),
    pane,
    empty,
    toast,
  )

  function renderList() {
    const logins = inBin ? vault.loginBin() : vault.logins(search.value)
    const binned = inBin ? logins.length : vault.loginBin().length
    const items = logins.map((login) =>
      h('li', { class: login.id === openId ? 'selected' : '' },
        h('button', { type: 'button', onclick: () => select(login.id) },
          h('span.title', {}, login.conflictOf && h('span.badge', {}, 'Conflict copy'), login.title),
          h('span.meta', {}, login.unsent && h('span.unsent', { title: 'Not yet on the server' }, '● '), login.username || login.host || ' '),
        ),
      ),
    )
    if (inBin) {
      items.unshift(h('li.bin-head', {}, h('strong', {}, 'Bin'), h('span.spacer'),
        h('button', { type: 'button', onclick: () => { inBin = false; select(null) } }, 'All logins'),
        h('button.danger', { type: 'button', disabled: !logins.length, onclick: () => emptyBin() }, 'Empty bin')))
    }
    if (!logins.length) items.push(h('li.none', {}, inBin ? 'The bin is empty.' : search.value.trim() ? 'No login matches.' : 'No logins yet.'))
    if (!inBin && binned) items.push(h('li.more', {}, h('button', { type: 'button', onclick: () => { inBin = true; search.value = ''; select(null) } }, `Bin (${binned})`)))
    list.replaceChildren(...items)
  }

  function renderStatus() {
    const unsent = vault.unsent
    let text = 'All changes saved'
    let kind = 'ok'
    if (vault.connection === 'error') [text, kind] = [vault.problem || 'Sync problem', 'error']
    else if (vault.connection === 'offline') [text, kind] = [`Offline — ${count(unsent)} waiting`, 'waiting']
    else if (vault.syncing && unsent) [text, kind] = ['Saving…', 'waiting']
    else if (unsent) [text, kind] = [`${count(unsent)} to send`, 'waiting']
    status.textContent = text
    status.dataset.kind = kind
  }

  function renderBanner() {
    const login = vault.login(openId)
    const viewing = !!login && !editing
    editButton.classList.toggle('hidden', !viewing || !!login.trashedAt)
    historyButton.classList.toggle('hidden', !viewing)
    deleteButton.classList.toggle('hidden', !viewing || !!login.trashedAt)
    banner.classList.toggle('hidden', !login || (!login.conflictOf && !login.trashedAt))
    if (login?.trashedAt) {
      banner.replaceChildren(h('strong', {}, 'In the bin. '), 'This login was deleted; it is kept until the bin is emptied. ',
        h('button.link', { type: 'button', onclick: () => restoreOpen() }, 'Restore'))
    } else if (login?.conflictOf) {
      const original = vault.login(login.conflictOf)
      banner.replaceChildren(
        h('strong', {}, 'Conflict copy. '),
        'This login was changed on two devices at once and the changes could not be combined. This is the version from this device; ',
        original ? h('button.link', { type: 'button', onclick: () => select(original.id) }, `“${original.title}”`) : 'the other login',
        ' has the other one. Keep the one that works, then delete the other.',
      )
    }
  }

  /** One line of a login: what it is, its value, and what can be done with it. */
  const row = (label, value, ...actions) => h('div.row', {}, h('div.cell', {}, h('span.label', {}, label), value), ...actions)
  const copyButton = (what, text, secret = false) => h('button', { type: 'button', 'aria-label': `Copy ${what}`, onclick: () => copy(what, typeof text === 'function' ? text() : text, secret) }, 'Copy')

  /** The fields of a login, to read: used for the open login and for a version from its history. */
  function fields(login, { live }) {
    const rows = []
    if (login.username) rows.push(row('Username', h('span.value', {}, login.username), copyButton('username', login.username)))
    if (login.password) {
      const value = h('span.value.secret-text', {}, revealed && live ? login.password : '••••••••••')
      const toggle = h('button', { type: 'button', onclick: () => {
        const shown = toggle.textContent === 'Hide'
        if (live) revealed = !shown
        value.textContent = shown ? '••••••••••' : login.password
        toggle.textContent = shown ? 'Show' : 'Hide'
      } }, revealed && live ? 'Hide' : 'Show')
      rows.push(row('Password', value, toggle, copyButton('password', login.password, true)))
    }
    if (login.totp && live) {
      const value = h('span.value.code')
      const left = h('span.left')
      const tick = () => {
        const now = totpCode(login.totp)
        value.textContent = now ? now.code.replace(/^(...)(...)$/, '$1 $2') : 'The key cannot be read'
        left.textContent = now ? `${now.secondsLeft} s` : ''
      }
      tick()
      codeTimer = setInterval(tick, 1000)
      rows.push(row('One-time code', value, left, copyButton('one-time code', () => totpCode(login.totp)?.code || '', true)))
    } else if (login.totp) {
      rows.push(row('One-time codes', h('span.value', {}, 'Has a key for one-time codes')))
    }
    if (login.url) {
      const value = login.link ? h('a.value', { href: login.link, target: '_blank', rel: 'noopener noreferrer' }, login.url) : h('span.value', {}, login.url)
      rows.push(row('Website', value, copyButton('website', login.url)))
    }
    if (login.notes) rows.push(row('Notes', h('span.value', {}, login.notes)))
    if (!rows.length) rows.push(h('p.hint', {}, 'Nothing is filled in.'))
    return h('div.rows', {}, rows)
  }

  function renderBody() {
    clearInterval(codeTimer)
    renderBanner()
    if (editing) return
    const login = vault.login(openId)
    if (!login) return body.replaceChildren()
    body.replaceChildren(
      h('h2', {}, login.title),
      fields(login, { live: true }),
      h('p.when', {}, `Changed ${new Date(login.updatedAt).toLocaleString()}`),
    )
  }

  function select(id) {
    if (editing) stopEditing()
    openId = vault.login(id) ? id : null
    revealed = false
    shell.dataset.open = openId ? 'note' : 'list'
    renderList()
    renderBody()
  }

  /** The form a login is written in; `id` is null for a new one. */
  function edit(id) {
    if (editing) stopEditing()
    clearInterval(codeTimer)
    const login = vault.login(id)
    openId = login ? id : null
    editing = { id: openId }
    inBin = false
    const input = (name, props = {}) => h('input', { type: 'text', name, autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', 'data-1p-ignore': true, 'data-lpignore': 'true', value: login?.[name] ?? '', ...props })
    const name = input('name', { placeholder: 'Such as the name of the site', autocapitalize: 'sentences', maxlength: '200' })
    const username = input('username')
    const password = secretInput({ name: 'password', class: 'secret-input', value: login?.password ?? '' })
    const url = input('url', { inputmode: 'url', placeholder: 'example.org' })
    const totp = input('totp', { class: 'secret-input', placeholder: 'Leave empty if the site has none' })
    const notes = h('textarea', { name: 'notes', rows: '4' }, login?.notes ?? '')
    const message = h('p.message', { role: 'status' })
    const showButton = h('button', { type: 'button', onclick: () => reveal(password.type === 'password') }, 'Show')
    const reveal = (on) => {
      password.type = on ? 'text' : 'password'
      showButton.textContent = on ? 'Hide' : 'Show'
    }
    const length = h('input', { type: 'number', min: '8', max: '128', value: '20', 'aria-label': 'Length' })
    const check = (label) => {
      const box = h('input', { type: 'checkbox' })
      box.checked = true
      return [box, h('label', {}, box, label)]
    }
    const [upper, upperRow] = check('Capitals')
    const [digits, digitsRow] = check('Digits')
    const [symbols, symbolsRow] = check('Symbols')
    const make = () => {
      password.value = generatePassword({ length: Number(length.value) || 20, upper: upper.checked, digits: digits.checked, symbols: symbols.checked })
      reveal(true)
    }
    const typed = () => ({ name: name.value, username: username.value, password: password.value, url: url.value, totp: totp.value, notes: notes.value })
    const before = JSON.stringify(typed())
    editing.changed = () => JSON.stringify(typed()) !== before
    // Writes what is in the form. `forced` is for when the form is about to
    // go without the user's say (the vault locks, the page closes): then a
    // key for one-time codes that cannot be read is kept in the notes
    // instead of holding everything else back.
    editing.save = (forced = false) => {
      let values = typed()
      try {
        return vault.saveLogin(editing.id, values)
      } catch (error) {
        if (!forced) throw error
        values = { ...values, totp: '', notes: `${values.notes}\n\nKey for one-time codes, as typed: ${values.totp}`.trim() }
        return vault.saveLogin(editing.id, values)
      }
    }
    const onsubmit = (event) => {
      event.preventDefault()
      try {
        const saved = editing.save()
        editing = null
        select(saved)
      } catch (error) {
        message.textContent = error?.message || String(error)
      }
    }
    const cancel = () => {
      if (editing.changed() && !confirm('Discard what you typed?')) return
      editing = null
      select(openId)
    }
    shell.dataset.open = 'note'
    renderList()
    renderBanner()
    body.replaceChildren(
      h('form.edit', { onsubmit, autocomplete: 'off' },
        h('h2', {}, login ? 'Edit login' : 'New login'),
        h('label', {}, 'Name', name),
        h('label', {}, 'Username', username),
        h('label', {}, 'Password', h('span.with-button', {}, password, showButton)),
        h('div.make', {}, h('button', { type: 'button', onclick: make }, 'Make one up'), h('label', {}, 'Length', length), upperRow, digitsRow, symbolsRow),
        h('label', {}, 'Website', url),
        h('label', {}, 'Key for one-time codes', totp, h('span.hint', {}, 'The key a site shows when you set up an authenticator app (next to the QR code), or an address that starts with otpauth://.')),
        h('label', {}, 'Notes', notes),
        message,
        h('div.actions', {}, h('button', { type: 'button', onclick: cancel }, 'Cancel'), h('button.primary', { type: 'submit' }, 'Save')),
      ),
    )
    ;(login ? password : name).focus()
  }

  /** Leaves the form; what was typed is kept, as an edit must never be lost. */
  function stopEditing() {
    const form = editing
    if (form?.changed()) {
      try {
        openId = form.save(true)
      } catch {}
    }
    editing = null
  }

  function deleteOpen() {
    const login = vault.login(openId)
    if (!login) return
    vault.trashLogin(openId)
    say(vault.login(openId) ? `“${login.title}” is in the bin.` : 'Deleted.')
    select(null)
  }

  function restoreOpen() {
    vault.restoreLogin(openId)
    inBin = false
    select(openId)
  }

  function emptyBin() {
    const n = vault.loginBin().length
    if (!n || !confirm(`Delete ${howMany(n)} for good?\n\nThis cannot be undone.`)) return
    vault.emptyLoginBin()
    inBin = false
    select(null)
    say(`${howMany(n)} deleted for good.`)
  }

  let clipboardTimer = null
  /** Copies; a password or a code is taken off the clipboard again after half a minute. */
  async function copy(what, text, secret) {
    try {
      await navigator.clipboard.writeText(text)
    } catch (error) {
      say(`Copying did not work (${error?.message || error}).`)
      return
    }
    clearTimeout(clipboardTimer)
    if (secret) clipboardTimer = setTimeout(clearClipboard, CLEAR_CLIPBOARD_AFTER)
    const name = what[0].toUpperCase() + what.slice(1)
    say(secret ? `${name} copied. The clipboard is cleared in 30 seconds.` : `${name} copied.`)
  }
  function clearClipboard() {
    // A page may only write to the clipboard while it has the focus; if it
    // has not, this waits until it does.
    navigator.clipboard.writeText('').catch(() => window.addEventListener('focus', clearClipboard, { once: true }))
  }

  async function showHistory() {
    const id = openId
    if (!id) return
    const dialog = h('dialog.history')
    const close = () => dialog.remove()
    dialog.append(h('header.bar', {}, h('strong', {}, 'History'), h('span.spacer'), h('button', { type: 'button', onclick: close }, 'Close')), h('p.hint', {}, 'Loading…'))
    shell.append(dialog)
    dialog.showModal()
    dialog.addEventListener('close', close)
    try {
      const versions = await vault.loginHistory(id)
      const preview = h('div.preview')
      const restore = h('button.primary', { type: 'button', disabled: true }, 'Restore this version')
      let chosen = null
      restore.addEventListener('click', () => {
        if (!chosen || openId !== id) return
        vault.revertLogin(id, chosen)
        close()
        select(id)
        say('The login is as it was in that version.')
      })
      const items = versions.map((version) =>
        h('li', {},
          h('button', { type: 'button', onclick: (event) => {
            chosen = version.login
            preview.replaceChildren(
              ...(version.login
                ? [h('div.title', {}, version.login.title), fields(version.login, { live: false })]
                : [h('p.hint', {}, version.deleted ? 'The login was deleted here.' : 'This version cannot be read.')]),
            )
            restore.disabled = !version.login
            for (const item of items) item.classList.toggle('selected', item === event.currentTarget.parentElement)
          } }, h('span', {}, new Date(version.at).toLocaleString()), h('span.what', {}, version.what)),
        ),
      )
      dialog.lastChild.replaceWith(
        versions.length
          ? h('div.versions', {}, h('ul', {}, items), h('div.detail', {}, preview, restore))
          : h('p.hint', {}, 'This login has not reached the server yet.'),
      )
    } catch (error) {
      dialog.lastChild.textContent = `The history could not be loaded: ${error.message}`
    }
  }

  function showSettings() {
    const dialog = h('dialog.settings')
    const close = () => dialog.remove()
    const picker = h('input.hidden', { type: 'file', 'aria-label': 'File of logins', accept: '.csv,.json,text/csv,application/json', onchange: () => { const [file] = picker.files; close(); if (file) showImport(file) } })
    dialog.append(
      picker,
      h('header.bar', {}, h('strong', {}, 'Settings'), h('span.spacer'), h('button', { type: 'button', onclick: close }, 'Close')),
      h('div.body', {},
        h('div.option', {}, h('span', {}, h('strong', {}, 'Import logins'), h('span.hint', {}, 'From Bitwarden (.json or .csv, not encrypted), 1Password, Chrome, Firefox or Safari (.csv). Delete the file afterwards: it is not encrypted.'))),
        h('button', { type: 'button', onclick: () => picker.click() }, 'Choose a file…'),
        h('div.option', {}, h('span', {}, h('strong', {}, 'Export all logins'), h('span.hint', {}, 'A .csv file that other password managers can read. Every password is in it, readable by anyone who opens it.'))),
        h('button', { type: 'button', onclick: () => { close(); exportLogins() } }, 'Export…'),
        h('hr'),
        h('p.hint', {}, 'The vault locks after 5 minutes without use, and whenever the page is closed or reloaded. Your password and two-step sign-in are those of your mysync account; change them in mysync.'),
        h('hr'),
        h('p.hint', {}, 'Signed in as ', h('strong', {}, session.username), ' on ', new URL(session.server).host),
        h('button', { type: 'button', onclick: () => { close(); signOut() } }, 'Sign out'),
      ),
    )
    shell.append(dialog)
    dialog.addEventListener('close', close)
    dialog.showModal()
  }

  /** Reads a file of logins, says what is in it, and imports it once that is confirmed. */
  async function showImport(file) {
    const dialog = h('dialog.settings')
    const close = () => dialog.remove()
    const content = h('div.body', {}, h('p.hint', {}, 'Reading the file…'))
    dialog.append(h('header.bar', {}, h('strong', {}, 'Import logins'), h('span.spacer'), h('button', { type: 'button', onclick: close }, 'Close')), content)
    shell.append(dialog)
    dialog.addEventListener('close', close)
    dialog.showModal()
    let read
    try {
      read = readLogins(new Uint8Array(await file.arrayBuffer()))
    } catch (error) {
      content.replaceChildren(h('p.message', {}, error?.message || String(error)))
      return
    }
    const summary = vault.loginImportSummary(read)
    const go = h('button.primary', { type: 'button', disabled: !summary.fresh, onclick: () => {
      const added = vault.importLogins(read)
      read.free()
      close()
      renderList()
      say(`${howMany(added)} imported. Delete the file now: it is not encrypted.`)
    } }, summary.action)
    content.replaceChildren(
      h('p', {}, summary.headline),
      summary.facts.length ? h('ul.import-facts', {}, summary.facts.map((fact) => h('li', {}, fact))) : null,
      go,
    )
  }

  function exportLogins() {
    const n = vault.logins().length
    if (!confirm(`Export ${howMany(n)} to a file?\n\nThe file is not encrypted: anyone who can open it can read every password. Keep it somewhere safe and delete it when you are done.`)) return
    const file = new Blob([vault.exportCsv()], { type: 'text/csv' })
    const link = h('a', { href: URL.createObjectURL(file), download: `myvault-logins-${new Date().toISOString().slice(0, 10)}.csv` })
    link.click()
    setTimeout(() => URL.revokeObjectURL(link.href), 60000)
    say(`Exported ${howMany(n)}. The file is not encrypted: keep it somewhere safe.`)
  }

  let toastTimer = null
  function say(text) {
    toast.textContent = text
    toast.classList.remove('hidden')
    clearTimeout(toastTimer)
    toastTimer = setTimeout(() => toast.classList.add('hidden'), 8000)
  }

  /** Stops the work on the logins and waits until all of it is stored. */
  async function shut() {
    if (editing) stopEditing()
    vault.stop()
    releaseTab()
    await vault.writes
    records.close()
  }

  /**
   * Locking loads the page afresh, which leaves nothing of the key or the
   * logins in its memory; what was typed is stored first.
   */
  async function lock(notice = '') {
    await shut()
    if (notice) sessionStorage.setItem(NOTICE, notice)
    location.reload()
  }

  async function signOut() {
    if (editing) stopEditing()
    const unsent = vault.unsent
    if (unsent && !confirm(`${count(unsent)} not yet on the server will be lost if you sign out now.\n\nSign out anyway?`)) return
    await shut()
    endSession(vault.link)
    await forget(locked)
    location.reload()
  }

  vault.addEventListener('change', () => { renderList(); renderStatus() })
  vault.addEventListener('status', renderStatus)
  vault.addEventListener('synced', ({ detail: outcome }) => {
    if (outcome.refused?.length) say('The server offered a deletion or an older version that did not come from your devices. Your version was kept.')
    if (openId && !vault.login(openId)) {
      // Deleted on another device.
      editing = null
      select(null)
    } else {
      renderList()
      if (!editing && outcome.changed.includes(openId)) renderBody()
    }
    if (outcome.conflicts.length) say('Something was changed on two devices at once. Both versions were kept; look for “Conflict copy”.')
    else if (outcome.server_rolled_back) say('The server had lost recent changes; this device is sending them again.')
  })
  vault.addEventListener('signedout', async () => {
    // The session ended on the server, as it does when the password is
    // changed. The logins stay in this browser, unsent changes included,
    // and sync again after signing in.
    await shut()
    saveLocked({ server: locked.server, username: locked.username })
    sessionStorage.setItem(NOTICE, 'Please sign in again.')
    location.reload()
  })
  window.addEventListener('pagehide', () => editing && stopEditing())

  // Locks after a while without use. A timer alone will not do: a browser
  // may let a hidden tab sleep, so the time is looked at again when it wakes.
  const idle = { since: Date.now() }
  const used = () => { idle.since = Date.now() }
  for (const type of ['pointerdown', 'keydown', 'input']) document.addEventListener(type, used, true)
  const lockIfIdle = () => { if (Date.now() - idle.since >= LOCK_AFTER) lock('Locked after 5 minutes without use.') }
  setInterval(lockIfIdle, 5000)
  document.addEventListener('visibilitychange', lockIfIdle)

  claimTab(session, async () => {
    await shut()
    show(h('div.signin', {}, h('h1', {}, 'myvault'), h('p', {}, 'myvault was opened in another tab, which has taken over.'), h('button.primary', { type: 'button', onclick: () => location.reload() }, 'Use it here')))
  })

  show(shell)
  select(null)
  renderStatus()
  vault.start()
  // For tests and for debugging in the console.
  window.myvault = { vault, idle }
}

const howMany = (n) => `${n} login${n === 1 ? '' : 's'}`
const count = (n) => `${n} change${n === 1 ? '' : 's'}`

boot().catch((error) => {
  show(h('div.signin', {}, h('h1', {}, 'myvault'), h('p.message', {}, `The app could not start: ${error?.message || error}`)))
})
