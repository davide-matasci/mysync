# Running the server on myos

The server is one static binary and one database file. On myos it runs in
the Alpine root of the Linux layer, next to Caddy, which provides HTTPS.
The same steps work on any Linux machine: drop the `linux --root $A` prefix
and the `$A` in paths.

It can also run as a myos program, with no Linux layer: see "Natively on
myos" at the end.

Everything lives in two places:

| Path (inside the Alpine root) | What |
| --- | --- |
| `/opt/mysync/` | the binary, `run.sh`, `update.sh` |
| `/var/lib/mysync/` | `env` (settings), `mysync.sqlite` (all data), `mysync.log`, `backups/` |

## 1. Install

As root on myos:

```sh
A=/data/alpine
R=https://raw.githubusercontent.com/my2791/mysync/main/server/deploy
mkdir -p $A/opt/mysync $A/var/lib/mysync
cd $A/opt/mysync
curl -fLO https://github.com/my2791/mysync/releases/latest/download/mysync-linux-x86_64
mv mysync-linux-x86_64 mysync && chmod +x mysync
curl -fLO $R/run.sh && curl -fLO $R/update.sh
cat > $A/var/lib/mysync/env <<'EOF'
MYSYNC_LISTEN=127.0.0.1:3100
MYSYNC_ORIGINS=https://myapp.matasci.xyz
EOF
```

`MYSYNC_ORIGINS` is the address the web app is served from (without a path);
only pages from there may talk to the server from a browser.

## 2. Try it

```sh
linux --root /data/alpine /opt/mysync/mysync --version
linux --root /data/alpine sh /opt/mysync/run.sh &
sleep 2; curl -s http://127.0.0.1:3100/v1/info     # {"registration_open":true,...}
```

## 3. HTTPS

DNS: an A record `mysync` pointing at the machine. Then add a block to
`/data/alpine/etc/caddy/Caddyfile` and reload Caddy:

```
mysync.matasci.xyz {
	reverse_proxy 127.0.0.1:3100
}
```

```sh
linux --root /data/alpine caddy reload --config /etc/caddy/Caddyfile
curl -s https://mysync.matasci.xyz/v1/health        # ok
```

## 4. Start at boot

Append to `/data/etc/rc.local`, next to the other services:

```sh
linux --root /data/alpine sh /opt/mysync/run.sh > /dev/null 2>&1 &
```

## 5. Create your account

Open the web app (https://myapp.matasci.xyz), enter `https://mysync.matasci.xyz` as the server, and
choose "Create an account". The first account closes registration.

## Updating

Every change to `main` that touches the server publishes a new release.

```sh
linux --root /data/alpine sh /opt/mysync/update.sh
```

It downloads and verifies the latest binary, backs up the database to
`/var/lib/mysync/backups/` (the newest five are kept), swaps the binary,
restarts and checks that the server answers; if not, it puts the old binary
back. `update.sh rollback` does that by hand.

## Backups

All data is `/var/lib/mysync/mysync.sqlite`. For a consistent copy while the
server runs:

```sh
linux --root /data/alpine sh -c 'MYSYNC_DATA=/var/lib/mysync/mysync.sqlite /opt/mysync/mysync backup /var/lib/mysync/copy.sqlite'
```

The command replaces the copy that was there, so it can run on a schedule.
Copy that file off the machine regularly. It holds only encrypted data, but
without it and without a device that still has the notes, they are gone.

To go back to a backup, stop the server and put the copy in the place of
`mysync.sqlite`. Always restore a copy made this way, not a plain copy of the
database file: a backup is marked as a database of its own, which is how the
devices notice that the server went back in time and send again everything
they have.

An older `mysync` refuses to start on a database a newer one has changed. If
`update.sh rollback` ends that way, restore the backup `update.sh` made just
before the update (the newest in `/var/lib/mysync/backups/`).

## Sign-in protection

Too many wrong passwords or codes are refused for a while: 10 from one
address in 15 minutes, 50 on one account in an hour. The server takes the
visitor's address from the `X-Forwarded-For` header, and only when the
connection comes from the machine itself, which is how Caddy's `reverse_proxy`
reaches it. Nothing has to be set up.

If the authenticator app for two-step sign-in is lost, turn it off here:

```sh
linux --root /data/alpine sh -c 'MYSYNC_DATA=/var/lib/mysync/mysync.sqlite /opt/mysync/mysync two-step-off USERNAME'
```

## Natively on myos, without the Linux layer

The server is also built as a myos program, `mysync-myos-x86_64`
(`server/myos/README.md`). It needs no Alpine root: everything is under
`/data/mysync`, and the scripts find that out themselves on myos.

| Path | What |
| --- | --- |
| `/data/mysync/` | the binary, `run.sh`, `update.sh` |
| `/data/mysync/data/` | `env` (settings), `mysync.sqlite` (all data), `mysync.log`, `backups/` |

Install, as root on myos:

```sh
R=https://raw.githubusercontent.com/my2791/mysync/main/server/deploy
mkdir -p /data/mysync/data && cd /data/mysync
curl -fLO https://github.com/my2791/mysync/releases/latest/download/mysync-myos-x86_64
mv mysync-myos-x86_64 mysync && chmod +x mysync
curl -fLO $R/run.sh && curl -fLO $R/update.sh
printf 'MYSYNC_LISTEN=127.0.0.1:3100\nMYSYNC_ORIGINS=https://myapp.matasci.xyz\n' > data/env
./mysync --version
sh run.sh &
sleep 2; curl -s http://127.0.0.1:3100/v1/info
```

Caddy stays where it is, in the Alpine root, and reaches the server at
`127.0.0.1:3100` as before. To start it at boot, in `/data/etc/rc.local`:

```sh
sh /data/mysync/run.sh > /dev/null 2>&1 &
```

Everything else is the same without the `linux --root /data/alpine` prefix:
`sh /data/mysync/update.sh`, `sh /data/mysync/run.sh restart`,
`MYSYNC_DATA=/data/mysync/data/mysync.sqlite /data/mysync/mysync backup FILE`.

### Moving a server from the Linux layer

Move the database itself, not a backup of it: a backup counts as a new
database, and every device would send everything again.

1. Stop the old server for good: take its line out of `/data/etc/rc.local`,
   kill its `run.sh` (the loop that restarts it; `ps` shows it), then the
   server:
   ```sh
   kill "$(cat /data/alpine/var/lib/mysync/mysync.pid)"
   ```
2. Keep a copy to go back to, then move the database and the settings:
   ```sh
   A=/data/alpine/var/lib/mysync
   cp $A/mysync.sqlite /data/mysync-before-native.sqlite
   mkdir -p /data/mysync/data
   mv $A/mysync.sqlite* $A/env /data/mysync/data/
   ```
3. Install and start as above, without writing `data/env` again, and put
   the new line in `/data/etc/rc.local`.

To go back, stop the native server the same way, move the files back and
start the old one.
