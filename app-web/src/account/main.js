// The account page: where an account is made, and where its password and
// its two-step sign-in are changed, for the notes and the vault alike.
//
// It keeps nothing in the browser: the sign-in lasts until the page is
// closed or reloaded, and the server is told when it is over.

import init, { Session } from '../core/mysync_core.js'
import { createAccount, endSession, signIn, twoStepOn } from '../account.js'
import { passwordForm, signInForm, twoStepForm } from '../account-forms.js'
import { h } from '../dom.js'

const root = document.getElementById('app')
const show = (...content) => root.replaceChildren(...content)

/** Links to the apps this page was built to know, if any. */
const apps = () => [NOTES_URL && h('a', { href: NOTES_URL }, 'Notes'), VAULT_URL && h('a', { href: VAULT_URL }, 'Passwords')].filter(Boolean)

async function boot() {
  await init({ module_or_path: WASM_FILE })
  // An app that sends someone here says which account: #server=…&username=…
  const from = new URLSearchParams(location.hash.slice(1))
  history.replaceState(null, '', location.pathname)
  showSignIn({ server: from.get('server') || '', username: from.get('username') || '' })
}

function showSignIn(last, notice = '') {
  const form = signInForm({
    title: 'mysync account',
    intro: 'One account for your notes and your passwords. Sign in to change its password or its two-step sign-in.',
    last,
    notice,
    create: 'Your password encrypts your notes and logins on your device before they are sent. Nobody can reset it for you: if you forget it, they cannot be recovered.',
    async enter(server, username, password, code, creating) {
      const session = await (creating ? createAccount(server, username, password) : signIn(server, username, password, code))
      await showAccount(session, creating ? 'Your account is made. Sign in to the apps with it.' : '')
    },
  })
  const links = apps()
  if (links.length) form.append(h('p.hint.apps', {}, links))
  show(form)
}

async function showAccount(session, notice = '') {
  const link = new Session(JSON.stringify(session))
  const said = h('p.said', { role: 'status' }, notice)
  const say = (text) => (said.textContent = text)
  const page = h('main.account')

  let over = false
  function leave(notice) {
    if (over) return
    over = true
    removeEventListener('pagehide', bye)
    link.free()
    showSignIn(session, notice)
  }
  // Closing the page ends the session on the server too.
  const bye = () => {
    const request = JSON.parse(link.logout_request())
    fetch(request.url, { method: request.method, headers: { authorization: `Bearer ${request.token}` }, keepalive: true }).catch(() => {})
    leave()
  }
  addEventListener('pagehide', bye)

  // A new password signs every session out but the one that set it; this
  // page has no use for that one either.
  const passwordChanged = () => {
    endSession(link)
    leave('Your password is changed. Every device, and this page, will ask for the new one.')
  }

  const twoStepState = h('span.hint', {}, 'Checking…')
  const twoStepButton = h('button', { type: 'button', disabled: true }, 'Turn on…')
  const setTwoStep = (on) => {
    twoStepState.textContent = on ? 'On: signing in asks for a code from your authenticator app as well.' : 'Off: signing in asks for your password only.'
    twoStepButton.textContent = on ? 'Turn off…' : 'Turn on…'
    twoStepButton.disabled = false
    twoStepButton.onclick = () => twoStepForm({ link, parent: page, say, on, changed: setTwoStep })
  }

  page.append(
    h('h1', {}, 'mysync account'),
    h('p.who', {}, 'Signed in as ', h('strong', {}, session.username), ' on ', new URL(session.server).host, '.'),
    h('section', {},
      h('span', {}, h('strong', {}, 'Password'), h('span.hint', {}, 'The one password for your notes and your passwords. Changing it signs you out everywhere.')),
      h('button', { type: 'button', onclick: () => passwordForm({ link, parent: page, say, changed: passwordChanged }) }, 'Change…'),
    ),
    h('section', {}, h('span', {}, h('strong', {}, 'Two-step sign-in'), twoStepState), twoStepButton),
    said,
    h('footer', {},
      h('button', { type: 'button', onclick: () => { endSession(link); leave() } }, 'Sign out'),
      h('span.hint.apps', {}, apps()),
    ),
  )
  show(page)
  try {
    setTwoStep(await twoStepOn(link))
  } catch (error) {
    if (error?.status === 401) return leave('You were signed out. Sign in again.')
    twoStepState.textContent = error?.message || String(error)
  }
}

boot().catch((error) => show(h('p.loading', {}, error?.message || String(error))))
