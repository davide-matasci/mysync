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

/**
 * The one place for the account in an app's settings: the way to the
 * account page, where the password, two-step sign-in and signing out are.
 */
export function accountSetting(account) {
  return [
    h('div.option', {}, h('span', {}, h('strong', {}, 'Account'), h('span.hint', {}, 'Password, two-step sign-in and signing out, for your notes and your passwords alike.'))),
    h('a.button', { href: accountHref(account) }, 'Open the account page'),
  ]
}

/** `here` is the page that shows the menu: 'notes', 'vault' or 'account'. */
export function appMenu(here, account) {
  return h('nav.apps', { 'aria-label': 'mysync' },
    pages.map(([id, name]) => h('a', { href: id === 'account' ? accountHref(account) : `../${id}/`, 'aria-current': id === here && 'page' }, name)),
  )
}
