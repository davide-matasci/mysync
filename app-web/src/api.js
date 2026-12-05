// Talks to the server, which lives elsewhere than this app.

export class ApiError extends Error {
  constructor(status, message) {
    super(message)
    this.status = status
  }
}

/** Tidies what was typed as the server's address: `sync.example.org` works. */
export function serverUrl(text) {
  let url = text.trim().replace(/\/+$/, '')
  if (url && !/^https?:\/\//i.test(url)) url = `https://${url}`
  return url
}

/** `body` may be an object or an already-serialised JSON string. */
export async function api(server, method, path, { token, body } = {}) {
  const headers = {}
  if (body !== undefined) headers['content-type'] = 'application/json'
  if (token) headers.authorization = `Bearer ${token}`
  let response
  try {
    response = await fetch(server + path, {
      method,
      headers,
      body: body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body),
      cache: 'no-store',
    })
  } catch {
    throw new ApiError(0, 'The server cannot be reached.')
  }
  const text = await response.text()
  if (!response.ok) {
    let message = `The server answered with an error (${response.status}).`
    try {
      message = JSON.parse(text).error || message
    } catch {}
    throw new ApiError(response.status, message)
  }
  return text
}
