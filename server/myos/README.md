# The server as a native myos program

`sh server/myos/build.sh` builds the server for myos's own Rust target,
`x86_64-unknown-myos-mlibc`: one static binary that runs on myos without its
Linux layer. CI builds it with every release as `mysync-myos-x86_64`
(`.github/workflows/server.yml`); `server/deploy/README.md` says how to run
it.

## What it is built from

| | |
| --- | --- |
| `myos.env` | the myos branch it is built against, and the libc crate myos's patch is for |
| `build.sh` | fetches the newest myos tree its CI has built, and what it built from it (the Rust `std`, the C library mlibc, the unwinder), then runs cargo with the pinned nightly |
| `port-crates.py` | adds `target_os = "myos"` to the crates that list the systems they know: libc (myos's own patch), getrandom, mio (epoll and eventfd), socket2 and tokio |

The server's own code is the same as on Linux. Two things differ in the
build, both because of the toolchain myos pins: no LTO (the prebuilt `std`
has no bitcode), and tokio at `opt-level = 1` (that nightly crashes
compiling it at 2 or 3, for Linux too).

A bump of tokio, mio, socket2 or getrandom can move the lines
`port-crates.py` changes: it then stops with the rule that found nothing.

## Which myos

`MYOS_REF` in `myos.env` is `master`: every build takes the newest commit
of myos's `master` that its CI has built, and says which
(`build: myos COMMIT`). myos's CI takes hours after a change to its C
library, so for a commit its registry does not have yet the build goes
back, up to ten commits, to the newest one it has. A commit there instead
of `master` pins the build to it.

The binary carries its C library, so the machine it runs on needs a myos as
new as the one it was built against only when the kernel's interface
changed in between.

The build refuses a myos without its fix for duplicated non-blocking
sockets (myos pull request 831): the server would freeze on the first
SIGTERM instead of shutting down.

## How it was tried

CI cannot run the binary. It was tried by hand on myos in QEMU (x86_64,
the database on an ext2 disk), on 2026-12-07:

- the five web end-to-end suites (`app-web/test/*-e2e.mjs`) against the
  server running on myos;
- `mysync backup`, `two-step-off`, a restart after `kill -9`;
- `run.sh`, `run.sh restart`, `update.sh` and `update.sh rollback`.

To do it again: build myos (`cargo build` there), boot it with a virtio
disk and `-netdev user,hostfwd=tcp:127.0.0.1:3100-:3100`, copy the binary in
with `curl`, and point the tests at it.
