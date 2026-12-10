#!/usr/bin/env bash
# Behaviour of the inline `run:` blocks in the reusable workflows a pull_request
# cannot exercise: issue-status-clear's sweep, release-reconcile and renovate's
# config gate. Each block is read out of the workflow file and run against stub
# `gh` / `curl` and throwaway git repos.
set -uo pipefail
# A shell that sources a profile through BASH_ENV overrides the variables each
# case sets, including GH_TOKEN.
unset BASH_ENV
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0

block() { # workflow job step-name
  python3 - "$root/.github/workflows/$1" "$2" "$3" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"][sys.argv[2]]["steps"]
print(next(s["run"] for s in steps if s.get("name") == sys.argv[3]))
PY
}

check() { # description condition...
  local what="$1"; shift
  "$@" || { echo "FAIL: $what"; fail=1; }
}

mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
case "$*" in
  *'/labels?per_page'*) printf '%s' "$GH_LABELS" ;;
  *'issues?state=closed'*) printf '%s' "$GH_CLOSED" ;;
  *'-X DELETE'*) [ -z "${GH_DELETE_ERROR:-}" ] || { echo "$GH_DELETE_ERROR" >&2; exit 1; } ;;
esac
STUB
cat > "$tmp/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf '{"version":"%s"}' "$SERVED"
STUB
chmod +x "$tmp/bin/gh" "$tmp/bin/curl"
export PATH="$tmp/bin:$PATH" GH_CALLS="$tmp/gh-calls"

# --- issue-status-clear sweep ---
block issue-status-clear.yml sweep 'Remove status:* labels from every closed issue carrying one' > "$tmp/sweep.sh"
sweep() { : > "$GH_CALLS"; REPO=o/r bash "$tmp/sweep.sh" > "$tmp/out" 2>&1; }

GH_LABELS='status:ready' GH_CLOSED='7' sweep
check "sweep succeeds" test $? = 0
check "sweep deletes the url-encoded label" grep -q -- '-X DELETE repos/o/r/issues/7/labels/status%3Aready' "$GH_CALLS"
GH_LABELS='status:ready' GH_CLOSED='7' GH_DELETE_ERROR='gh: Not Found (HTTP 404)' sweep
check "a label already gone is not a failure" test $? = 0
GH_LABELS='status:ready' GH_CLOSED='7' GH_DELETE_ERROR='gh: Forbidden (HTTP 403)' sweep
check "any other delete error fails" test $? != 0
GH_LABELS='' GH_CLOSED='' sweep
check "an empty label list fails rather than clearing nothing" test $? != 0

# --- release-reconcile ---
block release-reconcile.yml check 'Compare the served commit to the tag history' > "$tmp/check.sh"
git init -q -b main "$tmp/repo"
commit() { git -C "$tmp/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$1"; git -C "$tmp/repo" rev-parse HEAD; }
released=$(commit 'feat: one')
git -C "$tmp/repo" tag v1.0.0
chore=$(commit 'chore: two')
reconcile() { # served require-releasable
  : > "$tmp/output"
  (cd "$tmp/repo" && SERVED="$1" REQUIRE_RELEASABLE="$2" API_URL="${API_URL-https://api.test}" \
    GITHUB_OUTPUT="$tmp/output" bash "$tmp/check.sh" > "$tmp/out" 2>&1)
}
says() { grep -qx "release=$1" "$tmp/output"; }

reconcile "$released" false; check "a tagged commit needs nothing" says false
reconcile "$chore" false; check "an untagged ancestor is owed" says true
check "the owed sha is reported" grep -qx "sha=$chore" "$tmp/output"
reconcile "$chore" true; check "a chore-only range is not releasable" says false
head=$(commit 'fix(api): three')
reconcile "$head" true; check "a fix at HEAD is releasable" says true
reconcile "$chore" true; check "a served non-HEAD waits" says false
reconcile deadbeef false; check "an unknown served sha fails" test $? != 0
API_URL='' reconcile "$head" false; check "an empty api-url fails" test $? != 0

block release-reconcile.yml check 'Re-trigger the release workflow' > "$tmp/dispatch.sh"
: > "$GH_CALLS"
GH_TOKEN=pat WORKFLOW=release.yml SHA=abc REPO=o/r bash "$tmp/dispatch.sh" > "$tmp/out" 2>&1
check "dispatch passes the sha" grep -qx 'workflow run release.yml --repo o/r -f sha=abc' "$GH_CALLS"
GH_TOKEN='' WORKFLOW=release.yml SHA=abc REPO=o/r bash "$tmp/dispatch.sh" > "$tmp/out" 2>&1
check "dispatch without a PAT fails" test $? != 0

# --- renovate config gate ---
block renovate.yml renovate 'Fail on a config-validation result' > "$tmp/gate.sh"
gate() { LOG="$tmp/log" bash "$tmp/gate.sh" > "$tmp/out" 2>&1; }
rm -f "$tmp/log"; gate; check "a missing log fails" test $? != 0
echo '{"result":"done"}' > "$tmp/log"; gate; check "a clean log passes" test $? = 0
echo '{"result":"config-validation"}' > "$tmp/log"; gate; check "a config-validation result fails" test $? != 0

[ "$fail" = 0 ] && echo "reusable-workflows.test: ok"
exit "$fail"
