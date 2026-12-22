#!/bin/sh
# Tests the helper's restart-check: a restart is due if the app started before today's local midnight,
# or before a check that ran 5+ minutes ago (the computer slept). Needs no systemd or desktop.
set -eu
src=$(cd "$(dirname "$0")/.." && pwd) t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
check() { [ "$1" = "$2" ] && echo "PASS: $3" || { echo "FAIL: $3: got '$1', want '$2'"; exit 1; }; }
sed -n "/^cat > \"\$app\/salaat-first-helper\" <<'EOF'$/,/^EOF$/p" "$src/port.sh" | sed '1d;$d' > "$t/helper"
chmod +x "$t/helper"
at() { date -d "$1 UTC" +%s; }
due() { TZ=${TZ:-UTC} "$t/helper" restart-check "$@"; }
now=$(at '2026-12-19 10:00')

check "$(due "$(at '2026-12-19 09:00')" "$now" "$(at '2026-12-19 09:59')")" no "started today, checked a minute ago"
check "$(due "$(at '2026-12-19 09:00')" "$now")" no "started today, no check yet"
check "$(due "$(at '2026-12-18 23:59')" "$now" "$(at '2026-12-19 09:59')")" yes "started before midnight"
check "$(due "$(at '2026-12-19 09:00')" "$now" "$(at '2026-12-19 09:30')")" yes "slept since it started"
check "$(due "$(at '2026-12-19 09:45')" "$now" "$(at '2026-12-19 09:30')")" no "started after the late check"
check "$(TZ=Asia/Tokyo due "$(at '2026-12-19 08:00')" "$(at '2026-12-19 16:00')" "$(at '2026-12-19 15:59')")" yes \
  "local midnight: 17:00 yesterday in Tokyo"

# The whole check, with the app's process a sleep and the desktop stubbed: it relaunches the app shown only if
# the app had a shown window. The stub xprop lists window 0x2 of the app (pid in $t/pid) in state $state.
mkdir -p "$t/bin" "$t/cache/SalaatFirst"
cat > "$t/bin/xprop" <<'S'
#!/bin/sh
[ -n "$state" ] || exit 1
[ "$1" = -root ] && echo '_NET_CLIENT_LIST(WINDOW): window id # 0x1, 0x2' && exit
[ "$2" = 0x2 ] && printf '_NET_WM_PID(CARDINAL) = %s\nWM_STATE(WM_STATE):\n\t\twindow state: %s\n' "$(cat "$t/pid")" "$state" ||
  printf '_NET_WM_PID(CARDINAL) = 1\nWM_STATE(WM_STATE):\n\t\twindow state: Normal\n'
S
printf '#!/bin/sh\ncat "$t/pid"\n' > "$t/bin/pgrep"
printf '#!/bin/sh\necho 999999\n' > "$t/bin/ps"  # started long ago: a restart is due
printf '#!/bin/sh\necho "relaunch:${7:-}"\n' > "$t/bin/systemd-run"  # its args: --user ... -- LAUNCHER [autostart]
chmod +x "$t/bin/"*
relaunch() {
  sleep 100 & echo $! > "$t/pid"
  state=$1 t=$t XDG_CACHE_HOME=$t/cache PATH=$t/bin:$PATH "$t/helper" restart-check
}
check "$(relaunch Normal)" relaunch: "shown window: relaunched shown"
check "$(relaunch Iconic)" relaunch:autostart "minimized window: relaunched hidden"
check "$(relaunch '')" relaunch:autostart "in the tray, or no xprop: relaunched hidden"
