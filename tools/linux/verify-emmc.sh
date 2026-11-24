#!/usr/bin/env bash
# Independent second read of every backup file except cache/userdata, compared by SHA-256.
# READ-ONLY: only `rkdeveloptool rl`. Usage: verify-emmc.sh <backupdir> (temp files go next to it, not inside it)
set -euo pipefail
B=${1:?usage: verify-emmc.sh <backupdir>}
cd "$B"
T=$(mktemp -d -p "$PWD/.." verify.XXXX)   # outside the backup dir, so copying it while verifying is safe
trap 'rm -rf "$T"' EXIT
ok=0; bad=0
while IFS=$'\t' read -r label start count; do
  case $label in *cache*|*userdata*) echo "skip  $label"; continue;; esac
  # chunk the same way as the backup script and compare each chunk
  CHUNK=4194304; off=0; i=0
  while (( off < count )); do
    n=$(( count - off < CHUNK ? count - off : CHUNK ))
    if (( count <= CHUNK )); then f="$label.img"; else f=$(printf '%s.part%03d.img' "$label" "$i"); fi
    tries=0
    until timeout $(( 300 + n / 2048 )) rkdeveloptool rl $(( start + off )) "$n" "$T/x.img" >/dev/null; do
      tries=$((tries+1)); (( tries < 3 )) || { echo "READ FAILED  $f (3 tries)"; echo "verify: read failure at $f" > VERIFY.txt; exit 1; }
      echo "retry $f"; sleep 5
    done
    a=$(sha256sum < "$T/x.img" | cut -d' ' -f1); b=$(grep "  $f\$" SHA256SUMS | cut -d' ' -f1)
    if [[ $a == "$b" ]]; then echo "OK    $f"; ok=$((ok+1)); else echo "DIFF  $f  live=$a backup=$b"; bad=$((bad+1)); fi
    rm -f "$T/x.img"; off=$(( off + n )); i=$(( i + 1 ))
  done
done < regions.tsv
echo "verify: $ok OK, $bad DIFF" | tee VERIFY.txt
(( bad == 0 ))
