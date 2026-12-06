// A tab left open keeps running the version it was loaded with. Looks now
// and then whether a newer one is out, and offers to reload.

import { h } from './dom.js'

/**
 * The bar that offers the new version of the app `name`, hidden until there
 * is one. `settle` runs before the page reloads, to store what is open.
 */
export function updateNotice(name, settle) {
  const reload = async () => {
    await settle()
    location.reload()
  }
  const bar = h('div.update.hidden', { role: 'status' }, `A new version of ${name} is ready.`, h('button', { type: 'button', onclick: reload }, 'Reload'))
  const running = `${document.querySelector('script[type=module]')?.getAttribute('src')} ${document.querySelector('link[rel=stylesheet]')?.getAttribute('href')}`
  async function check() {
    if (document.visibilityState !== 'visible' || !bar.isConnected) return
    try {
      const { build } = await (await fetch('version.json', { cache: 'no-store' })).json()
      bar.classList.toggle('hidden', !build || build === running)
    } catch {}
  }
  document.addEventListener('visibilitychange', check)
  setInterval(check, 30 * 60 * 1000)
  setTimeout(check, 60 * 1000)
  return bar
}
