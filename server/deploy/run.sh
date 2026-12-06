#!/bin/sh
# Runs the mysync server and restarts it whenever it exits.
#   sh /opt/mysync/run.sh            # run (stays in the foreground)
#   sh /opt/mysync/run.sh restart    # after editing /var/lib/mysync/env
# Settings: /var/lib/mysync/env. Log: /var/lib/mysync/mysync.log
set -u
APP=/opt/mysync
DATA=/var/lib/mysync
PIDFILE="$DATA/mysync.pid"

if [ "${1:-}" = restart ]; then
  [ -s "$PIDFILE" ] && kill "$(cat "$PIDFILE")" 2>/dev/null \
    && echo "server stopped; run.sh brings it back in 2s" \
    || echo "no running server found ($PIDFILE)"
  exit 0
fi

mkdir -p "$DATA" && cd "$DATA" || exit 1
while :; do
  (
    set -a
    [ -f "$DATA/env" ] && . "$DATA/env"
    MYSYNC_DATA="${MYSYNC_DATA:-$DATA/mysync.sqlite}"
    set +a
    exec "$APP/mysync"
  ) >> "$DATA/mysync.log" 2>&1 &
  echo $! > "$PIDFILE"
  wait $!
  status=$?
  echo "$(date) server exited ($status), restarting in 2s" >> "$DATA/mysync.log"
  sleep 2
done
