#!/usr/bin/env bash
# Full eMMC backup of the SATS Mentra mirror over Rockusb.
# READ-ONLY: the only device command used is `rkdeveloptool rl` (read LBA). Never wl/ef/wlx/ul/db here.
# Precondition: mirror is in maskrom and the loader is already running (`db` done, `rfi` answers).
# Resumable: finished chunks with the correct size are skipped.
# Usage: backup-emmc.sh <outdir>
set -euo pipefail

OUT=${1:?usage: backup-emmc.sh <outdir>}
HERE=$(cd "$(dirname "$0")" && pwd)
RK=rkdeveloptool
CHUNK=4194304          # sectors per chunk = 2 GiB
mkdir -p "$OUT"; cd "$OUT"
exec > >(tee -a backup.log) 2>&1

rl() {  # rl <start> <count> <file>  — read with timeout, verify size, retry up to 3 times
  local s=$1 c=$2 f=$3 want=$(( $2 * 512 )) try
  if [[ -f $f && $(stat -c %s "$f") -eq $want ]]; then echo "skip  $f"; return 0; fi
  for try in 1 2 3; do
    rm -f "$f.tmp"
    echo "read  $f  lba=$s count=$c  (try $try)  $(date +%T)"
    if timeout $(( 300 + c / 2048 )) $RK rl "$s" "$c" "$f.tmp" >/dev/null \
       && [[ -f $f.tmp && $(stat -c %s "$f.tmp") -eq $want ]]; then
      mv "$f.tmp" "$f"; return 0
    fi
    echo "  FAILED (try $try)"; sleep 3
  done
  echo "GIVING UP on $f"; exit 1
}

# 1. Total size from the device
TOTAL=$(timeout 30 $RK rfi | grep -i 'Sectors' | grep -o '[0-9]\+' | head -1 || true)
if [[ -z $TOTAL ]]; then
  echo "Could not parse sector count from rfi; output was:"; timeout 30 $RK rfi; exit 1
fi
echo "total sectors: $TOTAL ($(( TOTAL * 512 )) bytes)"

# 2. GPT head -> region list (covers the whole disk, gap-checked)
rl 0 34 gpt_head.bin
python3 -I "$HERE/gpt_regions.py" gpt_head.bin "$TOTAL" > regions.tsv
cat regions.tsv

# 3. Read every region, large ones in chunks
: > ORDER.txt
while IFS=$'\t' read -r label start count; do
  if (( count <= CHUNK )); then
    rl "$start" "$count" "$label.img"; echo "$label.img" >> ORDER.txt
  else
    off=0; i=0
    while (( off < count )); do
      n=$(( count - off < CHUNK ? count - off : CHUNK ))
      f=$(printf '%s.part%03d.img' "$label" "$i")
      rl $(( start + off )) "$n" "$f"; echo "$f" >> ORDER.txt
      off=$(( off + n )); i=$(( i + 1 ))
    done
  fi
done < regions.tsv

# 4. Size check + hashes
sum=0; while read -r f; do sum=$(( sum + $(stat -c %s "$f") )); done < ORDER.txt
echo "total bytes on disk: $sum  expected: $(( TOTAL * 512 ))"
(( sum == TOTAL * 512 )) || { echo "SIZE MISMATCH"; exit 1; }
echo "hashing files..."
xargs -a ORDER.txt sha256sum > SHA256SUMS
echo "hashing full image (concatenation in ORDER.txt order)..."
xargs -a ORDER.txt cat | sha256sum | sed 's/-$/FULL_EMMC_CONCAT/' > FULL.sha256
cat FULL.sha256
echo "BACKUP DONE $(date)"
