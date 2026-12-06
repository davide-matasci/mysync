// The one menu of the mysync apps: Notes, Passwords, Account. Every app and
// the account page show this same one. The apps are folders of one site,
// side by side.

import { h } from './dom.js'

const pages = [
  ['notes', 'Notes'],
  ['vault', 'Passwords'],
  ['account', 'Account'],
]

/**
 * The account page's address. With an account, the page starts with its
 * server and username filled in; they go after the #, which no server is sent.
 */
export function accountHref(account) {
  return account?.server ? `../account/#${new URLSearchParams({ server: account.server, username: account.username })}` : '../account/'
}

/** `here` is the page that shows the menu: 'notes', 'vault' or 'account'. */
export function appMenu(here, account) {
  return h('nav.apps', { 'aria-label': 'mysync' },
    pages.map(([id, name]) => h('a', { href: id === 'account' ? accountHref(account) : `../${id}/`, 'aria-current': id === here && 'page' }, name)),
  )
}
