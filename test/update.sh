#!/bin/sh
# Tests the update job's self-update (port.sh -r): it pulls only commits signed with the key -i saved, runs the
# pulled code, and takes no new key from the repository. Needs git and gpg, but no network or root.
set -eu
src=$(cd "$(dirname "$0")/.." && pwd) t=$(mktemp -d)
trap 'for h in good evil repo/gnupg; do GNUPGHOME=$t/$h gpgconf --kill all 2>/dev/null; done; rm -rf "$t"' EXIT
check() { [ "$1" = "$2" ] && echo "PASS: $3" || { echo "FAIL: $3: got '$1', want '$2'"; exit 1; }; }
mkdir -p "$t/repo" "$t/bin"; mkdir -m 700 "$t/good" "$t/evil" "$t/repo/gnupg"
for h in good evil; do
  GNUPGHOME=$t/$h gpg -q --batch --pinentry-mode loopback --passphrase '' --quick-gen-key "$h@example.invalid" ed25519 sign never 2>/dev/null
done
GNUPGHOME=$t/good gpg --armor --export > "$t/good.asc"; GNUPGHOME=$t/evil gpg --armor --export > "$t/evil.asc"

# The maintainer's repository (GitHub in real life) with this checkout's port, and what -i sets up from it.
git init -q "$t/dev"; cp -r "$src/port.sh" "$src/msix-fetch.py" "$src/widgets" "$t/dev/"; cp "$t/good.asc" "$t/dev/signing-key.asc"
g() { git -C "$t/dev" -c commit.gpgsign=false -c user.name=dev -c user.email=dev@example.invalid "$@"; }
g add -A; g commit -qm initial; git clone -q --bare "$t/dev" "$t/origin.git"; g remote add origin "$t/origin.git"
git clone -q "$t/origin.git" "$t/port"; echo no-autostart > "$t/repo/gnupg/gpg.conf"; GNUPGHOME=$t/repo/gnupg gpg -q --batch --import "$t/good.asc" 2>/dev/null
# These stubs end the job at the Store lookup, right after its update step.
for c in curl dpkg-deb python3 openssl; do printf '#!/bin/sh\nexit 22\n' > "$t/bin/$c"; chmod +x "$t/bin/$c"; done
job() { PATH=$t/bin:$PATH "$t/port/port.sh" -f deb -r "$t/repo" 2>&1 || true; }
push() { # SIGNER(good|evil|none) MARKER: pushes a commit whose port.sh first prints MARKER
  sed -i "2i echo $2 >\&2" "$t/dev/port.sh"
  if [ "$1" = none ]; then g commit -qam "$2"; else GNUPGHOME=$t/$1 g -c user.signingkey="$1@example.invalid" commit -S -qam "$2"; fi
  g push -q origin HEAD
}
tip() { git -C "$t/port" rev-parse HEAD; }
start=$(tip)

push none unsigned-ran; out=$(job)
check "$(tip)" "$start" "an unsigned commit isn't pulled"
check "$(echo "$out" | grep -c unsigned-ran)" 0 "its code doesn't run"
push evil evil-ran; out=$(job)
check "$(tip)" "$start" "a commit signed with another key isn't pulled"
push good good-ran; out=$(job)
check "$(tip)" "$(git -C "$t/dev" rev-parse HEAD)" "a commit signed with the saved key is pulled"
check "$(echo "$out" | grep -c good-ran)" 1 "the pulled code runs"
cat "$t/good.asc" "$t/evil.asc" > "$t/dev/signing-key.asc"; push good key-added; job >/dev/null
check "$(GNUPGHOME=$t/repo/gnupg gpg --list-keys evil@example.invalid >/dev/null 2>&1 && echo saved || echo refused)" refused \
  "a key added to signing-key.asc isn't trusted"
