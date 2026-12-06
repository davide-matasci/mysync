// The one menu of the mysync apps: Notes, Passwords, Account. Every app and
// the account page show this same one.
//
// The build says which app this is (APP) and where the other one is
// published (NOTES_URL, VAULT_URL); an app with no address is left out. The
// account page is the folder account/ of whichever app shows the menu.

import { h } from './dom.js'

const apps = [
  ['notes', 'Notes', NOTES_URL],
  ['vault', 'Passwords', VAULT_URL],
]

/**
 * The account page's address, seen from `here`; with an account, the page
 * starts with its server and username filled in. They go after the #, which
 * no server is sent.
 */
export function accountHref(here, account) {
  const page = here === 'account' ? './' : 'account/'
  return account?.server ? `${page}#${new URLSearchParams({ server: account.server, username: account.username })}` : page
}

/** `here` is what shows the menu: 'notes', 'vault' or 'account'. */
export function appMenu(here, account) {
  const link = (name, href, current) => h('a', { href, 'aria-current': current && 'page' }, name)
  return h('nav.apps', { 'aria-label': 'mysync' },
    apps
      .filter(([id, , url]) => id === APP || url)
      .map(([id, name, url]) => link(name, id !== APP ? `${url}/` : here === 'account' ? '../' : './', id === here)),
    link('Account', accountHref(here, account), here === 'account'),
  )
}
