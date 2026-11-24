#!/usr/bin/env bash
# Weekly release watcher for the mirror's Android 17 GSI: runs `gsi-update.sh check` and sends a desktop notification
# (notify-send) only when a newer release exists. Up to date, or an error (offline, rate limit): no notification, the
# output goes to stdout/stderr (the journal when run by systemd/gsi-watch.service). Nothing is downloaded or installed.
# Settings: the same config/env as gsi-update.sh (GSI_WORK, GSI_VARIANT, GSI_MATCH, ...).
# Usage: gsi-watch.sh            (systemd: tools/linux/systemd/gsi-watch.{service,timer}, see docs/linux-notes.md)
set -euo pipefail
HERE=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
rc=0; out=$("$HERE/gsi-update.sh" check 2>&1) || rc=$?
printf '%s\n' "$out"
case $rc in
  10)
    latest=$(sed -n 's/^Latest: *//p' <<<"$out" | head -1)
    if command -v notify-send >/dev/null; then
      notify-send -a "SATS mirror" -i software-update-available -u normal \
        "New Android 17 GSI release" "${latest}
Build it with: gsi-update.sh build" || echo "notify-send failed (no desktop session?)" >&2
    else echo "notify-send not installed: new release not shown on the desktop" >&2; fi;;
  0|3) ;;                      # up to date / nothing recorded as installed yet
  *) echo "gsi-update.sh check failed (exit $rc)" >&2; exit "$rc";;
esac
