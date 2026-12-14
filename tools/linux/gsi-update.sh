#!/usr/bin/env bash
# Keep the mirror's Android 17 DSU guest up to date: watch Doze-off's Infinity-X A17 Treble GSI releases, build a mirror
# image from a release with the existing gsi-*.sh scripts, and swap it into the DSU slot without touching the guest's data.
#
# Usage: gsi-update.sh check
#          Ask the GitHub releases API for the newest A17 release with a <variant> arm64 asset and compare it with the
#          installed one (state file). Exit 0 = up to date, 10 = newer release(s), 3 = nothing recorded as installed yet.
#        gsi-update.sh build [<tag> | <local .img.xz or raw .img>] [--out FILE] [--fix SCRIPT]... [--keep-raw] [--force] [--dry-run]
#          Default: the newest release. Downloads (or reuses) the asset, checks it against the API digest (or a
#          SHA256SUMS next to a local archive), unpacks it to a temp file and builds a NEW image:
#          gsi-prep.sh -> gsi-mirror-extras.sh -> gsi-a17-bpf-fix.sh -> gsi-strip-extras.sh -> extra fixes,
#          then e2fsck -fn, size check, <img>.sha256 and <img>.info (provenance). The source is never modified.
#        gsi-update.sh install <img> [--no-sticky] [--yes] [--dry-run]
#          From whatever runs now (A17 guest or stock Android 10): go to stock Android 10, adb root, dd the image over
#          /data/gsi/dsu/system_gsi.img.0000 (same size only; guest userdata is kept), verify sha256, one-shot boot
#          (gsi_tool enable -s), wait for boot_completed, health checks; only then back to Android 10 for a sticky
#          `gsi_tool enable` and one more boot. Any failure leaves the mirror on Android 10 and prints the rollback
#          (= the same install command with the previous image). Asks for confirmation before changing the device.
#        gsi-update.sh status                       print the state file and the images in the work dir
#        gsi-update.sh mark-installed <img> [--tag TAG]   record an image as installed without touching the device
#
# Settings: environment variables, or KEY=value lines in ${XDG_CONFIG_HOME:-~/.config}/sats-mirror/gsi-update.conf
# (environment wins; GSI_UPDATE_CONF points elsewhere). Big files go to GSI_WORK, which needs ~10 GB free per build.
#   GSI_WORK      work dir: downloads (dl/<tag>/), images, logs/, state file   [~/.local/share/sats-mirror-gsi]
#   VENDOR_IMG    vendor.img from the eMMC backup (recipe prerequisites)        [$GSI_WORK/vendor/vendor.img]
#   VENDOR_CIL    vendor_sepolicy.cil from that vendor.img                      [$GSI_WORK/vendor/vendor_sepolicy.cil]
#   GSI_REPO      GitHub repo [Doze-off/ProjectInfinity-X_gsi]   GSI_VARIANT  VANILLA | GAPPS | MICROG [VANILLA]
#   GSI_MATCH     regex a release name/tag must match [A17]      GSI_IMG_SIZE image size, = the DSU slot [4096M]
#   GSI_EXTRA_PROPS  EXTRA_PROPS for gsi-prep.sh [the Android 17 set from docs/linux-notes.md]
#   GSI_PIN_SECURITY_PATCH  YYYY-MM-DD: keep this security patch label (gsi-fixes.d/60-pin-security-patch). Needed
#                 when updating over existing guest data: keymaster@3.0 can't upgrade its keys to a newer patch level,
#                 so a newer label = "decryptWithKeystoreKey failed" and no boot. [unset = the release's own label]
#   EXTRA_FIXES   space-separated scripts run after the standard steps, each as `<script> <img> <repo dir>` (env:
#                 GSI_TAG, GSI_ASSET). Also every executable file in tools/linux/gsi-fixes.d/ and $GSI_WORK/fixes.d/,
#                 in name order. A fix must work on the unmounted image (debugfs), be idempotent, exit non-zero on error.
#   BOOT_TIMEOUT  seconds per boot [420]    EXPECT_RELEASE  [17]    WIFI_TIMEOUT [120]
#   HEALTH_PACKAGES  packages that must be installed in the guest [com.mentra.launcher com.mentra.fitness.screen org.sats.mirror.presence]
#   ANDROID_SERIAL   standard adb variable, needed only when more than one device is connected.
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
CONF=${GSI_UPDATE_CONF:-${XDG_CONFIG_HOME:-$HOME/.config}/sats-mirror/gsi-update.conf}
if [ -r "$CONF" ]; then   # KEY=value lines (also usable as a systemd EnvironmentFile); never sourced as code
  while IFS= read -r line || [ -n "$line" ]; do
    [[ $line =~ ^[[:space:]]*([A-Z_][A-Z0-9_]*)=(.*)$ ]] || continue
    k=${BASH_REMATCH[1]}; v=${BASH_REMATCH[2]}; v=${v%\"}; v=${v#\"}; v=${v%\'}; v=${v#\'}
    [[ -v $k ]] || export "$k=$v"
  done < "$CONF"
fi
GSI_WORK=${GSI_WORK:-${XDG_DATA_HOME:-$HOME/.local/share}/sats-mirror-gsi}
GSI_STATE=${GSI_STATE:-$GSI_WORK/gsi-update.state}
GSI_STATE_CACHE=${GSI_STATE_CACHE:-${XDG_STATE_HOME:-$HOME/.local/state}/sats-mirror/gsi-update.state}
VENDOR_IMG=${VENDOR_IMG:-$GSI_WORK/vendor/vendor.img}
VENDOR_CIL=${VENDOR_CIL:-$GSI_WORK/vendor/vendor_sepolicy.cil}
GSI_REPO=${GSI_REPO:-Doze-off/ProjectInfinity-X_gsi}
GSI_VARIANT=${GSI_VARIANT:-VANILLA}
GSI_MATCH=${GSI_MATCH:-A17}
GSI_IMG_SIZE=${GSI_IMG_SIZE:-4096M}
GSI_EXTRA_PROPS=${GSI_EXTRA_PROPS:-'debug.renderengine.backend=skiaglthreaded\nservice.sf.prime_shader_cache=0\ndebug.hwui.renderer=skiagl'}
EXTRA_FIXES=${EXTRA_FIXES:-}
BOOT_TIMEOUT=${BOOT_TIMEOUT:-420}
WIFI_TIMEOUT=${WIFI_TIMEOUT:-120}
EXPECT_RELEASE=${EXPECT_RELEASE:-17}
HEALTH_PACKAGES=${HEALTH_PACKAGES:-com.mentra.launcher com.mentra.fitness.screen org.sats.mirror.presence}
UA="gsi-update.sh (generic client)"
DSU_IMG=/data/gsi/dsu/system_gsi.img.0000
DEV_TMP=/data/local/tmp/gsi-update.img

die()  { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARNING: $*" >&2; }
need() { for t; do command -v "$t" >/dev/null || die "missing tool: $t"; done; }
bytes() { local s=$1; [[ $s =~ ^[0-9]+M$ ]] || die "GSI_IMG_SIZE must be in M, e.g. 4096M"; echo $(( ${s%M} * 1048576 )); }
human() { numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "$1 bytes"; }
sha() { sha256sum "$1" | cut -d' ' -f1; }

# ---------- state (key=value; the copy in ~/.local/state lets `check` work when the work disk is not mounted) ----------
state_get() {  # state_get <key> [file]
  local f=${2:-}
  if [ -z "$f" ]; then if [ -r "$GSI_STATE" ]; then f=$GSI_STATE; else f=$GSI_STATE_CACHE; fi; fi
  [ -r "$f" ] || return 0
  sed -n "s/^$1=//p" "$f" | tail -1
}
state_set() {  # state_set key=value ...   (rewrites the work-disk state, then copies it to the cache)
  [ -d "$GSI_WORK" ] || die "work dir $GSI_WORK not found (mount the work disk or set GSI_WORK)"
  local tmp; tmp=$(mktemp -p "$GSI_WORK" .state.XXXX)
  [ -r "$GSI_STATE" ] && cp "$GSI_STATE" "$tmp"
  for kv; do sed -i "/^${kv%%=*}=/d" "$tmp"; printf '%s\n' "$kv" >> "$tmp"; done
  sed -i "/^updated_at=/d" "$tmp"; echo "updated_at=$(date -Iseconds)" >> "$tmp"
  mv "$tmp" "$GSI_STATE"
  mkdir -p "$(dirname "$GSI_STATE_CACHE")" && cp "$GSI_STATE" "$GSI_STATE_CACHE"
}
sumfile() { local f; for f in "$1.sha256" "${1%.img}.sha256"; do [ -r "$f" ] && { echo "$f"; return; }; done; }
info_get() { [ -r "$1.info" ] && sed -n "s/^$2=//p" "$1.info" | tail -1 || true; }

# ---------- GitHub releases ----------
api() {
  curl -fsSL --retry 3 --connect-timeout 20 -A "$UA" -H 'Accept: application/vnd.github+json' \
       -H 'X-GitHub-Api-Version: 2022-11-28' "https://api.github.com/$1"
}
# TSV, newest first: tag, name, published_at, asset, size, sha256 (from the API digest, may be empty), url.
# A final line "#other<TAB>tag<TAB>name<TAB>published_at" names a newer release that does NOT match GSI_MATCH (e.g. A18).
releases_tsv() {
  local json; json=$(mktemp)
  if ! api "repos/$GSI_REPO/releases?per_page=40" > "$json"; then rm -f "$json"; die "GitHub API request failed (offline or rate-limited?)"; fi
  python3 -I - "$json" "$GSI_VARIANT" "$GSI_MATCH" <<'PY' || { rm -f "$json"; die "could not parse the releases list"; }
import json, re, sys
rels, var, match = json.load(open(sys.argv[1])), sys.argv[2], sys.argv[3]
pat = re.compile(r'arm64-ab-' + re.escape(var) + r'-[^/]*\.img\.xz$')
hit, other = [], []
for r in rels:
    if r.get('draft') or r.get('prerelease'):
        continue
    name = (r.get('name') or '').replace('\t', ' ')
    pub = r.get('published_at') or ''
    asset = next((a for a in r.get('assets', []) if pat.search(a['name'])), None)
    if re.search(match, name + ' ' + r['tag_name']) and asset:
        d = asset.get('digest') or ''
        hit.append((pub, r['tag_name'], name, asset['name'], str(asset['size']),
                    d.split(':', 1)[1] if d.startswith('sha256:') else '', asset['browser_download_url']))
    else:
        other.append((pub, r['tag_name'], name))
hit.sort(reverse=True)
for h in hit:
    print('\t'.join((h[1], h[2], h[0]) + h[3:]))
newest = hit[0][0] if hit else ''
newer = sorted((o for o in other if o[0] > newest), reverse=True)
if newer:
    print('\t'.join(('#other', newer[0][1], newer[0][2], newer[0][0])))
PY
  rm -f "$json"
}
age_days() { echo $(( ( $(date +%s) - $(date -d "$1" +%s) ) / 86400 )); }

cmd_check() {
  need curl python3
  local tsv; tsv=$(releases_tsv)
  local latest; latest=$(grep -v '^#' <<<"$tsv" | head -1 || true)
  [ -n "$latest" ] || die "no release in $GSI_REPO matches /$GSI_MATCH/ with an arm64-ab-$GSI_VARIANT asset"
  local tag name pub asset size digest url
  IFS=$'\t' read -r tag name pub asset size digest url <<<"$latest"
  local inst; inst=$(state_get installed_tag)
  echo "Upstream: $GSI_REPO  (variant $GSI_VARIANT, release filter /$GSI_MATCH/)"
  echo "Latest:   $tag  \"$name\"  published ${pub%T*} ($(age_days "$pub") days ago)"
  echo "          $asset  $(human "$size")  sha256 ${digest:-not published}"
  if [ -z "$inst" ]; then
    echo "Installed: unknown (no state in $GSI_STATE; record it with: gsi-update.sh mark-installed <img> --tag <tag>)"
    exit 3
  fi
  echo "Installed: $inst  ($(basename "$(state_get installed_image)"), health $(state_get installed_health), since $(state_get installed_at | cut -dT -f1))"
  local other; other=$(grep '^#other' <<<"$tsv" || true)
  [ -n "$other" ] && echo "Note:     newer release outside the filter: $(cut -f2 <<<"$other") \"$(cut -f3 <<<"$other")\" (not considered)"
  if [ "$tag" = "$inst" ]; then echo "=> up to date"; exit 0; fi
  echo "=> NEW release(s) since $inst:"
  local n=0 t nm p
  while IFS=$'\t' read -r t nm p _; do
    [ "$t" = "$inst" ] && break
    echo "   $t  \"$nm\"  ${p%T*}"; n=$((n+1))
  done < <(grep -v '^#' <<<"$tsv")
  (( $(age_days "$pub") < 7 )) && echo "   (the newest is under a week old; Doze-off often re-spins within days, waiting a little is fine)"
  echo "   build:   $0 build $tag"
  exit 10
}

# ---------- build ----------
cmd_build() {
  local src="" out="" force=0 keep_raw=0 dry=0 fixes=()
  while [ $# -gt 0 ]; do case $1 in
    --out) out=${2:?}; shift 2;; --fix) fixes+=("${2:?}"); shift 2;; --force) force=1; shift;;
    --keep-raw) keep_raw=1; shift;; --dry-run) dry=1; shift;; -*) die "unknown option $1";;
    *) [ -z "$src" ] || die "only one source"; src=$1; shift;; esac; done
  need debugfs e2fsck resize2fs dumpe2fs python3 unzip xz sha256sum
  [ -d "$GSI_WORK" ] || { [ $dry = 1 ] || mkdir -p "$GSI_WORK"; } || die "cannot create $GSI_WORK"
  [ -r "$VENDOR_IMG" ] || die "VENDOR_IMG not found: $VENDOR_IMG (vendor.img from the backup, see the recipe prerequisites)"
  [ -r "$VENDOR_CIL" ] || die "VENDOR_CIL not found: $VENDOR_CIL"
  for f in $EXTRA_FIXES; do fixes+=("$f"); done
  local d f; for d in "$HERE/gsi-fixes.d" "$GSI_WORK/fixes.d"; do
    [ -d "$d" ] || continue
    for f in "$d"/*; do [ -f "$f" ] && [ -x "$f" ] && fixes+=("$f"); done
  done
  for f in "${fixes[@]}"; do [ -x "$f" ] || die "extra fix is not an executable file: $f"; done

  # --- resolve the source: tag / newest release (API) or a local file ---
  local tag="" name="" pub="" asset="" size="" digest="" url="" archive="" expect="" expect_from=""
  if [ -n "$src" ] && [ -f "$src" ]; then
    archive=$(readlink -f "$src"); asset=$(basename "$archive")
    for f in "$(dirname "$archive")/SHA256SUMS" "$archive.sha256"; do
      [ -r "$f" ] || continue
      expect=$(awk -v n="$asset" '{sub(/^\*/,"",$2)} $2==n || ($2=="" && NF==1) {print $1}' "$f" | head -1)
      [ -n "$expect" ] && { expect_from=$f; break; }
    done
    local row; row=$( (releases_tsv 2>/dev/null || true) | awk -F'\t' -v a="${asset%.xz}" '$4==a || $4==a".xz"' | head -1)
    if [ -n "$row" ]; then
      IFS=$'\t' read -r tag name pub _ size digest url <<<"$row"
      if [[ $asset == *.xz && -n $digest ]]; then
        [ -z "$expect" ] || [ "$expect" = "$digest" ] || die "$expect_from ($expect) disagrees with the GitHub digest ($digest)"
        expect=$digest; expect_from="GitHub API digest"
      fi
    fi
    [ -n "$tag" ] || tag=$(grep -oE '20[0-9]{6}' <<<"$asset" | head -1 | sed -E 's/(....)(..)(..)/\1-\2-\3/' || true)
  else
    need curl
    local tsv row; tsv=$(releases_tsv | grep -v '^#' || true)
    if [ -z "$src" ]; then row=$(head -1 <<<"$tsv"); else row=$(awk -F'\t' -v t="$src" '$1==t' <<<"$tsv" | head -1); fi
    [ -n "$row" ] || die "no matching release ${src:+'$src' }in $GSI_REPO (/$GSI_MATCH/, $GSI_VARIANT)"
    IFS=$'\t' read -r tag name pub asset size digest url <<<"$row"
    [ -n "$digest" ] || warn "the API publishes no digest for $asset: only recording its sha256"
    expect=$digest; expect_from="GitHub API digest"
    archive=$(find "$GSI_WORK" -maxdepth 3 -name "$asset" -type f -size "${size}c" 2>/dev/null | head -1)
    [ -n "$archive" ] || archive=$GSI_WORK/dl/$tag/$asset
  fi
  local base ver date8
  ver=$(grep -oE 'Infinity-X-[0-9.]+' <<<"$asset" | sed 's/Infinity-X-//' || true)
  date8=$(grep -oE '20[0-9]{6}' <<<"$asset" | head -1 || true)
  base="infx-${ver:-unknown}-${date8:-${tag:-local}}-${GSI_VARIANT}"
  [[ $asset == *-${GSI_VARIANT}-* ]] || base="infx-${ver:-unknown}-${date8:-${tag:-local}}"
  out=${out:-$GSI_WORK/$base.img}
  [[ $out = /* ]] || out=$PWD/$out
  [ $force = 1 ] || [ ! -e "$out" ] || die "$out exists (use --force or --out)"

  echo "Release:  ${tag:-unknown} ${name:+\"$name\"}"
  echo "Source:   $archive${url:+  (from $url)}"
  echo "Checksum: ${expect:-none published} ${expect_from:+($expect_from)}"
  echo "Output:   $out  ($GSI_IMG_SIZE)"
  echo "Steps:    gsi-prep.sh -> gsi-mirror-extras.sh -> gsi-a17-bpf-fix.sh -> gsi-strip-extras.sh${fixes[*]:+ -> ${fixes[*]}}"
  if [ $dry = 1 ]; then echo "(dry run: nothing downloaded or built)"; return 0; fi

  local avail; avail=$(df -B1 --output=avail "$GSI_WORK" | tail -1)
  (( avail > 10 * 1024**3 )) || die "only $(human "$avail") free in $GSI_WORK; a build needs ~10 GB"
  if [ ! -f "$archive" ]; then
    mkdir -p "$(dirname "$archive")"
    echo "== download $asset ($(human "$size"))"
    curl -fL --retry 3 -C - -A "$UA" -o "$archive.part" "$url"
    mv "$archive.part" "$archive"
  fi
  echo "== sha256 of $asset"
  local got; got=$(sha "$archive")
  if [ -n "$expect" ]; then
    [ "$got" = "$expect" ] || die "checksum mismatch for $archive: $got, expected $expect ($expect_from)"
    echo "   OK $got ($expect_from)"
  else echo "   $got (nothing to compare with: recorded only)"; fi
  [ -n "$tag" ] && [[ $archive == "$GSI_WORK/dl/$tag/"* ]] && \
    { grep -qs "  $asset\$" "$GSI_WORK/dl/$tag/SHA256SUMS" || echo "$got  $asset" >> "$GSI_WORK/dl/$tag/SHA256SUMS"; }

  mkdir -p "$GSI_WORK/logs"
  local log; log=$GSI_WORK/logs/build-$(basename "$out" .img)-$(date +%Y%m%d-%H%M%S).log
  BUILD_TMP=$(mktemp -d -p "$GSI_WORK" .build.XXXX)
  trap 'rm -rf "$BUILD_TMP"' EXIT
  local part=$BUILD_TMP/$(basename "$out")
  echo "== building (log: $log)"
  KEEP_RAW=$keep_raw build_pipeline "$archive" "$part" "$tag" "$asset" "${fixes[@]}" 2>&1 | tee "$log"

  [ "$(stat -c %s "$part")" = "$(bytes "$GSI_IMG_SIZE")" ] || die "output size $(stat -c %s "$part") != $GSI_IMG_SIZE"
  e2fsck -fn "$part" >/dev/null 2>&1 || die "e2fsck -fn reports problems on the new image (see $log)"
  local isha; isha=$(sha "$part")
  mv -f "$part" "$out"
  echo "$isha  $(basename "$out")" > "$out.sha256"
  {
    echo "tag=$tag"; echo "release_name=$name"; echo "published_at=$pub"; echo "asset=$asset"; echo "asset_sha256=$got"
    echo "asset_checksum_source=${expect_from:-none}"; echo "raw_sha256=$(cat "$BUILD_TMP/raw.sha256")"
    echo "image_sha256=$isha"; echo "image_size=$GSI_IMG_SIZE"; echo "variant=$GSI_VARIANT"; echo "built_at=$(date -Iseconds)"
    echo "repo_rev=$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unknown)$(git -C "$REPO" status --porcelain 2>/dev/null | grep -q . && echo +dirty)"
    for f in gsi-prep.sh gsi-mirror-extras.sh gsi-a17-bpf-fix.sh gsi-strip-extras.sh patch-netbpfload-a17.py; do
      echo "script_sha256_$f=$(sha "$HERE/$f")"; done
    echo "extra_props=$GSI_EXTRA_PROPS"; echo "mirror_hw_decoders=${MIRROR_HW_DECODERS-avc}"
    for f in "${fixes[@]}"; do echo "extra_fix=$f $(sha "$f")"; done
    echo "log=$log"
  } > "$out.info"
  [ $keep_raw = 1 ] && mv "$BUILD_TMP/system.img" "$GSI_WORK/$(basename "${asset%.xz}")" 2>/dev/null || true
  echo "BUILD DONE: $out"
  echo "   sha256 $isha  (also in $out.sha256, provenance in $out.info)"
  echo "   install: $0 install $out --dry-run"
}

build_pipeline() {  # <archive> <out> <tag> <asset> [fix ...]
  local archive=$1 out=$2 tag=$3 asset=$4; shift 4
  local raw
  if [[ $archive == *.xz ]]; then
    echo "== unpack (xz -d) to a temp file"
    raw=$BUILD_TMP/system.img; xz -dc "$archive" > "$raw"
  else raw=$archive; fi   # a raw .img is only read (gsi-prep.sh copies it)
  sha "$raw" > "$BUILD_TMP/raw.sha256"; echo "   raw sha256 $(cat "$BUILD_TMP/raw.sha256")"
  echo "== [1/4] gsi-prep.sh"
  EXTRA_PROPS=$GSI_EXTRA_PROPS "$HERE/gsi-prep.sh" "$raw" "$VENDOR_CIL" "$out" "$GSI_IMG_SIZE"
  if [ "$raw" = "$BUILD_TMP/system.img" ] && [ "${KEEP_RAW:-0}" != 1 ]; then rm -f "$raw"; fi   # frees 3.5 GB early
  echo "== [2/4] gsi-mirror-extras.sh"
  "$HERE/gsi-mirror-extras.sh" "$out" "$VENDOR_IMG" "$REPO"
  echo "== [3/4] gsi-a17-bpf-fix.sh"
  "$HERE/gsi-a17-bpf-fix.sh" "$out" "$REPO"
  echo "== [4/4] gsi-strip-extras.sh"
  if [ "${MIRROR_STRIP-1}" != 1 ]; then echo "   MIRROR_STRIP=0: skipped"
  elif grep -q 'gsi-strip-extras.sh" "\$IMG"' "$HERE/gsi-mirror-extras.sh"; then echo "   already run by gsi-mirror-extras.sh (step 10)"
  else "$HERE/gsi-strip-extras.sh" "$out"; fi
  local f
  for f; do
    echo "== extra fix: $f"
    GSI_TAG=$tag GSI_ASSET=$asset "$f" "$out" "$REPO"
  done
  echo "== final e2fsck -fn"
  e2fsck -fn "$out" | tail -1
}

# ---------- device helpers (install) ----------
ash()  { adb shell "$@" 2>/dev/null | tr -d '\r'; }
prop() { ash getprop "$1"; }
boot_id() { ash cat /proc/sys/kernel/random/boot_id || true; }
wait_boot() {  # wait_boot <boot_id before the reboot>: until a NEW boot reports sys.boot_completed=1
  local old=$1 t0=$SECONDS bid
  while (( SECONDS - t0 < BOOT_TIMEOUT )); do
    if timeout 15 adb wait-for-device 2>/dev/null; then
      bid=$(boot_id)
      if [ -n "$bid" ] && [ "$bid" != "$old" ] && [ "$(prop sys.boot_completed)" = 1 ]; then
        echo "   booted: Android $(prop ro.build.version.release) after $((SECONDS - t0)) s"; return 0
      fi
    fi
    sleep 5
  done
  return 1
}
reboot_wait() { local b; b=$(boot_id); echo "== adb reboot"; adb reboot; wait_boot "$b"; }
to_root() {
  adb root >/dev/null 2>&1 || true; sleep 3; timeout 60 adb wait-for-device
  [ "$(ash id -u)" = 0 ] || die "adb root did not give a root shell (is this stock Android 10?)"
}
clean_metadata() {  # keep the 11 MB /metadata nearly empty (aconfig + our debug logs), archive the logs first
  mkdir -p "$1"; adb pull /metadata/dbg "$1/metadata-dbg" >/dev/null 2>&1 || true
  ash 'rm -f /metadata/dbg/*; rm -rf /metadata/aconfig/*' >/dev/null || true
}
gsi_enable() {  # gsi_enable [-s]: stock gsi_tool refuses enable unless the status is "disabled", so disable first if needed
  local out
  if out=$(adb shell gsi_tool enable "$@" 2>&1 | tr -d '\r') && ! grep -qiE 'error|fail|not currently' <<<"$out"; then
    echo "   gsi_tool enable $*: ${out:-ok}"; return 0; fi
  echo "   gsi_tool enable $* refused (${out//$'\n'/ }); gsi_tool disable, then enable again"
  adb shell gsi_tool disable >/dev/null 2>&1 || true
  out=$(adb shell gsi_tool enable "$@" 2>&1 | tr -d '\r') && ! grep -qiE 'error|fail|not currently' <<<"$out" \
    || die "gsi_tool enable $* failed: $out"
  echo "   gsi_tool enable $*: ${out:-ok}"
}
health() {  # health checks in the guest (no root there)
  local bad=0 rel p t0
  rel=$(prop ro.build.version.release)
  if [ "$rel" = "$EXPECT_RELEASE" ]; then echo "   OK   Android $rel (patch $(prop ro.build.version.security_patch), $(prop ro.build.display.id))"
  else echo "   FAIL Android ${rel:-?} running, expected $EXPECT_RELEASE"; return 1; fi
  for p in $HEALTH_PACKAGES; do
    if ash pm path "$p" | grep -q '^package:'; then echo "   OK   package $p"; else echo "   FAIL package $p missing"; bad=1; fi
  done
  t0=$SECONDS
  until ash cmd wifi status | grep -qE 'Wifi is connected to|Supplicant state: COMPLETED'; do
    if (( SECONDS - t0 >= WIFI_TIMEOUT )); then t0=-1; break; fi
    sleep 5
  done
  if [ $t0 = -1 ]; then echo "   FAIL Wi-Fi not connected after ${WIFI_TIMEOUT} s"; bad=1; else echo "   OK   Wi-Fi connected"; fi
  if ash ping -c 2 -W 3 8.8.8.8 | grep -q ' 0% packet loss\| [12] received'; then echo "   OK   internet (ping)"
  else echo "   warn no ping reply (not fatal)"; fi
  p=$(ash 'ls /sys/fs/bpf/netd_shared 2>/dev/null | wc -l'); echo "   info /sys/fs/bpf/netd_shared entries: ${p:-?} (46 when NetBpfLoad worked)"
  return $bad
}

# ---------- install ----------
cmd_install() {
  local img="" sticky=1 yes=0 dry=0
  while [ $# -gt 0 ]; do case $1 in
    --no-sticky) sticky=0; shift;; --yes) yes=1; shift;; --dry-run) dry=1; shift;; -*) die "unknown option $1";;
    *) [ -z "$img" ] || die "only one image"; img=$1; shift;; esac; done
  [ -n "$img" ] || die "usage: gsi-update.sh install <img> [--no-sticky] [--yes] [--dry-run]"
  img=$(readlink -f "$img"); [ -f "$img" ] || die "no such image: $img"
  case $img in *.gz|*.xz) die "give the raw .img (the swap is a plain dd of the ext4 image)";; esac
  local ibytes; ibytes=$(stat -c %s "$img")
  [ "$ibytes" = "$(bytes "$GSI_IMG_SIZE")" ] || die "$img is $ibytes bytes, not $GSI_IMG_SIZE: the in-place swap needs exactly the DSU slot's size"
  e2fsck -fn "$img" >/dev/null 2>&1 || die "e2fsck -fn reports problems on $img"
  local isha
  local sf; sf=$(sumfile "$img")
  if [ -n "$sf" ]; then
    echo "== verifying $img against $(basename "$sf")"
    isha=$(awk '{print $1; exit}' "$sf"); [ "$(sha "$img")" = "$isha" ] || die "$img does not match $sf"
  else isha=$(sha "$img"); warn "no .sha256 next to $img; computed $isha"; fi
  local new_tag prev_img prev_sha prev_tag
  new_tag=$(info_get "$img" tag)
  local k; for k in installed previous; do   # images built before gsi-update.sh have no .info
    if [ -z "$new_tag" ] && [ "$(state_get ${k}_image)" = "$img" ]; then new_tag=$(state_get ${k}_tag); fi
  done
  prev_img=$(state_get installed_image); prev_sha=$(state_get installed_image_sha256)
  prev_tag=$(state_get installed_tag)
  if [ -n "$new_tag" ] && [ -n "$prev_tag" ] && [[ $new_tag < $prev_tag ]]; then
    warn "$new_tag is OLDER than the installed $prev_tag: a downgrade over existing guest data can break apps (FBE/DB); rollback to the previous image is the intended use"
  fi
  local logdir; logdir=$GSI_WORK/logs/install-$(date +%Y%m%d-%H%M%S)

  cat <<EOF
Install plan
  image:     $img
             sha256 $isha, release ${new_tag:-unknown}
  replaces:  ${prev_img:-unknown (no state)} ${prev_tag:+(release $prev_tag)}
  rollback:  $0 install ${prev_img:-<previous image>}
  steps:
   1. if the A17 guest runs: adb shell gsi_tool disable; adb reboot -> stock Android 10
   2. adb root; check $DSU_IMG is exactly $ibytes bytes, single file, DSU metadata present
   3. sha256 of the current slot (to know what rollback restores); copy the image to $DEV_TMP
      (or stream it with adb exec-in when /data is short of space); dd ... conv=notrunc,fsync; sha256 must match
   4. archive + clear /metadata/dbg and /metadata/aconfig; gsi_tool enable -s (one-shot); adb reboot
   5. wait for boot_completed (${BOOT_TIMEOUT} s), health: Android $EXPECT_RELEASE, packages ($HEALTH_PACKAGES), Wi-Fi
EOF
  if [ $sticky = 1 ]; then cat <<EOF
   6. healthy: adb reboot (one-shot -> Android 10); adb root; clear /metadata; gsi_tool enable (sticky); adb reboot;
      wait + health again
EOF
  else echo "   6. --no-sticky: stays one-shot (the next reboot returns to Android 10)"; fi
  echo "   on failure: back to Android 10 (gsi_tool disable / reboot), state marked failed, rollback command printed"
  echo "  logs:      $logdir"
  if [ $dry = 1 ]; then echo "(dry run: adb was not used, nothing on the device changed)"; return 0; fi

  need adb
  local n; n=$(adb devices | awk 'NR>1 && $2=="device"' | wc -l)
  [ -n "${ANDROID_SERIAL:-}" ] || [ "$n" = 1 ] || die "$n adb devices in 'device' state; connect exactly one or set ANDROID_SERIAL"
  echo "Device now: Android $(prop ro.build.version.release) ($(prop ro.build.display.id))"
  if [ $yes = 0 ]; then
    [ -t 0 ] || die "not a terminal: re-run interactively or pass --yes"
    local ans; read -r -p "Write this image to the mirror? Type 'yes': " ans; [ "$ans" = yes ] || die "aborted, nothing changed"
  fi
  mkdir -p "$logdir"
  exec > >(tee -a "$logdir/install.log") 2>&1

  # 1. get to stock Android 10
  if [ "$(prop ro.build.version.release)" != 10 ]; then
    echo "== guest running: gsi_tool disable (allowed as shell) + reboot to stock Android 10"
    adb shell gsi_tool disable || die "gsi_tool disable failed in the guest"
    reboot_wait || die "no boot within $BOOT_TIMEOUT s after the reboot to Android 10"
  fi
  [ "$(prop ro.build.version.release)" = 10 ] || die "expected stock Android 10, got $(prop ro.build.version.release)"

  # 2. preflight as root
  to_root
  local dsz; dsz=$(ash stat -c %s "$DSU_IMG")
  [ "$dsz" = "$ibytes" ] || die "$DSU_IMG is ${dsz:-missing} bytes, image is $ibytes: a different size needs a fresh DSU install (recipe steps 5-7). Nothing written."
  [ -z "$(ash "ls /data/gsi/dsu/system_gsi.img.0001 2>/dev/null")" ] || die "the DSU system image is split into several files; the in-place swap only handles one. Nothing written."
  [ "$(ash cat /metadata/gsi/dsu/active)" = dsu ] && [ "$(ash cat /metadata/gsi/dsu/lp_names)" = system_gsi,userdata_gsi ] \
    || die "/metadata/gsi/dsu/active or lp_names missing (recipe step 7). Nothing written."

  # 3. write
  echo "== sha256 of the image now in the slot"
  local cur; cur=$(ash sha256sum "$DSU_IMG" | cut -d' ' -f1)
  if [ "$cur" = "$isha" ]; then echo "   the slot already holds this image: no write needed"
  else
    if [ -n "$prev_sha" ] && [ "$cur" = "$prev_sha" ]; then echo "   $cur = $(basename "$prev_img") (rollback image is known)"
    else warn "slot holds $cur, which matches no recorded image: rollback to exactly this state is not possible from the host"
         prev_img=""; fi
    state_set "installed_image=$img" "installed_image_sha256=$isha" "installed_tag=${new_tag:-unknown}" \
      "installed_asset=$(info_get "$img" asset)" "installed_at=$(date -Iseconds)" "installed_health=pending" \
      "previous_image=$prev_img" "previous_image_sha256=$cur" "previous_tag=$prev_tag"
    local free; free=$(ash df -k /data | awk 'NR==2{print $4}')
    if (( ${free:-0} * 1024 > ibytes + 512 * 1048576 )); then
      echo "== push to $DEV_TMP"
      adb push "$img" "$DEV_TMP"
      [ "$(ash sha256sum "$DEV_TMP" | cut -d' ' -f1)" = "$isha" ] || { ash rm -f "$DEV_TMP"; die "pushed copy is corrupt. Slot not touched."; }
      echo "== dd over $DSU_IMG"
      adb shell "dd if=$DEV_TMP of=$DSU_IMG bs=4194304 conv=notrunc,fsync" || die "dd failed: the slot may be half-written; re-run install (image or rollback)"
      ash rm -f "$DEV_TMP"
    else
      echo "== /data has only $((free / 1024)) MiB free: streaming the image straight into $DSU_IMG"
      adb exec-in "dd of=$DSU_IMG bs=4194304 conv=notrunc,fsync" < "$img" || die "stream failed: the slot may be half-written; re-run install"
    fi
    [ "$(ash sha256sum "$DSU_IMG" | cut -d' ' -f1)" = "$isha" ] || die "sha256 of $DSU_IMG does not match after dd; re-run install. Device is on Android 10."
    echo "   slot sha256 OK"
  fi

  # 4./5. one-shot boot + health
  clean_metadata "$logdir/before-oneshot"
  gsi_enable -s
  local ok=1
  if ! reboot_wait; then ok=0; echo "== no boot_completed within $BOOT_TIMEOUT s"; fi
  [ $ok = 1 ] && { echo "== health (one-shot boot)"; health || ok=0; }
  if [ $ok = 0 ]; then install_failed "$prev_img" "$logdir"; fi
  "$HERE/feature-check.sh" "$logdir/feature-check-oneshot.md" >/dev/null 2>&1 || true

  # 6. sticky
  if [ $sticky = 1 ]; then
    echo "== healthy: back to Android 10 to make the guest sticky"
    reboot_wait || die "no boot after the reboot to Android 10"
    [ "$(prop ro.build.version.release)" = 10 ] || install_failed "$prev_img" "$logdir" "expected Android 10 after the one-shot boot"
    to_root
    clean_metadata "$logdir/before-sticky"
    gsi_enable
    reboot_wait || { echo "== no boot_completed within $BOOT_TIMEOUT s (sticky)"; install_failed "$prev_img" "$logdir"; }
    echo "== health (sticky boot)"
    health || install_failed "$prev_img" "$logdir"
    state_set "installed_health=ok" "installed_sticky=yes"
    echo "INSTALL DONE: Android $EXPECT_RELEASE, sticky. Escape: adb shell gsi_tool disable && adb reboot"
  else
    state_set "installed_health=ok" "installed_sticky=no"
    echo "INSTALL DONE: one-shot only (the next reboot returns to Android 10). Sticky later from Android 10:"
    echo "   adb root; adb shell 'rm -f /metadata/dbg/*; rm -rf /metadata/aconfig/*; gsi_tool enable'; adb reboot"
  fi
}
install_failed() {  # install_failed <previous image> <logdir> [message]
  [ -n "${3:-}" ] && echo "== $3"
  "$HERE/feature-check.sh" "$2/feature-check-failed.md" >/dev/null 2>&1 || true
  if timeout 15 adb wait-for-device 2>/dev/null && [ "$(prop ro.build.version.release)" != 10 ]; then
    echo "== leaving the guest: gsi_tool disable + reboot to Android 10"
    adb shell gsi_tool disable >/dev/null 2>&1 || true
    reboot_wait || echo "   (no boot seen within $BOOT_TIMEOUT s; check the mirror)"
  fi
  (state_set "installed_health=failed") || true
  echo "INSTALL FAILED. The mirror should be on stock Android 10 ($(prop ro.build.version.release 2>/dev/null || echo '?')); the new image is in the DSU slot but not enabled."
  echo "Logs: $2 (also /metadata/dbg on the device)."
  if [ -n "$1" ]; then echo "Roll back:  $0 install $1"
  else echo "Roll back:  $0 install <the previous image> (no recorded previous image)"; fi
  echo "Retry the new image once by hand: adb root; adb shell gsi_tool enable -s; adb reboot"
  exit 2
}

# ---------- status / mark-installed ----------
cmd_status() {
  echo "work dir: $GSI_WORK   state: $GSI_STATE"
  if [ -r "$GSI_STATE" ]; then sed 's/^/  /' "$GSI_STATE"
  elif [ -r "$GSI_STATE_CACHE" ]; then echo "  (work disk not available; cached copy $GSI_STATE_CACHE)"; sed 's/^/  /' "$GSI_STATE_CACHE"
  else echo "  no state recorded"; fi
  echo "images:"; ls -l "$GSI_WORK"/*.img 2>/dev/null | sed 's/^/  /' || echo "  none"
}
cmd_mark_installed() {
  local img="" tag=""
  while [ $# -gt 0 ]; do case $1 in --tag) tag=${2:?}; shift 2;; -*) die "unknown option $1";; *) img=$1; shift;; esac; done
  [ -n "$img" ] || die "usage: gsi-update.sh mark-installed <img> [--tag TAG]"
  img=$(readlink -f "$img"); [ -f "$img" ] || die "no such image: $img"
  local isha sf; sf=$(sumfile "$img"); if [ -n "$sf" ]; then isha=$(awk '{print $1; exit}' "$sf"); else isha=$(sha "$img"); fi
  tag=${tag:-$(info_get "$img" tag)}; [ -n "$tag" ] || die "no release tag known for $img: pass --tag"
  state_set "installed_image=$img" "installed_image_sha256=$isha" "installed_tag=$tag" \
    "installed_asset=$(info_get "$img" asset)" "installed_at=$(date -Iseconds)" "installed_health=recorded"
  echo "recorded as installed: $img (release $tag, sha256 $isha)"
}

case ${1:-} in
  check) shift; cmd_check "$@";;
  build) shift; cmd_build "$@";;
  install) shift; cmd_install "$@";;
  status) shift; cmd_status "$@";;
  mark-installed) shift; cmd_mark_installed "$@";;
  *) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 1;;
esac
