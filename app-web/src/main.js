import init from './core/mysync_core.js'
import { createAccount, registrationOpen, signIn } from './account.js'
import { api, serverUrl } from './api.js'
import { createEditor } from './editor.js'
import { Notes, cleanTag } from './notes.js'
import { clearSession, deleteRecords, loadSession, openRecords, saveSession } from './storage.js'

const root = document.getElementById('app')

/** Builds an element: h('button.primary', { onclick }, 'Save'). */
function h(spec, props = {}, ...children) {
  const [tag, ...classes] = spec.split('.')
  const element = document.createElement(tag || 'div')
  if (classes.length) element.className = classes.join(' ')
  for (const [name, value] of Object.entries(props)) {
    if (name.startsWith('on')) element.addEventListener(name.slice(2), value)
    else if (value === true) element.setAttribute(name, '')
    else if (value !== false && value != null) element.setAttribute(name, value)
  }
  element.append(...children.flat().filter((child) => child != null && child !== false))
  return element
}

const show = (...content) => root.replaceChildren(...content)

async function boot() {
  await init({ module_or_path: WASM_FILE })
  const session = loadSession()
  if (session?.token) await openNotes(session)
  else await showSignIn(session)
}

async function showSignIn(last, notice = '') {
  const username = last?.username || ''
  let registering = false
  const server = h('input', { type: 'url', name: 'server', inputmode: 'url', autocapitalize: 'none', spellcheck: 'false', required: true, placeholder: 'https://sync.example.org', value: last?.server || DEFAULT_SERVER })
  const name = h('input', { type: 'text', name: 'username', autocomplete: 'username', autocapitalize: 'none', spellcheck: 'false', required: true, value: username })
  const password = h('input', { type: 'password', name: 'password', autocomplete: 'current-password', required: true })
  const repeat = h('input', { type: 'password', name: 'repeat', autocomplete: 'new-password' })
  const repeatRow = h('label.hidden', {}, 'Repeat password', repeat)
  const warning = h('p.hint.hidden', {}, 'Your password encrypts your notes on this device before they are sent. Nobody can reset it for you: if you forget it, your notes cannot be recovered.')
  const message = h('p.message', { role: 'status' }, notice)
  const submit = h('button.primary', { type: 'submit' }, 'Sign in')
  const toggle = h('button.link.hidden', { type: 'button', onclick: () => setMode(!registering) }, 'Create an account')

  // Offer to create an account only where the server accepts one.
  async function checkServer() {
    const url = serverUrl(server.value)
    const open = await registrationOpen(url)
    if (url !== serverUrl(server.value)) return
    toggle.classList.toggle('hidden', !open)
    if (!open && registering) setMode(false)
  }
  server.addEventListener('change', checkServer)


  function setMode(next) {
    registering = next
    repeatRow.classList.toggle('hidden', !registering)
    warning.classList.toggle('hidden', !registering)
    repeat.required = registering
    password.autocomplete = registering ? 'new-password' : 'current-password'
    submit.textContent = registering ? 'Create account' : 'Sign in'
    toggle.textContent = registering ? 'I already have an account' : 'Create an account'
    message.textContent = ''
  }

  async function onsubmit(event) {
    event.preventDefault()
    if (registering && password.value !== repeat.value) {
      message.textContent = 'The two passwords are not the same.'
      return
    }
    if (registering && password.value.length < 10) {
      message.textContent = 'Use at least 10 characters; this password protects everything.'
      return
    }
    submit.disabled = true
    message.textContent = registering ? 'Creating your keys…' : 'Signing in…'
    try {
      const session = await (registering ? createAccount : signIn)(serverUrl(server.value), name.value, password.value)
      saveSession(session)
      await openNotes(session)
    } catch (error) {
      submit.disabled = false
      message.textContent = error?.status === 401 || /wrong password/.test(error?.message) ? 'Wrong username or password.' : error?.message || String(error)
    }
  }

  show(
    h('form.signin', { onsubmit },
      h('h1', {}, 'mysync'),
      h('label', {}, 'Server', server),
      h('label', {}, 'Username', name),
      h('label', {}, 'Password', password),
      repeatRow,
      warning,
      submit,
      toggle,
      message,
    ),
  )
  ;(!server.value ? server : username ? password : name).focus()
  checkServer()
}

