#!/system/bin/sh
# mirror_ctl: tiny HTTP control endpoint for Home Assistant (screen on/off, brightness, state), run from init.
# Uses only what the GSI already has: toybox netcat (`nc -L` runs this script once per connection, socket on
# stdin/stdout), `cmd input`, `settings`, iptables. See docs/wall-panel-power-wake.md section 2.
#
#   mirror_ctl.sh serve     listener (init service). Creates /data/local/mirror_ctl.token (0600) on first start.
#   mirror_ctl.sh handle    one request (called by nc)
#
# API (token in "Authorization: Bearer <token>" or "X-Mirror-Token: <token>"; never in the URL):
#   GET  /state                       -> {"screen":"on|off","brightness":N}
#   POST /screen/on[?brightness=N]    -> optional brightness first (1-255), then KEYCODE_WAKEUP
#   POST /screen/off                  -> KEYCODE_SLEEP
#   POST /brightness?value=N          -> settings put system screen_brightness N (1-255)
#   POST /camera                      -> sh /data/local/camera_open.sh (if present)
# Config /data/local/mirror_ctl.conf (sourced): PORT=8765, ALLOW_FROM="192.168.1.10" (HA host; space-separated list;
# empty = no firewall rule), ADB_ALLOW_FROM="" (same restriction for adb TCP 5555; empty = leave adb alone).
PORT=8765
ALLOW_FROM=""
ADB_ALLOW_FROM=""
TOKF=/data/local/mirror_ctl.token
[ -r /data/local/mirror_ctl.conf ] && . /data/local/mirror_ctl.conf
BL=/sys/class/backlight/backlight/brightness

fw_restrict() {  # fw_restrict <chain> <port> <allowed ips...>: only these IPv4 sources may reach the TCP port
  ch=$1; p=$2; shift 2
  iptables -w -N $ch 2>/dev/null; iptables -w -F $ch
  for ip in "$@"; do iptables -w -A $ch -s "$ip" -j RETURN; done
  iptables -w -A $ch -j DROP
  iptables -w -C INPUT -p tcp --dport $p -j $ch 2>/dev/null || iptables -w -I INPUT 1 -p tcp --dport $p -j $ch
  ip6tables -w -C INPUT -p tcp --dport $p -j DROP 2>/dev/null || ip6tables -w -I INPUT 1 -p tcp --dport $p -j DROP
}

if [ "$1" = serve ]; then
  if [ ! -s $TOKF ]; then
    umask 077
    head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n' > $TOKF
    chmod 600 $TOKF
    log -t mirror_ctl -p i "created $TOKF"
  fi
  [ -n "$ALLOW_FROM" ] && fw_restrict mirror_ctl $PORT $ALLOW_FROM
  [ -n "$ADB_ALLOW_FROM" ] && fw_restrict mirror_adb 5555 $ADB_ALLOW_FROM
  log -t mirror_ctl -p i "listening on tcp $PORT (allow: ${ALLOW_FROM:-any})"
  # -W 5: drop idle connections after 5 s. nc forks one handler per connection.
  exec nc -L -p $PORT -W 5 /system/bin/sh "$0" handle
fi

[ "$1" = handle ] || { echo "usage: $0 serve|handle" >&2; exit 1; }

CR=$(printf '\r')
reply() {  # reply <status> <json>
  printf 'HTTP/1.0 %s\r\nContent-Type: application/json\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s' \
    "$1" "${#2}" "$2"
  exit 0
}
state_json() {
  b=""; read -r b < $BL 2>/dev/null
  s=on; [ "$b" = 0 ] && s=off
  echo "{\"screen\":\"$s\",\"brightness\":${b:-null}}"
}
num_ok() { case $1 in ''|*[!0-9]*) return 1 ;; esac; [ "$1" -ge 1 ] && [ "$1" -le 255 ]; }

set -f
IFS= read -r req || exit 0
req=${req%"$CR"}
set -- $req
method=$1; target=$2
tok=""; n=0
while IFS= read -r h; do
  h=${h%"$CR"}
  [ -z "$h" ] && break
  n=$((n + 1)); [ $n -gt 40 ] && reply "431 Too Many Headers" '{"error":"headers"}'
  case $h in
    [Aa]uthorization:\ [Bb]earer\ *) tok=${h#*[Bb]earer } ;;
    [Xx]-[Mm]irror-[Tt]oken:*) tok=${h#*:}; tok=${tok# } ;;
  esac
done

TOKEN=""; read -r TOKEN < $TOKF 2>/dev/null
if [ -z "$TOKEN" ] || [ "$tok" != "$TOKEN" ]; then
  sleep 2   # slows down guessing; nc runs handlers in parallel, so the firewall rule is the real limit
  log -t mirror_ctl -p w "rejected $method $target (bad token)"
  reply "401 Unauthorized" '{"error":"token"}'
fi

path=${target%%\?*}
query=""; case $target in *\?*) query=${target#*\?} ;; esac
qval() {  # qval <name>: value of name=... in the query string (digits only are used by callers)
  for kv in $(echo "$query" | tr '&' ' '); do case $kv in "$1="*) echo "${kv#*=}"; return ;; esac; done
}

case "$method $path" in
  "GET /state") reply "200 OK" "$(state_json)" ;;
  "POST /screen/on")
    b=$(qval brightness)
    if [ -n "$b" ]; then num_ok "$b" || reply "400 Bad Request" '{"error":"brightness 1-255"}'; settings put system screen_brightness "$b"; fi
    cmd input keyevent 224 > /dev/null 2>&1
    reply "200 OK" "$(state_json)" ;;
  "POST /screen/off")
    cmd input keyevent 223 > /dev/null 2>&1
    sleep 1
    reply "200 OK" "$(state_json)" ;;
  "POST /brightness")
    b=$(qval value); num_ok "$b" || reply "400 Bad Request" '{"error":"value 1-255"}'
    settings put system screen_brightness "$b"
    reply "200 OK" "$(state_json)" ;;
  "POST /camera")
    [ -x /data/local/camera_open.sh ] || [ -r /data/local/camera_open.sh ] || reply "404 Not Found" '{"error":"no camera_open.sh"}'
    sh /data/local/camera_open.sh > /dev/null 2>&1 &
    reply "200 OK" '{"camera":"started"}' ;;
  *) reply "404 Not Found" '{"error":"unknown"}' ;;
esac
