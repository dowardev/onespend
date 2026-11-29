#!/usr/bin/env bash
# Tests for .github/scripts/ssh-preflight.sh.
#
# The script talks to a server, so the test replaces ssh with a stub that
# reproduces each failure the real server can produce, and asserts that the
# script reports the right cause, retries only when it should and returns the
# right exit code.
#
# Run it from the repository root:  bash .github/scripts/ssh-preflight.test.sh

set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$script_dir/ssh-preflight.sh"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT
bin_dir="$work_dir/bin"
mkdir -p "$bin_dir"

# The stub counts the attempts so the test can assert the retry behaviour.
cat > "$bin_dir/ssh" <<'STUB'
#!/usr/bin/env bash
count_file="${SSH_STUB_COUNT_FILE:-/dev/null}"
count=0
[ -f "$count_file" ] && count="$(cat "$count_file")"
count=$((count + 1))
printf '%s' "$count" > "$count_file"
case "${SSH_STUB_MODE:-ok}" in
  ok) exit 0 ;;
  denied) echo "user@host: Permission denied (publickey)." >&2; exit 255 ;;
  hostkey) echo "Host key verification failed." >&2; exit 255 ;;
  timeout) echo "ssh: connect to host host port 65002: Connection timed out" >&2; exit 255 ;;
  timeout-then-ok)
    if [ "$count" -lt 2 ]; then
      echo "ssh: connect to host host port 65002: Connection timed out" >&2
      exit 255
    fi
    exit 0
    ;;
  timeout-then-denied)
    if [ "$count" -lt 2 ]; then
      echo "ssh: connect to host host port 65002: Connection timed out" >&2
      exit 255
    fi
    echo "user@host: Permission denied (publickey)." >&2
    exit 255
    ;;
esac
exit 0
STUB
chmod +x "$bin_dir/ssh"

export PATH="$bin_dir:$PATH"

# A real key, so the cases that reach the connection are not stopped by the
# private key validation.
ssh-keygen -t ed25519 -N "" -f "$work_dir/valid_key" > /dev/null 2>&1
valid_key="$(cat "$work_dir/valid_key")"

passed=0
failed=0

# run_case <name> <expected exit code> <expected message fragment> <ssh stub mode> [key]
run_case() {
  local name="$1" expected_code="$2" expected_message="$3" mode="$4" key="${5-$valid_key}"
  local home="$work_dir/home-$name"
  local count_file="$work_dir/count-$name"
  rm -rf "$home"
  mkdir -p "$home"
  : > "$count_file"

  local output
  output=$(HOME="$home" \
    SSH_STUB_MODE="$mode" \
    SSH_STUB_COUNT_FILE="$count_file" \
    SSH_PREFLIGHT_ATTEMPTS=3 \
    SSH_PREFLIGHT_RETRY_WAIT=0 \
    SSH_HOST=host SSH_PORT=65002 SSH_USER=user \
    DEPLOY_KEY="$key" \
    DEPLOY_KNOWN_HOSTS="host ssh-ed25519 AAAA" \
    bash "$script" 2>&1)
  local code=$?

  if [ "$code" != "$expected_code" ]; then
    echo "FAIL $name: expected exit $expected_code, got $code"
    echo "     output: $output"
    failed=$((failed + 1))
    return
  fi
  if ! printf '%s' "$output" | grep -qF "$expected_message"; then
    echo "FAIL $name: expected the message to contain '$expected_message'"
    echo "     output: $output"
    failed=$((failed + 1))
    return
  fi
  echo "ok   $name"
  passed=$((passed + 1))
}

# The key material is rejected before any connection is attempted.
run_case "empty-key" 1 "the deploy key secret is empty" ok ""
run_case "invalid-key" 1 "does not hold a valid private key" ok "not-a-real-key"

# A key that the server does not know is a setup problem: report it and stop.
run_case "denied-key" 1 "the deploy key is not authorized" denied

# A stale host key is a different problem and needs a different message.
run_case "host-key" 1 "does not match the known_hosts entry" hostkey

# An unreachable host is retried, and the final message names the host.
run_case "unreachable" 1 "did not answer after 3 attempts" timeout

# The server answers on the second attempt: the retry recovers the release.
run_case "recovers" 0 "SSH preflight OK" timeout-then-ok

# A timeout followed by a rejected key: the retry happens and the second
# attempt reports the cause that needs a fix.
run_case "timeout-then-denied" 1 "the deploy key is not authorized" timeout-then-denied

# A port that is not a number is refused before any connection is attempted.
port_case() {
  local name="$1" port="$2" expected_message="$3"
  local home="$work_dir/home-$name"
  rm -rf "$home"
  mkdir -p "$home"
  local output
  output=$(HOME="$home" \
    SSH_STUB_MODE=ok \
    SSH_HOST=host SSH_PORT="$port" SSH_USER=user \
    DEPLOY_KEY="$valid_key" \
    DEPLOY_KNOWN_HOSTS="host ssh-ed25519 AAAA" \
    bash "$script" 2>&1)
  local code=$?
  if [ "$code" != "1" ] || ! printf '%s' "$output" | grep -qF "$expected_message"; then
    echo "FAIL $name: exit $code, output: $output"
    failed=$((failed + 1))
    return
  fi
  echo "ok   $name"
  passed=$((passed + 1))
}

port_case "bad-port" "abc" "SSH_PORT must be a number"
port_case "port-out-of-range" "70000" "SSH_PORT must be a number"

# The happy path.
run_case "ok" 0 "SSH preflight OK" ok

# The retry count: the unreachable host was tried three times, the denied key once.
denied_count=0
[ -f "$work_dir/count-denied-key" ] && denied_count="$(cat "$work_dir/count-denied-key")"
unreachable_count=0
[ -f "$work_dir/count-unreachable" ] && unreachable_count="$(cat "$work_dir/count-unreachable")"
if [ "$denied_count" != "1" ]; then
  echo "FAIL denied-key: expected 1 attempt, got $denied_count"
  failed=$((failed + 1))
else
  echo "ok   denied-key is not retried"
  passed=$((passed + 1))
fi
if [ "$unreachable_count" != "3" ]; then
  echo "FAIL unreachable: expected 3 attempts, got $unreachable_count"
  failed=$((failed + 1))
else
  echo "ok   unreachable is retried three times"
  passed=$((passed + 1))
fi

echo
echo "passed: $passed, failed: $failed"
[ "$failed" -eq 0 ] || exit 1
