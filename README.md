# mysync

Self-hosted, end-to-end-encrypted sync for personal data. Notes first;
calendar and contacts are meant to follow on the same foundation.

The server stores only encrypted blobs and cannot read them. The rule that
shapes everything else: **an edit is never silently lost.**

## Layout

| Folder | What it is |
| --- | --- |
| `core/` | Rust. The data model, the encryption and the sync rules. Used unchanged by the browser (as WebAssembly), by the server's tests, and later by native apps. |
| `server/` | Rust. Accounts and an append-only store of encrypted items (SQLite), in one binary. Runs on your own machine. |
| `app-web/` | The browser apps: thin JavaScript interfaces over `core`. The notes app, with a Markdown editor (CodeMirror), and the password vault (`app-web/src/vault`). Static files, hosted anywhere (GitHub Pages, for one). |

## How it works

**Keys.** The password never leaves the device. Argon2id stretches it into two
keys: one proves to the server that you know the password, the other unwraps
the account's random master key, which the server holds only in wrapped form.
Every item is sealed with XChaCha20-Poly1305 under the master key, bound to its
own id. If the password is forgotten, the data cannot be recovered.

**Items.** Everything is an item: an id and an encrypted payload. The type
("note", later "event", "contact") is inside the payload, so the server does
not even know what kind of thing it is storing.

**Sync.** Each account has a counter; every accepted change gets the next
number. A device sends its changes together with the number each one was based
on, and asks for everything newer than what it has seen.

**Conflicts.** The server applies a change only if the item is still at the
version the edit started from. Otherwise the change comes back with the version
that got there first, and the device resolves it, since only it can read the
data:

- edits to different fields or different lines are merged;
- edits that collide are both kept, one of them as a "conflict copy";
- an edit beats a deletion made elsewhere.

**History.** The server keeps every version it ever accepted, deletions
included. The web app can show them and restore one.

**Failures.** A change stays marked as unsent on the device until the server
confirms it, so a dropped connection or a crash only means sending it again.
If the server is restored from an older backup, devices notice and send
everything again.

## Building and running

Needs Rust (with the `wasm32-unknown-unknown` target), `wasm-bindgen-cli`
0.2.130 and Node.js 22.

The server and the web app are separate and are deployed separately.

**Server.** One binary, one database file:

```sh
cargo build --release -p mysync-server
MYSYNC_DATA=./mysync.sqlite target/release/mysync
```

Settings are environment variables; `mysync --help` lists them. By default
only the first account can be created; after that, registration is closed.
Put the server behind a reverse proxy that provides HTTPS. Set
`MYSYNC_ORIGINS` to the address the web app is served from (the notes app's
and the vault's, with a comma between them), so that no other site's pages
can talk to the API from a browser.

The `Server` workflow builds a static Linux binary on every change to `main`
and publishes it under Releases.

**Web app.** Static files:

```sh
MYSYNC_SERVER=https://sync.example.org sh scripts/build-web.sh   # -> app-web/dist and app-web/dist-vault
```

`MYSYNC_SERVER` is optional; it is the server address the sign-in screens
start with. An app must be served over HTTPS, or from localhost.

**Password vault.** `app-web/dist-vault` is a second web app, built by the
same command and hosted the same way at an address of its own. It keeps
logins (username, password, website, the key for one-time codes, notes) in
the same account as the notes: same server, same password, same encryption.
The notes apps do not show logins and the vault does not show notes. Unlike
the notes app, the vault keeps no key in the browser: it asks for the
password whenever it is opened and locks after five minutes without use.

**Account page.** Each app has the same small page at `account/`: the
place to create an account, change its password and turn two-step sign-in on
or off, for the notes and the vault alike. It keeps nothing in the browser;
closing the page signs it out. Changing the password there signs every
device out; the notes web app can also change it, and stays signed in.

**Menu.** The apps and the account page show one menu (Notes, Passwords,
Account; `app-web/src/menu.js`). Build with `NOTES_URL` and `VAULT_URL` set
to where the apps are served, and the menu of each leads to the other.

**Publishing.** On every change to `main`, the `Web app` workflow pushes
each app's built files to a repository of its own, whose GitHub Pages site
serves them (see the top of `.github/workflows/web.yml` for the one-time
setup).

## Changes

`main` only takes pull requests. The `CI` workflow tests each one (`Test`),
and the `Server` workflow builds the static binary for those that touch the
server (`Build`). Merging is what publishes: the web apps to GitHub Pages, the
server as a new release.

## Tests

```sh
cargo test                            # core rules, server, randomised multi-device runs
node app-web/test/e2e.mjs             # two browsers, web app and server on separate origins
node app-web/test/vault-e2e.mjs       # the password vault, beside the notes app
node app-web/test/account-e2e.mjs     # the account page, in the vault's account/
```

`server/tests/no_data_loss.rs` drives three devices through hundreds of random
edits, syncs and lost responses, and checks that every line ever typed is
still there and that all devices agree.

## Not there yet

- Changing the password, and signing out other devices.
- Limits on sign-in attempts (put a rate limit in the reverse proxy for now).
- Paging: a sync sends everything new in one response.
- Attachments, sharing between accounts, native apps.
