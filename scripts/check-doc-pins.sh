#!/usr/bin/env bash
# The README is the consumer-facing contract: it must pin a tag, never @main.
# Neither the docs nor a shipped workflow or action may name a retired repo.
# Run by self-check.yml and by the degraded-mode replica (.claude/ci-replica.json).
set -uo pipefail
if grep -nE "GarrettMakesItLLC/ci[^@]*@main" README.md CLAUDE.md; then
  echo "::error::docs must pin a version tag, never @main"
  exit 1
fi
if grep -rniE "networthy" README.md CLAUDE.md .github/workflows actions/*/action.yml; then
  echo "::error::NetWorthy is retired; name a live consumer"
  exit 1
fi
echo "ok"
