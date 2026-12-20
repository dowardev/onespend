#!/usr/bin/env bash
#
# The body of the GitHub release is the entry of the changelog of the
# monorepo. This test checks that the entry of the right version is
# extracted, that its sections come out one level up, that the entry of
# another version does not leak into it and that a version without entry is
# an error.

set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$script_dir/github-release-notes.sh"

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/github-release-notes.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

passed=0
failed=0

changelog="$work_dir/CHANGELOG.md"
cat > "$changelog" <<'MD'
# Changelog

## [Unreleased]

## [v0.83.0] - 2026-12-19

### Changed
- The first change of 0.83.0.

### Fixed
- The first fix of 0.83.0.

## [v0.82.0] - 2026-11-28

### Added
- The change of 0.82.0.
MD

# check <name> <expected exit code> <expected message fragment> [args...]
check() {
  local name="$1" expected_code="$2" expected_message="$3"
  shift 3

  local output
  output=$(bash "$script" "$@" 2>&1)
  local code=$?

  if [ "$code" != "$expected_code" ]; then
    echo "FAIL $name: expected exit $expected_code, got $code"
    echo "     output: $output"
    failed=$((failed + 1))
    return
  fi
  if ! grep -qF -- "$expected_message" <<<"$output"; then
    echo "FAIL $name: the output does not contain '$expected_message'"
    echo "     output: $output"
    failed=$((failed + 1))
    return
  fi
  echo "ok   $name"
  passed=$((passed + 1))
}

# The entry of the version is the body of the release.
check "notes-of-the-version" 0 "## Changed" 0.83.0 "$changelog"

# The sections of the entry come out one level up: the body of the release
# does not nest them under the version heading.
notes=$(bash "$script" 0.83.0 "$changelog")
if grep -qF -- "### Changed" <<<"$notes"; then
  echo "FAIL notes-sections-one-level-up: the section kept its level"
  failed=$((failed + 1))
else
  echo "ok   notes-sections-one-level-up"
  passed=$((passed + 1))
fi

# The entry of another version does not leak into the body.
if grep -qF -- "0.82.0" <<<"$notes"; then
  echo "FAIL notes-only-one-version: the notes of another version leaked in"
  failed=$((failed + 1))
else
  echo "ok   notes-only-one-version"
  passed=$((passed + 1))
fi

# A version without entry is an error: an empty body would publish a
# release that says nothing.
check "notes-of-an-unknown-version" 1 "no entry for the version" 0.99.0 "$changelog"

# Without a version there is nothing to describe.
check "notes-without-version" 1 "the version is empty" "" "$changelog"

# Without a changelog there is nothing to read.
check "notes-without-changelog" 1 "was not found" 0.83.0 "$work_dir/does-not-exist.md"

echo "passed: $passed, failed: $failed"
[ "$failed" -eq 0 ]