/** Only one tab works on the notes at a time; the newest one takes over. */
function claimTab(session, onLost) {
  if (!navigator.locks) return
  navigator.locks
    .request(`mysync:${session.username}@${session.server}`, { steal: true }, () => new Promise(() => {}))
    .catch(onLost)
}

async function openNotes(session) {
  let records
  let notes
  try {
    records = await openRecords(session)
    notes = new Notes({ session, records, stored: await records.all() })
  } catch (error) {
    clearSession()
    await showSignIn(session, `The notes stored in this browser could not be opened (${error?.message || error}).`)
    return
  }

  let openId = null
  let filter = ''
  let tagFilter = null
  let saveTimer = null

  const status = h('button.status', { type: 'button', title: 'Sync now', onclick: () => notes.syncNow() })
  const list = h('ul.notes')
  const tagBar = h('ul.tagbar')
  const backlinks = h('div.backlinks.hidden')
  let titleBefore = ''
  const search = h('input.search', { type: 'search', placeholder: 'Search', 'aria-label': 'Search notes', oninput: () => { filter = search.value.toLowerCase(); renderList() } })
  const banner = h('div.banner.hidden')
  const toast = h('div.toast.hidden', { role: 'status' })
  const editorHost = h('div.editor')
  const scheduleSave = () => {
    clearTimeout(saveTimer)
    saveTimer = setTimeout(save, 400)
  }
  const titleInput = h('input.title-input', {
    type: 'text', placeholder: 'Title', 'aria-label': 'Title', autocomplete: 'off', maxlength: '200',
    oninput: scheduleSave,
    onchange: () => renamed(),
    onkeydown: (event) => { if (event.key === 'Enter') { event.preventDefault(); editor.focus() } },
  })
  const tagMenu = h('ul.tag-menu.hidden', { role: 'listbox', id: 'tag-menu', 'aria-label': 'Tags' })
  let menuItems = []
  let menuIndex = -1
  const tagInput = h('input.tag-input', {
    type: 'text', placeholder: 'Add a tag', 'aria-label': 'Add a tag', role: 'combobox', 'aria-controls': 'tag-menu', 'aria-autocomplete': 'list',
    autocapitalize: 'none', autocomplete: 'off', autocorrect: 'off', spellcheck: 'false',
    oninput: () => renderTagMenu(),
    onfocus: () => renderTagMenu(),
    onblur: () => { addTag(); renderTagMenu() },
    onkeydown: (event) => {
      if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
        event.preventDefault()
        if (!menuItems.length) return
        const step = event.key === 'ArrowDown' ? 1 : -1
        menuIndex = (menuIndex + step + menuItems.length + (menuIndex < 0 && step < 0 ? 1 : 0)) % menuItems.length
        paintTagMenu()
      } else if (event.key === 'Enter' || event.key === ',') {
        event.preventDefault()
        addTag(menuItems[menuIndex]?.tag)
      } else if (event.key === 'Escape') {
        tagInput.value = ''
        tagInput.blur()
      } else if (event.key === 'Backspace' && !tagInput.value) {
        removeTag(notes.get(openId)?.tags.at(-1))
      }
    },
  })
  const tagChips = h('span.chips')
  const tagRow = h('div.tags', {}, tagChips, h('span.tag-field', {}, tagInput, tagMenu))
  const empty = h('div.empty', {}, h('p', {}, 'No note selected.'), h('button.primary', { type: 'button', onclick: () => newNote() }, 'New note'))
  const pane = h('main.pane', {},
    h('header.bar', {},
      h('button.back', { type: 'button', 'aria-label': 'Back to the list', onclick: () => select(null) }, '‹ Notes'),
      h('span.spacer'),
      h('button', { type: 'button', title: 'Link to another note (or type [[ )', onclick: () => editor.startLink() }, 'Link'),
      h('button', { type: 'button', onclick: () => showHistory() }, 'History'),
      h('button.danger', { type: 'button', onclick: () => deleteOpen() }, 'Delete'),
    ),
    banner,
    h('div.heading', {}, titleInput, tagRow, backlinks),
    editorHost,
  )
  const shell = h('div.shell', {},
    h('aside.sidebar', {},
      h('header.bar', {}, search, h('button.primary', { type: 'button', 'aria-label': 'New note', onclick: () => newNote() }, 'New')),
      tagBar,
      list,
      h('footer.bar', {}, status, h('span.spacer'), h('button.link', { type: 'button', onclick: () => showSettings() }, 'Settings')),
    ),
    pane,
    empty,
    toast,
  )

  const editor = createEditor(editorHost, {
    onChange: scheduleSave,
    onLink: (title) => followLink(title),
    linkTargets: () => [...new Set(notes.list().filter((note) => note.id !== openId && !note.untitled).map((note) => note.ownTitle.trim()))],
  })

  /** Opens the note a link names; a link to a note that does not exist yet creates it. */
  function followLink(title) {
    save()
    const target = notes.byTitle(title)
    if (target) return select(target.id)
    const id = notes.create('')
    notes.patch(id, { title })
    select(id)
    editor.focus()
  }

  /** The title field was left with a new title: links to this note follow it. */
  function renamed() {
    save()
    const [from, to] = [titleBefore.trim(), titleInput.value.trim()]
    titleBefore = titleInput.value
    if (!openId || !from || !to || from.toLowerCase() === to.toLowerCase()) return
    // Another note still answers to the old title: its links are not ours to move.
    if (notes.byTitle(from)) return
    const changed = notes.renameLinks(from, to)
    if (changed) {
      editor.merge(notes.get(openId).text)
      say(`Links in ${changed === 1 ? '1 note' : `${changed} notes`} now point to “${to}”.`)
    }
    renderBacklinks()
  }

  function renderBacklinks() {
    const note = openId && notes.get(openId)
    const from = note && !note.untitled ? notes.linkingTo(note.ownTitle).filter((other) => other.id !== note.id) : []
    backlinks.classList.toggle('hidden', !from.length)
    backlinks.replaceChildren('Linked from ', ...from.flatMap((other, i) => [i ? ', ' : '', h('button.link', { type: 'button', onclick: () => select(other.id) }, other.title)]))
  }

  function save() {
    clearTimeout(saveTimer)
    if (openId && notes.get(openId)) notes.patch(openId, { title: titleInput.value, text: editor.text() })
  }
  notes.flush = save

  function addTag(chosen) {
    const tag = cleanTag(chosen ?? tagInput.value)
    tagInput.value = ''
    const note = openId && notes.get(openId)
    if (tag && note && !note.tags.includes(tag)) notes.patch(openId, { tags: [...note.tags, tag] })
    renderTags()
  }

  /** The suggestions under the tag field: known tags that match what is typed, and the new one. */
  function renderTagMenu() {
    const note = openId && notes.get(openId)
    const typed = cleanTag(tagInput.value)
    menuItems = []
    if (note && document.activeElement === tagInput) {
      const known = notes.tags()
      menuItems = known.filter(({ tag }) => !note.tags.includes(tag) && tag.includes(typed))
      menuItems.sort((a, b) => b.tag.startsWith(typed) - a.tag.startsWith(typed))
      if (typed && !note.tags.includes(typed) && !known.some(({ tag }) => tag === typed)) menuItems.push({ tag: typed, isNew: true })
    }
    // Enter takes exactly what was typed unless the arrow keys chose something else.
    menuIndex = typed ? menuItems.findIndex(({ tag }) => tag === typed) : -1
    tagMenu.replaceChildren(
      ...menuItems.map(({ tag, count, isNew }) =>
        // mousedown, and not click, so that the field keeps the focus.
        h('li', { role: 'option', onmousedown: (event) => { event.preventDefault(); addTag(tag) } },
          isNew ? h('span', {}, 'Create ', h('strong', {}, tag)) : h('span', {}, tag),
          !isNew && h('span.count', {}, String(count)),
        ),
      ),
    )
    tagMenu.classList.toggle('hidden', !menuItems.length)
    tagInput.setAttribute('aria-expanded', String(menuItems.length > 0))
    paintTagMenu()
  }

  function paintTagMenu() {
    ;[...tagMenu.children].forEach((item, i) => {
      item.classList.toggle('active', i === menuIndex)
      item.setAttribute('aria-selected', String(i === menuIndex))
      if (i === menuIndex) item.scrollIntoView({ block: 'nearest' })
    })
  }

  /** The account's settings, applied to this page. */
  function applySettings() {
    const { typingAssistance } = notes.settings()
    editor.setTypingAssistance(typingAssistance)
    titleInput.spellcheck = typingAssistance
    titleInput.setAttribute('autocorrect', typingAssistance ? 'on' : 'off')
    titleInput.setAttribute('autocapitalize', typingAssistance ? 'sentences' : 'off')
  }

  function showSettings() {
    const dialog = h('dialog.settings')
    const close = () => dialog.remove()
    const assistance = h('input', { type: 'checkbox', onchange: () => { notes.setSetting('typingAssistance', assistance.checked); applySettings() } })
    assistance.checked = notes.settings().typingAssistance
    dialog.append(
      h('header.bar', {}, h('strong', {}, 'Settings'), h('span.spacer'), h('button', { type: 'button', onclick: close }, 'Close')),
      h('div.body', {},
        h('label.option', {}, assistance, h('span', {}, h('strong', {}, 'Spelling and autocorrect'), h('span.hint', {}, 'Let the browser check spelling, correct and capitalise while you type. Applies to all your devices.'))),
        h('hr'),
        h('p.hint', {}, 'Signed in as ', h('strong', {}, session.username), ' on ', new URL(session.server).host),
        h('button', { type: 'button', onclick: () => { close(); signOut() } }, 'Sign out'),
      ),
    )
    shell.append(dialog)
    dialog.addEventListener('close', close)
    dialog.showModal()
  }

  function removeTag(tag) {
    const note = openId && notes.get(openId)
    if (!tag || !note) return
    notes.patch(openId, { tags: note.tags.filter((t) => t !== tag) })
    renderTags()
  }

  /** The open note's tags, and the suggestions for the tag field. */
  function renderTags() {
    const note = openId && notes.get(openId)
    tagChips.replaceChildren(
      ...(note?.tags ?? []).map((tag) =>
        h('span.chip', {}, tag, h('button', { type: 'button', 'aria-label': `Remove tag ${tag}`, onclick: () => removeTag(tag) }, '×')),
      ),
    )
    renderTagMenu()
  }

  function renderList() {
    const all = notes.list()
    const tags = notes.tags()
    if (tagFilter && !tags.some(({ tag }) => tag === tagFilter)) tagFilter = null
    tagBar.classList.toggle('hidden', !tags.length)
    const row = (label, count, selected, choose) =>
      h('li', { class: selected ? 'selected' : '' }, h('button', { type: 'button', onclick: () => { choose(); renderList() } }, h('span.name', {}, label), h('span.count', {}, String(count))))
    tagBar.replaceChildren(
      row('All notes', all.length, !tagFilter, () => { tagFilter = null }),
      ...tags.map(({ tag, count }) => row(`#${tag}`, count, tag === tagFilter, () => { tagFilter = tag === tagFilter ? null : tag })),
    )
    const matches = (note) => `${note.ownTitle}\n${note.text}\n${note.tags.join(' ')}`.toLowerCase().includes(filter)
    const shown = all.filter((note) => (!tagFilter || note.tags.includes(tagFilter)) && (!filter || matches(note)))
    list.replaceChildren(
      ...shown.map((note) =>
        h('li', { class: note.id === openId ? 'selected' : '' },
          h('button', { type: 'button', onclick: () => select(note.id) },
            h('span', { class: note.untitled ? 'title untitled' : 'title' }, note.title),
            note.preview && h('span.preview-line', {}, note.preview),
            h('span.meta', {},
              note.conflictOf && h('span.badge', {}, 'Conflict copy'),
              when(note.updatedAt),
              note.tags.map((tag) => h('span.tag', {}, ` #${tag}`)),
              note.unsent && h('span.unsent', { title: 'Not yet on the server' }, ' ●'),
            ),
          ),
        ),
      ),
    )
    if (!shown.length) list.append(h('li.none', {}, all.length ? 'No note matches.' : 'No notes yet.'))
  }

  function renderStatus() {
    const unsent = notes.unsent
    let text = 'All changes saved'
    let kind = 'ok'
    if (notes.connection === 'error') [text, kind] = [notes.problem || 'Sync problem', 'error']
    else if (notes.connection === 'offline') [text, kind] = [`Offline — ${count(unsent)} waiting`, 'waiting']
    else if (notes.syncing && unsent) [text, kind] = ['Saving…', 'waiting']
    else if (unsent) [text, kind] = [`${count(unsent)} to send`, 'waiting']
    status.textContent = text
    status.dataset.kind = kind
  }

  function renderBanner() {
    const note = openId && notes.get(openId)
    banner.classList.toggle('hidden', !note?.conflictOf)
    if (!note?.conflictOf) return
    const original = notes.get(note.conflictOf)
    banner.replaceChildren(
      h('strong', {}, 'Conflict copy. '),
      'This note was changed on two devices at once and the changes could not be combined. This is the version from this device; ',
      original
        ? h('button.link', { type: 'button', onclick: () => select(original.id) }, `“${original.title}”`)
        : 'the other note',
      ' has the other one. Copy over what you want to keep, then delete this copy.',
    )
  }

  function select(id) {
    save()
    openId = id && notes.get(id) ? id : null
    shell.dataset.open = openId ? 'note' : 'list'
    if (openId) {
      const note = notes.get(openId)
      editor.open(note.text)
      titleInput.value = titleBefore = note.ownTitle
      tagInput.value = ''
    }
    renderList()
    renderBanner()
    renderTags()
    renderBacklinks()
  }

  function newNote() {
    save()
    search.value = filter = ''
    const id = notes.create('')
    if (tagFilter) notes.patch(id, { tags: [tagFilter] })
    select(id)
    titleInput.focus()
  }

  function deleteOpen() {
    if (!openId) return
    const note = notes.get(openId)
    if ((note.text.trim() || note.ownTitle.trim()) && !confirm(`Delete “${note.title}”?\n\nIts earlier versions stay in the history on the server.`)) return
    clearTimeout(saveTimer)
    const id = openId
    openId = null
    notes.remove(id)
    select(null)
  }

  async function showHistory() {
    if (!openId) return
    save()
    const id = openId
    const dialog = h('dialog.history')
    const close = () => dialog.remove()
    dialog.append(h('header.bar', {}, h('strong', {}, 'History'), h('span.spacer'), h('button', { type: 'button', onclick: close }, 'Close')), h('p.hint', {}, 'Loading…'))
    shell.append(dialog)
    dialog.showModal()
    dialog.addEventListener('close', close)
    try {
      const versions = await notes.history(id)
      const preview = h('div.preview')
      const restore = h('button.primary', { type: 'button', disabled: true }, 'Restore this version')
      let chosen = null
      restore.addEventListener('click', () => {
        if (!chosen || openId !== id) return
        titleInput.value = chosen.ownTitle
        editor.merge(chosen.text)
        save()
        notes.patch(id, { tags: chosen.tags })
        renamed()
        renderTags()
        close()
      })
      // What each version changed, compared with the one before it.
      const whatChanged = (version, older) => {
        if (version.deleted) return 'Deleted'
        if (!version.note) return 'Cannot be read'
        if (!older) return 'Created'
        if (!older.note) return 'Restored'
        const parts = []
        if (version.note.ownTitle !== older.note.ownTitle) parts.push('title')
        if (version.note.text !== older.note.text) parts.push('text')
        if (version.note.tags.join('\n') !== older.note.tags.join('\n')) parts.push('tags')
        return parts.length ? `Changed ${parts.join(', ')}` : 'No visible change'
      }
      const items = versions.map((version, i) =>
        h('li', {},
          h('button', { type: 'button', onclick: (event) => {
            chosen = version.note
            preview.replaceChildren(
              ...(version.note
                ? [
                    h('div', { class: version.note.untitled ? 'title untitled' : 'title' }, version.note.title),
                    version.note.tags.length ? h('div.tags-line', {}, version.note.tags.map((tag) => h('span.chip', {}, tag))) : null,
                    h('pre', {}, version.note.text),
                  ]
                : [h('p.hint', {}, version.deleted ? 'The note was deleted here.' : 'This version cannot be read.')]),
            )
            restore.disabled = !version.note
            for (const item of items) item.classList.toggle('selected', item === event.currentTarget.parentElement)
          } }, h('span', {}, new Date(version.at).toLocaleString()), h('span.what', {}, whatChanged(version, versions[i + 1]))),
        ),
      )
      dialog.lastChild.replaceWith(
        versions.length
          ? h('div.versions', {}, h('ul', {}, items), h('div.detail', {}, preview, restore))
          : h('p.hint', {}, 'This note has not reached the server yet.'),
      )
    } catch (error) {
      dialog.lastChild.textContent = `The history could not be loaded: ${error.message}`
    }
  }

  let toastTimer = null
  function say(text) {
    toast.textContent = text
    toast.classList.remove('hidden')
    clearTimeout(toastTimer)
    toastTimer = setTimeout(() => toast.classList.add('hidden'), 8000)
  }

  async function signOut() {
    save()
    const unsent = notes.unsent
    if (unsent && !confirm(`${count(unsent)} not yet on the server will be lost if you sign out now.\n\nSign out anyway?`)) return
    notes.stop()
    await notes.writes
    records.close()
    api(session.server, 'POST', '/v1/logout', { token: session.token }).catch(() => {})
    clearSession()
    await deleteRecords(session).catch(() => {})
    await showSignIn(session)
  }

  notes.addEventListener('change', () => { renderList(); renderStatus(); renderBanner() })
  notes.addEventListener('status', renderStatus)
  notes.addEventListener('synced', ({ detail: outcome }) => {
    if (openId && !notes.get(openId)) {
      // Deleted on another device.
      openId = null
      select(null)
    } else if (openId && outcome.changed.includes(openId)) {
      const note = notes.get(openId)
      editor.merge(note.text)
      if (titleInput.value !== note.ownTitle) titleInput.value = titleBefore = note.ownTitle
    }
    renderList()
    renderBanner()
    renderTags()
    renderBacklinks()
    applySettings()
    if (outcome.conflicts.length) say('A note was changed on two devices at once. Both versions were kept; look for “Conflict copy”.')
    else if (outcome.unreadable.length) say('Some notes on the server could not be read with this account’s key.')
    else if (outcome.server_rolled_back) say('The server had lost recent changes; this device is sending them again.')
  })
  notes.addEventListener('signedout', async () => {
    // The session ended on the server. The notes stay in this browser,
    // unsent changes included, and sync again after signing in.
    notes.stop()
    await notes.writes
    records.close()
    saveSession({ server: session.server, username: session.username })
    await showSignIn(session, 'Please sign in again.')
  })
  document.addEventListener('visibilitychange', () => document.visibilityState === 'hidden' && save())
  window.addEventListener('pagehide', save)

  claimTab(session, () => {
    save()
    notes.stop()
    show(h('div.signin', {}, h('h1', {}, 'mysync'), h('p', {}, 'mysync was opened in another tab, which has taken over.'), h('button.primary', { type: 'button', onclick: () => location.reload() }, 'Use it here')))
  })

  show(shell)
  select(null)
  applySettings()
  renderStatus()
  notes.start()
  // For tests and for debugging in the console.
  window.mysync = { notes, editor }
}

const count = (n) => `${n} change${n === 1 ? '' : 's'}`

function when(ms) {
  const date = new Date(ms)
  const today = new Date().toDateString() === date.toDateString()
  return today ? date.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : date.toLocaleDateString()
}

boot().catch((error) => {
  show(h('div.signin', {}, h('h1', {}, 'mysync'), h('p.message', {}, `The app could not start: ${error?.message || error}`)))
})
