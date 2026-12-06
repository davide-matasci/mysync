// The account page: where an account is made, and where its password and
// its two-step sign-in are changed, for the notes and the vault alike. Its
// sign-in is the site's: signed in here is signed in to the apps.

import init, { Session } from '../core/mysync_core.js'
import { createAccount, maySignOut, signIn, signOut, signOutOthers, signedOutByServer, twoStepOn } from '../account.js'
import { passwordForm, signInForm, twoStepForm } from '../account-forms.js'
import { h } from '../dom.js'
import { appMenu } from '../menu.js'
import { loadSession, saveSession, watchSession } from '../storage.js'

const root = document.getElementById('app')
const show = (...content) => root.replaceChildren(...content)

async function boot() {
  await init({ module_or_path: WASM_FILE })
  // An app that sends someone here says which account: #server=…&username=…
  const from = new URLSearchParams(location.hash.slice(1))
  history.replaceState(null, '', location.pathname)
  // Signed in or out on another page of the site: this one follows.
  watchSession(() => location.reload())
  const session = loadSession()
  if (session?.token) await showAccount(session)
  else showSignIn({ server: from.get('server') || session?.server || '', username: from.get('username') || session?.username || '' })
}

function showSignIn(last, notice = '') {
  show(signInForm({
    here: 'account',
    title: 'mysync account',
    intro: 'One account for your notes and your passwords. Signing in here signs you in to both.',
    last,
    notice,
    create: 'Your password encrypts your notes and logins on your device before they are sent. Nobody can reset it for you: if you forget it, they cannot be recovered.',
    async enter(server, username, password, code, creating) {
      const session = await (creating ? createAccount(server, username, password) : signIn(server, username, password, code))
      saveSession(session)
      await showAccount(session, creating ? 'Your account is made, and you are signed in to your notes and passwords.' : '')
    },
  }))
}

async function showAccount(session, notice = '') {
  const link = new Session(JSON.stringify(session))
  const said = h('p.said', { role: 'status' }, notice)
  const say = (text) => (said.textContent = text)
  const page = h('main.account')

  function leave(notice) {
    link.free()
    showSignIn(session, notice)
  }

  const twoStepState = h('span.hint', {}, 'Checking…')
  const twoStepButton = h('button', { type: 'button', disabled: true }, 'Turn on…')
  const setTwoStep = (on) => {
    twoStepState.textContent = on ? 'On: signing in asks for a code from your authenticator app as well.' : 'Off: signing in asks for your password only.'
    twoStepButton.textContent = on ? 'Turn off…' : 'Turn on…'
    twoStepButton.disabled = false
    twoStepButton.onclick = () => twoStepForm({ link, parent: page, say, on, changed: setTwoStep })
  }

  const othersButton = h('button', { type: 'button' }, 'Sign them out')
  othersButton.onclick = async () => {
    if (!confirm('Sign out every other device and browser?\n\nThey keep their notes and logins, and ask for your password again.')) return
    othersButton.disabled = true
    try {
      await signOutOthers(link)
      say('Your other devices and browsers are signed out. This one stays signed in.')
    } catch (error) {
      if (error?.status === 401) {
        signedOutByServer(session)
        return leave('You were signed out. Sign in again.')
      }
      say(error?.message || String(error))
    }
    othersButton.disabled = false
  }

  page.append(
    h('h1', {}, 'mysync account'),
    h('p.who', {}, 'Signed in as ', h('strong', {}, session.username), ' on ', new URL(session.server).host, '.'),
    h('section', {},
      h('span', {}, h('strong', {}, 'Password'), h('span.hint', {}, 'The one password for your notes and your passwords. Changing it signs your other devices out.')),
      h('button', { type: 'button', onclick: () => passwordForm({ link, parent: page, say }) }, 'Change…'),
    ),
    h('section', {}, h('span', {}, h('strong', {}, 'Two-step sign-in'), twoStepState), twoStepButton),
    h('section', {},
      h('span', {}, h('strong', {}, 'Other devices'), h('span.hint', {}, 'For a phone that is lost or a browser left signed in: ends every sign-in but this one. If someone may know your password, change it instead.')),
      othersButton,
    ),
    said,
    h('footer', {},
      h('button', { type: 'button', onclick: () => { if (!maySignOut()) return; signOut(session, link); leave() } }, 'Sign out'),
    ),
    appMenu('account'),
  )
  show(page)
  try {
    setTwoStep(await twoStepOn(link))
  } catch (error) {
    if (error?.status === 401) {
      signedOutByServer(session)
      return leave('You were signed out. Sign in again.')
    }
    twoStepState.textContent = error?.message || String(error)
  }
}

boot().catch((error) => show(h('p.loading', {}, error?.message || String(error))))
