#!/bin/sh
# Tests the helper's adhan notification: the adhan plays only if it's on for that prayer in the app's settings.
# Needs no systemd or desktop: notify-send and pw-play are stubs.
set -eu
src=$(cd "$(dirname "$0")/.." && pwd) t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
check() { [ "$1" = "$2" ] && echo "PASS: $3" || { echo "FAIL: $3: got '$1', want '$2'"; exit 1; }; }
sed -n "/^cat > \"\$app\/salaat-first-helper\" <<'EOF'$/,/^EOF$/p" "$src/port.sh" | sed '1d;$d' > "$t/helper"
mkdir -p "$t/bin" "$t/data/SalaatFirst/prefs"
printf '#!/bin/sh\necho played >> "%s/log"\n' "$t" > "$t/bin/pw-play"
# It waits as the real one does, so the adhan has started before the helper stops it.
printf '#!/bin/sh\necho "notify-send $*" >> "%s/log"; sleep 0.3\n' "$t" > "$t/bin/notify-send"
chmod +x "$t/helper" "$t/bin/pw-play" "$t/bin/notify-send"
show() { # PREFS ID [ARGS]: shows the notification and prints adhan, silent or sound (the desktop's)
  echo "$1" > "$t/data/SalaatFirst/prefs/prefs.json"; id=$2; shift 2; rm -f "$t/log"
  PATH=$t/bin:$PATH XDG_DATA_HOME=$t/data "$t/helper" notifications show --id "$id" --title T --body B --launch-arg x "$@"
  if grep -q played "$t/log"; then echo adhan; elif grep -q suppress-sound "$t/log"; then echo silent; else echo sound; fi
}
adhan='--sound ms-appx:///app/Adhans//makkah.mp3 --toast-scenario Reminder --alert-action Stop:dismiss'

check "$(show '{"show_adhan3":"true"}' adhan-ASR-1 $adhan)" adhan "adhan on: it plays"
check "$(show '{}' adhan-ASR-1 $adhan)" adhan "not set: on by default"
check "$(show '{"show_adhan6":"true"}' adhan-JUMUA-0 $adhan)" adhan "Jumua on: it plays"
check "$(show '{}' adhan-JUMUA-0 $adhan)" silent "Jumua not set: off by default"
check "$(show '{"show_adhan4":"true","show_adhan3":"false"}' adhan-ASR-1 $adhan)" silent "adhan off: a silent notification"
check "$(grep -c -e '-u critical' -e 'stop=' "$t/log")" 0 "which doesn't stay on screen or offer Stop"
check "$(show '{"show_adhan3":"false"}' pre-adhan-reminder-ASR-1)" sound "a reminder gets the desktop's sound"
