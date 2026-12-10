#!/usr/bin/env bash
# e2e-test's install-deps retry: an apt-get left behind by a failed attempt is
# ended before the next one, and an apt process that was already running is not.
# `pgrep`, `sudo`, `dpkg` and `npx` are stubs, so nothing touches the host's apt.
# self-check.yml's e2e-test-apt-retry-fixture proves the same against real apt.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'kill -9 $(ls "$tmp/pids") 2>/dev/null || true; rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/pids"

stub() { cat > "$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
# Lists the live "apt" processes the test registered.
stub pgrep <<'S'
#!/usr/bin/env bash
for f in "$STATE"/pids/*; do
  [ -e "$f" ] && kill -0 "${f##*/}" 2>/dev/null && echo "${f##*/}"
done
exit 0
S
stub sudo <<'S'
#!/usr/bin/env bash
exec "$@"
S
stub dpkg <<'S'
#!/usr/bin/env bash
echo "$*" >> "$STATE/dpkg.log"
S
# Attempt 1 orphans a lock holder that ignores SIGTERM; later attempts succeed
# only once it is gone.
stub npx <<'S'
#!/usr/bin/env bash
if [ ! -f "$STATE/holder" ]; then
  (trap '' TERM; exec sleep 60) >/dev/null 2>&1 &
  echo $! > "$STATE/holder"; touch "$STATE/pids/$!"
  exit 1
fi
kill -0 "$(cat "$STATE/holder")" 2>/dev/null && exit 100
touch "$STATE/installed"
S

sleep 60 >/dev/null 2>&1 &
bystander=$!
touch "$tmp/pids/$bystander"

run="$(python3 -c '
import yaml
steps = yaml.safe_load(open("actions/e2e-test/action.yml"))["runs"]["steps"]
print(next(s["run"] for s in steps if s["name"] == "Install Playwright OS dependencies"))
')"
rc=0
STATE="$tmp" PATH="$tmp/bin:$PATH" PM=npm BROWSERS="" WORKSPACE="" \
  bash --noprofile --norc -eo pipefail -c "$run" >"$tmp/out" 2>&1 || rc=$?

fail() { echo "::error::$1"; cat "$tmp/out"; exit 1; }
[ "$rc" -eq 0 ] || fail "the retry did not succeed (exit $rc)"
[ -f "$tmp/installed" ] || fail "no attempt installed with the lock free"
kill -0 "$bystander" 2>/dev/null || fail "an apt process that predates the step was killed"
grep -qx -- "--configure -a" "$tmp/dpkg.log" || fail "dpkg --configure -a did not run before the retry"
echo "e2e-test apt retry: ok"
