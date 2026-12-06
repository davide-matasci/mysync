// Accounts: the steps are the core's (client.rs); this carries them out.

import { SignIn, check, register_request, registration_open, registration_request, unlock } from './core/mysync_core.js'
import { core, send } from './api.js'

// Stretching the password takes a second or two and blocks the page while it
// runs; this lets a "working" message appear first.
const nextFrame = () => new Promise((resolve) => setTimeout(resolve, 30))

/**
 * `code` is the one from the authenticator app. Where it is needed and
 * missing, the error has `data.code_required`.
 */
export async function signIn(server, username, password, code = '') {
  const steps = new SignIn(server, username)
  try {
    const params = await send(steps.params_request())
    await nextFrame()
    const login = await send(core(() => steps.login_request(password, code, params)))
    return JSON.parse(core(() => steps.session(login)))
  } finally {
    steps.free()
  }
}

/**
 * Signing in for an app that locks: the session to work with now, and the
 * same sign-in with the key put away, to keep (`locked`).
 */
export async function signInLocked(server, username, password, code = '') {
  const steps = new SignIn(server, username)
  try {
    const params = await send(steps.params_request())
    await nextFrame()
    const login = await send(core(() => steps.login_request(password, code, params)))
    return { session: JSON.parse(core(() => steps.session(login))), locked: JSON.parse(core(() => steps.locked(login))) }
  } finally {
    steps.free()
  }
}

/** Opens a locked sign-in with the password; no server is asked. */
export async function unlockSession(locked, password) {
  await nextFrame()
  return JSON.parse(core(() => unlock(JSON.stringify(locked), password)))
}

export async function createAccount(server, username, password) {
  await nextFrame()
  const answer = await send(core(() => register_request(server, username, password)))
  core(() => check(answer))
  return signIn(server, username, password)
}

export async function registrationOpen(server) {
  if (!server) return false
  return registration_open(await send(registration_request(server)))
}

/** Sets a new password. The notes' key stays; it is wrapped with the new password. */
export async function changePassword(link, currentPassword, newPassword) {
  const params = await send(link.password_params_request())
  await nextFrame()
  const answer = await send(core(() => link.password_request(currentPassword, newPassword, params)))
  core(() => check(answer))
}

/** Whether two-step sign-in is on for the account. */
export async function twoStepOn(link) {
  const answer = await send(link.account_request())
  return core(() => link.two_step_on(answer))
}

/** Starts turning two-step sign-in on: `{ secret, uri }` for the authenticator app. */
export async function twoStepSetup(link) {
  const answer = await send(core(() => link.two_step_setup_request()))
  return JSON.parse(core(() => link.two_step_setup(answer)))
}

export async function twoStepEnable(link, code) {
  const answer = await send(core(() => link.two_step_enable_request(code)))
  core(() => check(answer))
}

export async function twoStepDisable(link, code) {
  const answer = await send(core(() => link.two_step_disable_request(code)))
  core(() => check(answer))
}

/** Tells the server the session is over. */
export const endSession = (link) => send(link.logout_request())
