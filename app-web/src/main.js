import init from './core/mysync_core.js'
import qrcode from 'qrcode-generator'
import { changePassword, createAccount, registrationOpen, signIn, endSession, twoStepDisable, twoStepEnable, twoStepOn, twoStepSetup } from './account.js'
import { serverUrl } from './api.js'
import { h } from './dom.js'
import { createEditor } from './editor.js'
import { Notes, cleanTag, describeQuery } from './notes.js'
import { createSearchBuilder } from './search.js'
import { exportZip } from './export.js'
import { backupText, readStandardNotes, CHECK_TAG } from './import.js'
import { clearSession, deleteRecords, loadSession, openRecords, saveSession } from './storage.js'

const root = document.getElementById('app')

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
  const code = codeInput()
  const codeRow = h('label.hidden', {}, 'Code from your authenticator app', code)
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
      const session = await (registering ? createAccount(serverUrl(server.value), name.value, password.value) : signIn(serverUrl(server.value), name.value, password.value, code.value))
      saveSession(session)
      await openNotes(session)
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
      codeRow,
      warning,
      submit,
      toggle,
      message,
    ),
  )
  ;(!server.value ? server : username ? password : name).focus()
  checkServer()
}

/** A field for the six digits an authenticator app shows. */
function codeInput() {
  return h('input', { type: 'text', name: 'code', inputmode: 'numeric', autocomplete: 'one-time-code', maxlength: '7', placeholder: '123456', autocapitalize: 'none', spellcheck: 'false' })
}

