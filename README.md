# mysync

Self-hosted, end-to-end-encrypted sync for personal data. Notes first;
calendar and contacts are meant to follow on the same foundation.

The server stores only encrypted blobs and cannot read them. The rule that
shapes everything else: **an edit is never silently lost.**

## Layout

| Folder | What it is |
| --- | --- |
| `core/` | Rust. The data model, the encryption and the sync rules. Used unchanged by the browser (as WebAssembly), by the server's tests, and later by native apps. |
| `server/` | Rust. Accounts, an append-only store of encrypted items (SQLite), and the web app, in one binary. |
| `app-web/` | The browser app: a thin JavaScript interface over `core`, with a Markdown editor (CodeMirror). |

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

```sh
sh scripts/build-web.sh               # core -> WebAssembly, then app-web/dist
cargo build --release -p mysync-server
MYSYNC_DATA=./mysync.sqlite target/release/mysync
```

Then open http://127.0.0.1:8080. Settings are environment variables; run
`mysync --help` for the list. By default only the first account can be
created; after that, registration is closed. Put the server behind a reverse
proxy that provides HTTPS: browsers only allow the encryption and storage the
app needs on HTTPS (or on localhost).

## Tests

```sh
cargo test                            # core rules, server, randomised multi-device runs
node app-web/test/e2e.mjs             # two browsers against a real server
```

`server/tests/no_data_loss.rs` drives three devices through hundreds of random
edits, syncs and lost responses, and checks that every line ever typed is
still there and that all devices agree.

## Not there yet

- Changing the password, and signing out other devices.
- Limits on sign-in attempts (put a rate limit in the reverse proxy for now).
- Paging: a sync sends everything new in one response.
- Attachments, sharing between accounts, native apps.
