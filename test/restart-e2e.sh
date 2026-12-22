#!/bin/sh
# End-to-end test of the daily/after-sleep restart (restart-check in port.sh's helper) on the real app:
# a user installs with `port.sh -u` and runs it on an X display (Xvfb + openbox) under a systemd user manager.
# Usage: test/restart-e2e.sh MSIX
# Time: rootless containers can't set the clock, so the restart timer's service runs under libfaketime, which
# reads the time from a file the test rewrites. The timer itself and the app keep the real clock. `ps` reads the
# app's age from /proc, which faketime can't touch, so the app must really run 5+ min for the sleep case.
# Isolation: as in test/e2e.sh: rootless podman, SYS_ADMIN only inside the user namespace, never --privileged.
set -eu
msix=$(readlink -f "$1")
src=$(cd "$(dirname "$0")/.." && pwd) c=sfrestart
x() { podman exec "$c" sh -c "$1"; }  # as root: the test harness
# As the user, in the session a desktop gives: the user manager's bus and the display.
u() { podman exec -u u -w /home/u -e XDG_RUNTIME_DIR=/run/user/1000 -e DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
  -e DISPLAY=:99 -e HOME=/home/u -e PATH=/home/u/.local/bin:/usr/bin:/bin "$c" sh -c "$1"; }
step() { printf '\n===== %s\n' "$*"; }
check() { [ "$1" = "$2" ] && echo "PASS: $3 ($1)" || { echo "FAIL: $3: got '$1', want '$2'"; exit 1; }; }

step "image $c"
mask='getty@.service console-getty.service serial-getty@.service systemd-binfmt.service
  proc-sys-fs-binfmt_misc.automount systemd-sysctl.service systemd-modules-load.service systemd-udevd.service
  systemd-udev-trigger.service systemd-firstboot.service systemd-networkd.service systemd-resolved.service systemd-timesyncd.service'
ctx=$(mktemp -d); trap 'rmdir "$ctx"' EXIT
printf 'FROM docker.io/library/debian:trixie
RUN apt-get update && apt-get install -y --no-install-recommends systemd systemd-sysv dbus-user-session curl ca-certificates python3 openssl \
  procps faketime xvfb openbox xdotool wmctrl x11-utils libnotify-bin libgl1 libxrender1 libxtst6 libxi6 libfreetype6 fontconfig fonts-dejavu-core \
  && rm -rf /var/lib/apt/lists/*
RUN useradd -m -u 1000 u && systemctl mask %s\n' "$(echo $mask)" | podman build -q --network host -t "$c" -f - "$ctx" | tail -1
podman rm -f "$c" >/dev/null 2>&1 || true
podman run -d --name "$c" --network host --cap-add SYS_ADMIN -v "$src:/src:ro" -v "$msix:/msix/x64.msix:ro" \
  "$c" /usr/lib/systemd/systemd >/dev/null
for i in $(seq 30); do x 'systemctl is-system-running' 2>/dev/null | grep -qE 'running|degraded' && break; sleep 1; done

step "user: port.sh -u, then log in: a user manager, an X display and a window manager"
u '/src/port.sh -u /msix/x64.msix' 2>&1 | grep -v '#' | tail -3
x 'loginctl enable-linger u; for i in $(seq 20); do [ -S /run/user/1000/bus ] && break; sleep 1; done'
u 'systemctl --user set-environment DISPLAY=:99 LANG=en_US.UTF-8 && systemd-run --user -q --unit=xvfb Xvfb :99 -screen 0 1280x800x24 &&
   sleep 2 && systemd-run --user -q --unit=wm openbox'

step "fake the time of the restart check only, from /tmp/fake"
# ps is skipped: it computes the app's age from the clock, which is real outside the test.
u 'mkdir -p ~/.config/systemd/user/salaat-first-restart.service.d && printf "[Service]\nEnvironment=LD_PRELOAD=/usr/lib/x86_64-linux-gnu/faketime/libfaketime.so.1 FAKETIME_TIMESTAMP_FILE=/tmp/fake FAKETIME_NO_CACHE=1 FAKETIME_SKIP_CMDS=ps\n" \
  > ~/.config/systemd/user/salaat-first-restart.service.d/fake.conf && systemctl --user daemon-reload'
fake() { x "echo '@$1' > /tmp/fake"; u 'systemctl --user start --wait salaat-first-restart.service'; }  # a check at time $1
app() { u 'pgrep -o -f "^/home/u/.local/opt/salaat-first/jre/bin/java "' || true; }
age() { u "ps -o etimes= -p $1" | tr -d ' '; }
shown() { u "xdotool search --all --onlyvisible --pid $1 --name 'Salaat First'" >/dev/null 2>&1 && echo shown || echo hidden; }
wait_age() { while [ "$(age "$1")" -lt "$2" ]; do sleep 5; done; }
launch() {  # as the app menu or a widget's Open does; waits for its window
  u "systemd-run --user -q --collect salaat-first"
  for i in $(seq 60); do p=$(app); [ -n "$p" ] && [ "$(shown "$p")" = shown ] && break; sleep 1; done
  check "$(shown "$p")" shown "launched app's window"
}
restarted() {  # $1: the old pid, $2: the window state wanted; the new app must still run 30 s later
  for i in $(seq 30); do p=$(app); [ -n "$p" ] && [ "$p" != "$1" ] && break; sleep 1; done
  check "$([ -n "$p" ] && [ "$p" != "$1" ] && echo new || echo "${p:-none}")" new "new app process (pid $p, was $1)"
  x "echo '@2026-12-21 12:00:00' > /tmp/fake"  # the clock is frozen: let the new app age without its start looking old
  for i in $(seq 40); do [ "$(shown "$p")" = "$2" ] && [ "$2" = shown ] && break; sleep 1; done
  check "$(shown "$p")" "$2" "relaunched app's window"
  sleep 30; check "$(app)" "$p" "app still running 30 s later"
}

step "cases 1+5: an app closed to the background is restarted at midnight and stays out of sight"
launch; old=$p
u "wmctrl -i -c $(printf '0x%x' "$(u "xdotool search --all --onlyvisible --pid $old --name 'Salaat First'" | head -1)")"; sleep 3
check "$(shown "$old")" hidden "closed window"
check "$(app)" "$old" "closed: app still running"
fake '2026-12-20 23:59:30'; check "$(app)" "$old" "before midnight: not restarted"
wait_age "$old" 40
fake '2026-12-21 00:00:30'; restarted "$old" hidden

step "cases 2+4: a shown app is restarted after the computer slept and stays shown"
u 'pkill -f "^/home/u/.local/opt/salaat-first/jre/bin/java "'; sleep 5
launch; old=$p
fake '2026-12-21 10:00:00'; check "$(app)" "$old" "first check: not restarted"
echo "waiting until the app has run 5.5 min"; wait_age "$old" 340
fake '2026-12-21 10:05:30'; restarted "$old" shown

step "case 3: once the app is quit, a check doesn't launch it and stops the checks"
u 'pkill -f "^/home/u/.local/opt/salaat-first/jre/bin/java "'; sleep 5
fake '2026-12-22 10:00:00' || true; sleep 5  # a real tick may have stopped the timer and its transient service already
check "$(app)" "" "app not launched"
check "$(u 'systemctl --user is-active salaat-first-restart.timer' || true)" inactive "restart timer stopped"
podman rm -f "$c" >/dev/null
echo ALL PASS
