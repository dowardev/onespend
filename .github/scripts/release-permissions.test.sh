#!/usr/bin/env bash
#
# The job that publishes the GitHub release writes the releases API with the
# token of the workflow. The workflow declares `contents: read` at the top
# level, so a job that does not raise its own permissions gets a token that
# can only read: the releases API answers 403 "Resource not accessible by
# integration" and the release is never published.
#
# This test checks that the job that publishes the release declares the
# permission to write the contents of the repository, and that the jobs that
# only read the repository do not ask for more than they need.

set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$script_dir/../workflows/ci.yml"

passed=0
failed=0

# The block of a job: from its own key to the next key at the same level.
job_block() {
  local job="$1"
  awk -v job="$job" '
    $0 ~ "^  " job ":$" { in_job = 1; next }
    in_job && /^  [a-zA-Z0-9_-]+:$/ { exit }
    in_job { print }
  ' "$workflow"
}

# check <name> <condition command...>
check() {
  local name="$1"
  shift

  if "$@"; then
    passed=$((passed + 1))
  else
    echo "FAIL $name"
    failed=$((failed + 1))
  fi
}

if [ ! -f "$workflow" ]; then
  echo "FAIL the workflow $workflow does not exist"
  exit 1
fi

release_block="$(job_block android_release)"

check "the job android_release declares its own permissions" \
  grep -qE '^    permissions:' <<<"$release_block"

check "the job android_release can write the contents of the repository" \
  grep -qE '^      contents: write$' <<<"$release_block"

check "the job android_release does not ask for the write access of the other scopes" \
  bash -c '! grep -qE "^      [a-z-]+: write$" <<<"$1" | grep -qv "^      contents: write$"' _ "$release_block"

# The job that reads the state of Google Play does not write anything in the
# repository: it keeps the read access of the workflow.
play_block="$(job_block android_play_publish)"

check "the job android_play_publish does not raise its own permissions" \
  bash -c '! grep -qE "^    permissions:" <<<"$1"' _ "$play_block"

echo "passed: $passed, failed: $failed"
[ "$failed" -eq 0 ]
