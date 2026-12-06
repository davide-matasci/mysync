// Only one tab of an app works on an account's records at a time; the newest one takes over.

let claim = 0

/** Takes the account for this tab; `onLost` runs when another tab takes it. */
export function claimTab(session, onLost, app = 'mysync') {
  if (!navigator.locks) return
  const mine = ++claim
  navigator.locks
    .request(`${app}:${session.username}@${session.server}`, { steal: true }, () => new Promise(() => {}))
    // Signing in again in this same tab takes the lock from its own earlier
    // claim; only a claim that is still this tab's latest has lost to another tab.
    .catch(() => mine === claim && onLost())
}

/** This tab no longer works on the account (signed out); losing the lock means nothing now. */
export const releaseTab = () => { claim += 1 }
