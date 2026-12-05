import { new_account, sign_in_keys, unwrap_master_key } from './core/mysync_core.js'
import { api } from './api.js'

// Stretching the password takes a second or two and blocks the page while it
// runs; this lets a "working" message appear first.
const nextFrame = () => new Promise((resolve) => setTimeout(resolve, 30))

export async function signIn(server, username, password) {
  username = username.trim().toLowerCase()
  const kdf = await api(server, 'GET', `/v1/auth/params?username=${encodeURIComponent(username)}`)
  await nextFrame()
  const keys = JSON.parse(sign_in_keys(password, kdf))
  const login = JSON.parse(await api(server, 'POST', '/v1/login', { body: { username, auth_key: keys.auth_key } }))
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