/** Only one tab works on the notes at a time; the newest one takes over. */
function claimTab(session, onLost) {
  if (!navigator.locks) return
  const mine = ++tabClaim
  navigator.locks
    .request(`mysync:${session.username}@${session.server}`, { steal: true }, () => new Promise(() => {}))
    // Signing in again in this same tab takes the lock from its own earlier
    // claim; only a claim that is still this tab's latest has lost to another tab.
    .catch(() => mine === tabClaim && onLost())
}
let tabClaim = 0
/** This tab no longer works on the notes (signed out); losing the lock means nothing now. */
const releaseTab = () => { tabClaim += 1 }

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
  // The sidebar shows all notes, the notes with a tag, or those of a saved view;
  // while a search is being put together, it shows what that search finds.
  let tagFilter = null
  let viewId = null
  let searching = false
  let editingView = null
  let saveTimer = null

  const status = h('button.status', { type: 'button', title: 'Sync now', onclick: () => notes.syncNow() })
  const list = h('ul.notes')
  const selectBar = h('div.selectbar')
  const tagBar = h('ul.tagbar')
  const backlinks = h('div.backlinks.hidden')
  const builder = createSearchBuilder({ tags: () => notes.tags().map(({ tag }) => tag), onChange: () => { renderList(); renderSearch() } })
  const viewName = h('input', { type: 'text', placeholder: 'Name of the view', 'aria-label': 'Name of the view', autocomplete: 'off', maxlength: '60', oninput: () => renderSearch(), onkeydown: (event) => { if (event.key === 'Enter') saveView() } })
  const saveViewButton = h('button.primary', { type: 'button', onclick: () => saveView() }, 'Save as view')
  const deleteViewButton = h('button.danger', { type: 'button', onclick: () => deleteView() }, 'Delete view')
  const searchTitle = h('strong')
  const searchBox = h('section.searchbox.hidden', { 'aria-label': 'Search' },
    h('div.searchbox-head', {}, searchTitle, h('span.spacer'), h('button.q-remove', { type: 'button', 'aria-label': 'Close the search', title: 'Close the search', onclick: () => closeSearch() }, '×')),
    builder.element,
    h('div.searchbox-save', {}, viewName, saveViewButton),
    deleteViewButton,
  )
  const banner = h('div.banner.hidden')
  const updateBar = h('div.update.hidden', { role: 'status' }, 'A new version of mysync is ready.', h('button', { type: 'button', onclick: async () => { save(); await notes.writes; location.reload() } }, 'Reload'))
  const toast = h('div.toast.hidden', { role: 'status' })
  const editorHost = h('div.editor')
  const scheduleSave = () => {
    clearTimeout(saveTimer)
    saveTimer = setTimeout(save, 400)
  }
  const titleInput = h('input.title-input', {
    type: 'text', placeholder: 'Title', 'aria-label': 'Title', autocomplete: 'off', maxlength: '200',
    oninput: scheduleSave,
    onchange: () => save(),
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
  const deleteButton = h('button.danger', { type: 'button', onclick: () => deleteOpen() }, 'Delete')
  const pane = h('main.pane', {},
    h('header.bar', {},
      h('button.back', { type: 'button', 'aria-label': 'Back to the list', onclick: () => select(null) }, '‹ Notes'),
      h('span.spacer'),
      h('button', { type: 'button', title: 'Search in this note (Ctrl+F)', onclick: () => editor.toggleSearch() }, 'Find'),
      h('button', { type: 'button', onclick: () => showHistory() }, 'History'),
      deleteButton,
    ),
    banner,
    h('div.heading', {}, titleInput, tagRow, backlinks),
    editorHost,
  )
  const shell = h('div.shell', {},
    h('aside.sidebar', {},
      updateBar,
      h('header.bar', {}, h('button.grow', { type: 'button', onclick: () => openSearch(null) }, 'New search'), h('button.primary.grow', { type: 'button', onclick: () => newNote() }, 'New note')),
      searchBox,
      tagBar,
      selectBar,
      list,
      h('footer.bar', {}, status, h('span.spacer'), h('button.link', { type: 'button', onclick: () => showSettings() }, 'Settings')),
    ),
    pane,
    empty,
    toast,
  )

  const editor = createEditor(editorHost, {
    onChange: scheduleSave,
    links: {
      targets: () =>
        notes.list().filter((note) => note.id !== openId).map((note) => ({ id: note.id, title: note.title, detail: note.untitled ? note.preview.slice(0, 40) : undefined })),
      title: (id) => notes.get(id)?.title ?? null,
      create(title) {
        inBin = false
    const id = notes.create('')
        notes.patch(id, { title })
        return id
      },
      open(id) {
        if (notes.get(id)) select(id)
        else say('The note this link pointed to has been deleted.')
      },
    },
  })

  function renderBacklinks() {
    const from = openId ? notes.linkingTo(openId) : []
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
    const importPicker = h('input.hidden', { type: 'file', 'aria-label': 'Backup file', accept: '.txt,.json,.zip,application/zip,application/json,text/plain', onchange: () => { const [file] = importPicker.files; close(); if (file) showImport(file) } })
    dialog.append(importPicker)
    const twoStepHint = h('span.hint', {}, 'Signing in also asks for a code from an authenticator app on your phone.')
    const twoStepButton = h('button', { type: 'button', disabled: true }, 'Checking…')
    twoStepOn(notes.link).then((on) => {
      twoStepHint.textContent = on ? 'On. Signing in asks for a code from your authenticator app.' : twoStepHint.textContent
      twoStepButton.textContent = on ? 'Turn off…' : 'Turn on…'
      twoStepButton.disabled = false
      twoStepButton.onclick = () => { close(); showTwoStep(on) }
    }).catch((error) => { twoStepButton.textContent = 'Unavailable'; twoStepHint.textContent = error?.message || String(error) })
    const assistance = h('input', { type: 'checkbox', onchange: () => { notes.setSetting('typingAssistance', assistance.checked); applySettings() } })
    assistance.checked = notes.settings().typingAssistance
    dialog.append(
      h('header.bar', {}, h('strong', {}, 'Settings'), h('span.spacer'), h('button', { type: 'button', onclick: close }, 'Close')),
      h('div.body', {},
        h('label.option', {}, assistance, h('span', {}, h('strong', {}, 'Spelling and autocorrect'), h('span.hint', {}, 'Let the browser check spelling, correct and capitalise while you type. Applies to all your devices.'))),
        h('hr'),
        h('div.option', {}, h('span', {}, h('strong', {}, 'Import from Standard Notes'), h('span.hint', {}, 'Choose a decrypted backup: the zip, or the “Standard Notes Backup and Import File.txt” inside it.'))),
        h('button', { type: 'button', onclick: () => importPicker.click() }, 'Choose a backup…'),
        h('div.option', {}, h('span', {}, h('strong', {}, 'Export all notes'), h('span.hint', {}, 'A zip with one Markdown file per note, readable without mysync. Keep one somewhere that is not this browser or your server.'))),
        h('button', { type: 'button', onclick: () => { close(); exportNotes() } }, 'Export…'),
        h('hr'),
        h('div.option', {}, h('span', {}, h('strong', {}, 'Password'), h('span.hint', {}, 'Changing it signs your other devices out; they sign in again with the new one.'))),
        h('button', { type: 'button', onclick: () => { close(); showPassword() } }, 'Change password…'),
        h('hr'),
        h('div.option', {}, h('span', {}, h('strong', {}, 'Two-step sign-in'), twoStepHint)),
        twoStepButton,
        h('hr'),
        h('p.hint', {}, 'Signed in as ', h('strong', {}, session.username), ' on ', new URL(session.server).host),
        h('button', { type: 'button', onclick: () => { close(); signOut() } }, 'Sign out'),
      ),
    )
    shell.append(dialog)
    dialog.addEventListener('close', close)
    dialog.showModal()
  }

  function exportNotes() {
    save()
    const all = notes.list()
    const link = h('a', { href: URL.createObjectURL(exportZip(all)), download: `mysync-notes-${new Date().toISOString().slice(0, 10)}.zip` })
    link.click()
    setTimeout(() => URL.revokeObjectURL(link.href), 60000)
    say(`Exported ${all.length === 1 ? '1 note' : `${all.length} notes`}. The file is not encrypted: keep it somewhere safe.`)
  }

  /** A small dialog with a form: `fields` go above the message and the button. */
  function formDialog(title, fields, action, run) {
    const dialog = h('dialog.settings')
    const close = () => dialog.remove()
    const message = h('p.message', { role: 'status' })
    const submit = h('button.primary', { type: 'submit' }, action)
    const onsubmit = async (event) => {
      event.preventDefault()
      submit.disabled = true
      try {
        if ((await run(message)) !== false) close()
      } catch (error) {
        message.textContent = error?.message || String(error)
      }
      submit.disabled = false
    }
    dialog.append(
      h('header.bar', {}, h('strong', {}, title), h('span.spacer'), h('button', { type: 'button', onclick: close }, 'Close')),
      h('form.body.fields', { onsubmit }, fields, message, submit),
    )
    shell.append(dialog)
    dialog.addEventListener('close', close)
    dialog.showModal()
    return { close, message }
  }

  function showPassword() {
    const current = h('input', { type: 'password', name: 'current', autocomplete: 'current-password', required: true })
    const next = h('input', { type: 'password', name: 'new', autocomplete: 'new-password', required: true })
    const repeat = h('input', { type: 'password', name: 'repeat', autocomplete: 'new-password', required: true })
    formDialog('Change password', [
      h('label', {}, 'Current password', current),
      h('label', {}, 'New password', next),
      h('label', {}, 'Repeat new password', repeat),
      h('p.hint', {}, 'Nobody can reset this password for you: if you forget it, your notes cannot be recovered.'),
    ], 'Change password', async (message) => {
      if (next.value !== repeat.value) return (message.textContent = 'The two new passwords are not the same.'), false
      if (next.value.length < 10) return (message.textContent = 'Use at least 10 characters; this password protects everything.'), false
      message.textContent = 'Making the new keys…'
      try {
        await changePassword(notes.link, current.value, next.value)
      } catch (error) {
        if (error?.status !== 401) throw error
        return (message.textContent = 'The current password is not right.'), false
      }
      say('Your password is changed. Your other devices will ask for the new one.')
    })
    current.focus()
  }

  async function showTwoStep(on) {
    const code = codeInput()
    code.required = true
    const wrong = (error, message) => {
      if (!error?.data?.wrong_code) throw error
      message.textContent = 'That code is not right, or was used already. Wait for the next one.'
      code.value = ''
      code.focus()
      return false
    }
    if (on) {
      formDialog('Turn off two-step sign-in', [
        h('p.hint', {}, 'Signing in will ask for your password only.'),
        h('label', {}, 'Code from your authenticator app', code),
      ], 'Turn off', async (message) => {
        try {
          await twoStepDisable(notes.link, code.value)
        } catch (error) {
          return wrong(error, message)
        }
        say('Two-step sign-in is off.')
      })
      code.focus()
      return
    }
    let setup
    try {
      setup = await twoStepSetup(notes.link)
    } catch (error) {
      say(error?.message || String(error))
      return
    }
    const qr = qrcode(0, 'M')
    qr.addData(setup.uri)
    qr.make()
    formDialog('Turn on two-step sign-in', [
      h('p.hint', {}, 'Scan this with an authenticator app (on a phone, ', h('a', { href: setup.uri }, 'open it in the app'), '), or type the key in by hand.'),
      h('img.qr', { src: qr.createDataURL(5, 10), alt: 'QR code for the authenticator app', width: '180', height: '180' }),
      h('code.secret', { 'aria-label': 'Key' }, setup.secret.replace(/(.{4})/g, '$1 ').trim()),
      h('label', {}, 'Then enter the code the app shows', code),
      h('p.hint', {}, 'If you lose the app, you cannot sign in on a new device; whoever runs the server can turn this off again (mysync two-step-off).'),
    ], 'Turn on', async (message) => {
      try {
        await twoStepEnable(notes.link, code.value)
      } catch (error) {
        return wrong(error, message)
      }
      say('Two-step sign-in is on.')
    })
    code.focus()
  }

  /** Reads a backup, says what is in it, and imports it once that is confirmed. */
  async function showImport(file) {
    const dialog = h('dialog.settings')
    const close = () => dialog.remove()
    const body = h('div.body', {}, h('p.hint', {}, 'Reading the backup…'))
    dialog.append(h('header.bar', {}, h('strong', {}, 'Import from Standard Notes'), h('span.spacer'), h('button', { type: 'button', onclick: close }, 'Close')), body)
    shell.append(dialog)
    dialog.addEventListener('close', close)
    dialog.showModal()
    let found
    try {
      found = readStandardNotes(await backupText(file), cleanTag)
    } catch (error) {
      body.replaceChildren(h('p.message', {}, error?.message || String(error)))
      return
    }
    const { counts } = found
    const have = new Set(notes.sources())
    const fresh = found.notes.filter((note) => !have.has(note.source)).length
    const line = (n, one, many) => `${n} ${n === 1 ? one : many}`
    body.replaceChildren(
      h('p', {}, h('strong', {}, line(counts.notes, 'note', 'notes')), ` with ${line(counts.tags, 'tag', 'tags')} in this backup.`),
      h('ul.import-facts', {},
        fresh < counts.notes && h('li', {}, `${line(counts.notes - fresh, 'is', 'are')} already here from an earlier import and will be left alone.`),
        counts.converted > 0 && h('li', {}, `${line(counts.converted, 'note', 'notes')} from the block editor will be turned into Markdown.`),
        counts.toCheck > 0 && h('li', {}, `${line(counts.toCheck, 'note is', 'notes are')} in a format that is not Markdown (rich text, spreadsheet, tasks…). They come over as they are, tagged #${CHECK_TAG}.`),
        counts.trashed > 0 && h('li', {}, `${line(counts.trashed, 'note', 'notes')} in the trash will be skipped.`),
        counts.files > 0 && h('li', {}, `${line(counts.files, 'file', 'files')} cannot be imported; mysync has no attachments.`),
      ),
      h('p.hint', {}, 'Titles, tags, dates and links between notes are kept. Nothing is changed in Standard Notes.'),
      h('button.primary', { type: 'button', disabled: !fresh, onclick: () => {
        save()
        const added = notes.importNotes(found.notes)
        close()
        say(`Imported ${line(added, 'note', 'notes')}.`)
      } }, fresh ? `Import ${line(fresh, 'note', 'notes')}` : 'Nothing new to import'),
    )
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

  function openSearch(view) {
    searching = true
    editingView = view?.id ?? null
    builder.open(view?.query ?? null)
    viewName.value = view?.name ?? ''
    renderSearch()
    renderList()
    builder.focus()
  }

  function closeSearch() {
    searching = false
    editingView = null
    renderSearch()
    renderList()
  }

  function renderSearch() {
    searchBox.classList.toggle('hidden', !searching)
    searchTitle.textContent = editingView ? 'Edit view' : 'Search'
    saveViewButton.textContent = editingView ? 'Save view' : 'Save as view'
    saveViewButton.disabled = !viewName.value.trim() || describeQuery(builder.query).blank
    deleteViewButton.classList.toggle('hidden', !editingView)
  }

  function saveView() {
    const name = viewName.value.trim()
    if (!name || describeQuery(builder.query).blank) return
    viewId = notes.saveView(editingView, name, JSON.stringify(builder.query))
    tagFilter = null
    closeSearch()
  }

  function deleteView() {
    const view = notes.views().find(({ id }) => id === editingView)
    if (!view || !confirm(`Delete the view “${view.name}”?\n\nThe notes it shows are not touched.`)) return
    notes.remove(view.id)
    if (viewId === view.id) viewId = null
    closeSearch()
  }

  /** Whether the list shows the bin. */
  let inBin = false
  /** Choosing several notes: whether that is going on, which are chosen, and the one chosen last. */
  let selecting = false
  const picked = new Set()
  let lastPicked = null
  /** The notes the list is about, drawn or not. */
  let shownNotes = []
  const LIST_PAGE = 100
  let listChoice = ''
  let listPages = 1

  function renderList() {
    const all = notes.list()
    const bin = notes.bin()
    const tags = notes.tags()
    const views = notes.views().filter((view) => view.query)
    if (tagFilter && !tags.some(({ tag }) => tag === tagFilter)) tagFilter = null
    if (viewId && !views.some(({ id }) => id === viewId)) viewId = null
    const view = views.find(({ id }) => id === viewId)
    const row = (label, count, selected, choose, extra) =>
      h('li', { class: selected && !searching ? 'selected' : '' },
        h('button', { type: 'button', title: extra?.title, onclick: () => { searching = false; editingView = null; inBin = false; choose(); renderSearch(); renderList() } }, h('span.name', {}, label), h('span.count', {}, String(count))),
        extra?.edit && h('button.edit', { type: 'button', 'aria-label': `Edit the view ${label}`, onclick: extra.edit }, 'Edit'),
      )
    tagBar.replaceChildren(...[
      row('All notes', all.length, !tagFilter && !viewId && !inBin, () => { tagFilter = viewId = null }),
      views.length > 0 && h('li.label', {}, 'Views'),
      ...views.map((each) =>
        row(each.name, each.count, each.id === viewId, () => { tagFilter = null; viewId = each.id === viewId ? null : each.id }, { title: each.description, edit: () => openSearch(each) })),
      views.length > 0 && tags.length > 0 && h('li.label', {}, 'Tags'),
      ...tags.map(({ tag, count }) => row(`#${tag}`, count, tag === tagFilter, () => { viewId = null; tagFilter = tag === tagFilter ? null : tag })),
      (bin.length > 0 || inBin) && h('li.label', {}, 'Deleted'),
      (bin.length > 0 || inBin) && row('Bin', bin.length, inBin, () => { tagFilter = viewId = null; inBin = true }),
    ].filter(Boolean))
    const found = searching ? notes.matching(builder.query) : view ? notes.matching(view.query) : null
    const shown = inBin && !searching ? bin : all.filter((note) => (found ? found.has(note.id) : !tagFilter || note.tags.includes(tagFilter)))
    // A long list is drawn a page at a time; the page count starts over when the choice changes.
    const choice = JSON.stringify([searching && builder.query, viewId, tagFilter, inBin])
    if (choice !== listChoice) { listChoice = choice; listPages = 1; selecting = false }
    shownNotes = shown
    for (const id of [...picked]) if (!selecting || !shown.some((note) => note.id === id)) picked.delete(id)
    list.classList.toggle('selecting', selecting)
    renderSelectBar()
    const drawn = shown.slice(0, listPages * LIST_PAGE)
    list.replaceChildren(
      ...drawn.map((note) =>
        h('li', { class: selecting ? (picked.has(note.id) ? 'picked' : '') : note.id === openId ? 'selected' : '' },
          h('button', { type: 'button', ...(selecting && { role: 'checkbox', 'aria-checked': String(picked.has(note.id)) }), onclick: (event) => (selecting ? pick(note.id, event.shiftKey) : select(note.id)) },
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
    if (inBin && !searching && shown.length) {
      list.prepend(h('li.bin-head', {},
        h('span', {}, 'Notes stay here until you empty the bin.'),
        h('button.danger', { type: 'button', onclick: () => emptyBin() }, 'Empty bin')))
    }
    if (shown.length > drawn.length) {
      list.append(h('li.more', {}, h('button', { type: 'button', onclick: () => { listPages += 1; renderList() } },
        `Show more (${shown.length - drawn.length} not shown)`)))
    }
    if (!shown.length) list.append(h('li.none', {}, inBin && !searching ? 'The bin is empty.' : all.length ? 'No note matches.' : 'No notes yet.'))
  }

  function renderSelectBar() {
    const some = picked.size > 0
    const ids = () => [...picked]
    const done = (text) => { selecting = false; renderList(); if (text) say(text) }
    const action = (label, run, kind = '') => h(`button${kind}`, { type: 'button', disabled: !some, onclick: run }, label)
    selectBar.classList.toggle('hidden', !shownNotes.length)
    if (!selecting) {
      selectBar.replaceChildren(
        h('span', {}, howMany(shownNotes.length)),
        h('span.spacer'),
        h('button.link', { type: 'button', onclick: () => { save(); selecting = true; lastPicked = null; renderList() } }, 'Select'),
      )
      return
    }
    const all = picked.size === shownNotes.length
    selectBar.replaceChildren(
      h('div.selectbar-row', {},
        h('strong', { role: 'status' }, `${picked.size} selected`),
        h('button.link', { type: 'button', onclick: () => { if (all) picked.clear(); else for (const note of shownNotes) picked.add(note.id); renderList() } }, all ? 'Select none' : `Select all ${shownNotes.length}`),
        h('span.spacer'),
        h('button.link', { type: 'button', onclick: () => done() }, 'Done'),
      ),
      h('div.selectbar-row', {}, inBin && !searching
        ? action('Restore', () => done(`${howMany(notes.restoreAll(ids()))} restored.`))
        : [
          action('Delete', () => {
            if (picked.has(openId)) { clearTimeout(saveTimer); openId = null; select(null) }
            done(`${howMany(notes.trashAll(ids()))} moved to the bin.`)
          }, '.danger'),
          action('Add tag', () => tagPicked(true)),
          action('Remove tag', () => tagPicked(false)),
        ]),
    )
  }

  /** Ticks a note, or unticks it; with Shift, everything between it and the one before. */
  function pick(id, range) {
    const at = (which) => shownNotes.findIndex((note) => note.id === which)
    if (range && lastPicked && at(lastPicked) >= 0) {
      const [from, to] = [at(lastPicked), at(id)].sort((a, b) => a - b)
      for (const note of shownNotes.slice(from, to + 1)) picked.add(note.id)
    } else if (picked.has(id)) picked.delete(id)
    else picked.add(id)
    lastPicked = id
    renderList()
  }

  /** Asks for a tag, and adds it to the chosen notes or takes it off them. */
  function tagPicked(add) {
    const ids = [...picked]
    const chosen = shownNotes.filter((note) => picked.has(note.id))
    const known = add ? notes.tags().map(({ tag }) => tag) : [...new Set(chosen.flatMap((note) => note.tags))].sort()
    if (!add && !known.length) return say('The selected notes have no tags.')
    const field = add
      ? h('input', { type: 'text', required: true, list: 'bulk-tags', autocapitalize: 'none', autocomplete: 'off', spellcheck: 'false' })
      : h('select', {}, known.map((tag) => h('option', { value: tag }, `#${tag}`)))
    formDialog(`${add ? 'Add a tag to' : 'Remove a tag from'} ${howMany(ids.length)}`, [
      h('label', {}, 'Tag', field),
      add && h('datalist', { id: 'bulk-tags' }, known.map((tag) => h('option', { value: tag }))),
    ].filter(Boolean), add ? 'Add tag' : 'Remove tag', (message) => {
      const tag = cleanTag(field.value)
      if (!tag) {
        message.textContent = 'Type a tag.'
        return false
      }
      const changed = notes.tagAll(ids, tag, add)
      selecting = false
      renderList()
      say(add ? `#${tag} added to ${howMany(changed)}.` : `#${tag} removed from ${howMany(changed)}.`)
    })
    field.focus()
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
    deleteButton.classList.toggle('hidden', !!note?.trashedAt)
    banner.classList.toggle('hidden', !note?.conflictOf && !note?.trashedAt)
    if (note?.trashedAt) {
      banner.replaceChildren(h('strong', {}, 'In the bin. '), 'This note was deleted; it is kept until the bin is emptied. ',
        h('button.link', { type: 'button', onclick: () => restoreOpen() }, 'Restore'))
      return
    }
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
      titleInput.value = note.ownTitle
      tagInput.value = ''
    }
    renderList()
    renderBanner()
    renderTags()
    renderBacklinks()
  }

  function newNote() {
    save()
    const id = notes.create('')
    if (tagFilter && !searching) notes.patch(id, { tags: [tagFilter] })
    select(id)
    titleInput.focus()
  }

  function deleteOpen() {
    if (!openId) return
    const note = notes.get(openId)
    save()
    clearTimeout(saveTimer)
    const id = openId
    openId = null
    notes.trash(id)
    select(null)
    if (notes.get(id)) say(`“${note.title}” is in the bin.`)
  }

  function restoreOpen() {
    if (!openId) return
    save()
    notes.restore(openId)
    if (!notes.bin().length) inBin = false
    say('Restored.')
    renderList()
    renderBanner()
  }

  function emptyBin() {
    const bin = notes.bin()
    const many = bin.length === 1 ? 'the note' : `the ${bin.length} notes`
    if (!bin.length || !confirm(`Delete ${many} in the bin for good?\n\nThis cannot be undone.`)) return
    if (bin.some((note) => note.id === openId)) {
      clearTimeout(saveTimer)
      openId = null
    }
    notes.emptyBin()
    inBin = false
    select(openId)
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
                    // Links are shown by the current title of their target, as in the editor.
                    h('pre', {}, version.note.text.replace(/\[\[([0-9a-f-]{36})\]\]/g, (whole, target) => `[[${notes.get(target)?.title ?? 'deleted note'}]]`)),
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
    releaseTab()
    await notes.writes
    records.close()
    endSession(notes.link)
    clearSession()
    await deleteRecords(session).catch(() => {})
    await showSignIn(session)
  }

  notes.addEventListener('change', () => { renderList(); renderStatus(); renderBanner() })
  notes.addEventListener('status', renderStatus)
  // A tab left open keeps running the version it was loaded with. Look now
  // and then whether a newer one is out, and offer to reload.
  const runningBuild = `${document.querySelector('script[type=module]')?.getAttribute('src')} ${document.querySelector('link[rel=stylesheet]')?.getAttribute('href')}`
  async function checkForUpdate() {
    if (document.visibilityState !== 'visible' || !updateBar.isConnected) return
    try {
      const { build } = await (await fetch('version.json', { cache: 'no-store' })).json()
      updateBar.classList.toggle('hidden', !build || build === runningBuild)
    } catch {}
  }
  document.addEventListener('visibilitychange', checkForUpdate)
  setInterval(checkForUpdate, 30 * 60 * 1000)
  setTimeout(checkForUpdate, 60 * 1000)

  notes.addEventListener('synced', ({ detail: outcome }) => {
    if (outcome.refused?.length) {
      // The server offered something no device of this account made.
      const n = outcome.refused.length
      say(`The server offered a deletion or an older version of ${n === 1 ? 'a note' : `${n} notes`} that did not come from your devices. Your ${n === 1 ? 'version was' : 'versions were'} kept.`)
    }
    if (openId && !notes.get(openId)) {
      // Deleted on another device.
      openId = null
      select(null)
    } else if (openId && outcome.changed.includes(openId)) {
      const note = notes.get(openId)
      editor.merge(note.text)
      if (titleInput.value !== note.ownTitle) titleInput.value = note.ownTitle
    }
    renderList()
    renderBanner()
    renderTags()
    renderBacklinks()
    editor.refreshLinks()
    applySettings()
    if (outcome.conflicts.length) say('A note was changed on two devices at once. Both versions were kept; look for “Conflict copy”.')
    else if (outcome.unreadable.length) say('Some notes on the server could not be read with this account’s key.')
    else if (outcome.server_rolled_back) say('The server had lost recent changes; this device is sending them again.')
  })
  notes.addEventListener('signedout', async () => {
    // The session ended on the server. The notes stay in this browser,
    // unsent changes included, and sync again after signing in.
    notes.stop()
    releaseTab()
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

  notes.convertTitleLinks()
  show(shell)
  select(null)
  applySettings()
  renderStatus()
  notes.start()
  // For tests and for debugging in the console.
  window.mysync = { notes, editor }
}

const howMany = (n) => `${n} note${n === 1 ? '' : 's'}`
const count = (n) => `${n} change${n === 1 ? '' : 's'}`

function when(ms) {
  const date = new Date(ms)
  const today = new Date().toDateString() === date.toDateString()
  return today ? date.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : date.toLocaleDateString()
}

boot().catch((error) => {
  show(h('div.signin', {}, h('h1', {}, 'mysync'), h('p.message', {}, `The app could not start: ${error?.message || error}`)))
})
