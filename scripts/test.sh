#!/usr/bin/env bash
# Run unit tests. Works around a flaky Command Line Tools issue where the out-of-process
# swift-plugin-server intermittently fails to load TestingMacros ("plugin for module
# 'TestingMacros' not found"). Retries only on that exact error. Must run outside any sandbox
# that blocks spawning the plugin server.
set -uo pipefail
cd "$(dirname "$0")/.."
for attempt in 1 2 3 4 5; do
  out="$(swift test "$@" 2>&1)"; status=$?
  rm -rf "${TMPDIR:-/tmp/}"sideray-tests-*   # per-run data dirs (Paths.home under tests)
  if [[ $status -ne 0 ]] && grep -q "plugin for module 'TestingMacros' not found" <<<"$out"; then
    echo "[test.sh] TestingMacros plugin flake, retrying ($attempt)…" >&2
    continue
  fi
  grep -v "ld: warning: search path" <<<"$out" | sed 's/\x1b\[[0-9;]*m//g' | grep -E "✘|error:|Expectation failed|Test run with|recorded an issue" || echo "$out" | tail -20
  exit $status
done
echo "[test.sh] gave up after repeated plugin failures" >&2
exit 1
