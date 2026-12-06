import { new_account, new_password, sign_in_keys, unwrap_master_key } from './core/mysync_core.js'
import { api } from './api.js'

// Stretching the password takes a second or two and blocks the page while it
// runs; this lets a "working" message appear first.
const nextFrame = () => new Promise((resolve) => setTimeout(resolve, 30))

/** The keys a password gives for an account as it is on the server now. */
async function passwordKeys(server, username, password) {
  const kdf = await api(server, 'GET', `/v1/auth/params?username=${encodeURIComponent(username)}`)
  await nextFrame()
  return JSON.parse(sign_in_keys(password, kdf))
}

/**
 * `code` is the one from the authenticator app. Where it is needed and
 * missing, the error has `data.code_required`.
 */
export async function signIn(server, username, password, code = '') {
  username = username.trim().toLowerCase()
  const keys = await passwordKeys(server, username, password)
  const body = { username, auth_key: keys.auth_key, totp: code.trim() || undefined }
  const login = JSON.parse(await api(server, 'POST', '/v1/login', { body }))
  const masterKey = unwrap_master_key(keys.wrap_key, login.wrapped_master_key)
  return { server, username, token: login.token, masterKey }
}

export async function createAccount(server, username, password) {
  username = username.trim().toLowerCase()
  await nextFrame()
  const account = JSON.parse(new_account(username, password))
  await api(server, 'POST', '/v1/register', { body: account.request })
  return signIn(server, username, password)
}

export async function registrationOpen(server) {
  if (!server) return false
  try {
    return JSON.parse(await api(server, 'GET', '/v1/info')).registration_open === true
  } catch {
    return false
  }
}

/** Sets a new password. The notes' key stays; it is wrapped with the new password. */
export async function changePassword(session, currentPassword, newPassword) {
  const keys = await passwordKeys(session.server, session.username, currentPassword)
  await nextFrame()
  const body = { auth_key: keys.auth_key, ...JSON.parse(new_password(newPassword, session.masterKey)) }
  await api(session.server, 'POST', '/v1/password', { token: session.token, body })
}

/** Whether two-step sign-in is on for the account. */
export async function twoStepOn(session) {
  return JSON.parse(await api(session.server, 'GET', '/v1/account', { token: session.token })).two_step === true
}

/** Starts turning two-step sign-in on: `{ secret, uri }` for the authenticator app. */
export async function twoStepSetup(session) {
  return JSON.parse(await api(session.server, 'POST', '/v1/totp/setup', { token: session.token, body: {} }))
}

export const twoStepEnable = (session, code) => api(session.server, 'POST', '/v1/totp/enable', { token: session.token, body: { code } })
export const twoStepDisable = (session, code) => api(session.server, 'POST', '/v1/totp/disable', { token: session.token, body: { code } })
