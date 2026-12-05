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
  denied-lowercase)
    echo "user@host: permission denied (publickey)." >&2
    exit 255
    ;;
  hostkey-uppercase)
    echo "HOST KEY VERIFICATION FAILED." >&2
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

# The classification does not depend on the case of the message.
run_case "denied-lowercase" 1 "the deploy key is not authorized" denied-lowercase
run_case "hostkey-uppercase" 1 "does not match the known_hosts entry" hostkey-uppercase

# Without a known_hosts entry for the host the script refuses to continue:
# the host key would be trusted on first use.
known_hosts_case() {
  local name="$1" expected_message="$2"
  local home="$work_dir/home-$name"
  rm -rf "$home"
  mkdir -p "$home"
  local output
  output=$(HOME="$home" \
    SSH_STUB_MODE=ok \
    SSH_HOST=host SSH_PORT=65002 SSH_USER=user \
    DEPLOY_KEY="$valid_key" \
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

known_hosts_case "no-known-hosts" "there is no known_hosts entry"

# A known_hosts file without an entry for the host is refused as well.
wrong_host_case() {
  local home="$work_dir/home-wrong-host"
  rm -rf "$home"
  mkdir -p "$home"
  local output
  output=$(HOME="$home" \
    SSH_STUB_MODE=ok \
    SSH_HOST=host SSH_PORT=65002 SSH_USER=user \
    DEPLOY_KEY="$valid_key" \
    DEPLOY_KNOWN_HOSTS="otherhost ssh-ed25519 AAAA" \
    bash "$script" 2>&1)
  local code=$?
  if [ "$code" != "1" ] || ! printf '%s' "$output" | grep -qF "does not contain host:65002"; then
    echo "FAIL wrong-host: exit $code, output: $output"
    failed=$((failed + 1))
    return
  fi
  echo "ok   wrong-host"
  passed=$((passed + 1))
}

wrong_host_case

# With one attempt there is no retry: the failure is reported right away.
one_attempt_case() {
  local home="$work_dir/home-one-attempt"
  local count_file="$work_dir/count-one-attempt"
  rm -rf "$home"
  mkdir -p "$home"
  : > "$count_file"
  local output
  output=$(HOME="$home" \
    SSH_STUB_MODE=timeout \
    SSH_STUB_COUNT_FILE="$count_file" \
    SSH_PREFLIGHT_ATTEMPTS=1 \
    SSH_PREFLIGHT_RETRY_WAIT=0 \
    SSH_HOST=host SSH_PORT=65002 SSH_USER=user \
    DEPLOY_KEY="$valid_key" \
    DEPLOY_KNOWN_HOSTS="host ssh-ed25519 AAAA" \
    bash "$script" 2>&1)
  local code=$?
  local attempts=0
  [ -f "$count_file" ] && attempts="$(cat "$count_file")"
  if [ "$code" != "1" ] || [ "$attempts" != "1" ]; then
    echo "FAIL one-attempt: exit $code with $attempts attempts, output: $output"
    failed=$((failed + 1))
    return
  fi
  echo "ok   one-attempt is not retried"
  passed=$((passed + 1))
}

one_attempt_case

# The workflow that calls the script must pass the credentials and the target:
# a typo in a variable name would only surface at deploy time otherwise.
workflow_file=""
# The workflows are looked up relative to this script, not to the current
# directory: the test has to pass no matter where it is invoked from.
workflows_dir="$script_dir/../workflows"
for candidate in "$workflows_dir"/*.yml; do
  [ -f "$candidate" ] || continue
  if grep -q "ssh-preflight.sh" "$candidate"; then
    workflow_file="$candidate"
    break
  fi
done
if [ -z "$workflow_file" ]; then
  echo "FAIL workflow-wiring: no workflow calls ssh-preflight.sh"
  failed=$((failed + 1))
else
  missing=""
  for var in DEPLOY_KEY DEPLOY_KNOWN_HOSTS SSH_HOST SSH_PORT SSH_USER; do
    grep -q "$var" "$workflow_file" || missing="$missing $var"
  done
  if [ -n "$missing" ]; then
    echo "FAIL workflow-wiring: the workflow does not pass:$missing"
    failed=$((failed + 1))
  else
    echo "ok   workflow-wiring"
    passed=$((passed + 1))
  fi
fi

# The credentials and the target must reach the script with the exact name the
# script reads, not only appear somewhere in the workflow.
mapping_case() {
  local name="$1" expected="$2"
  if ! grep -qF "$expected" "$workflow_file"; then
    echo "FAIL $name: the workflow does not map $expected"
    failed=$((failed + 1))
    return
  fi
  echo "ok   $name"
  passed=$((passed + 1))
}

mapping_case "wiring-deploy-key" "DEPLOY_KEY: \${{ secrets.SSH_PRIVATE_KEY }}"
mapping_case "wiring-known-hosts" "DEPLOY_KNOWN_HOSTS: \${{ secrets.SSH_KNOWN_HOSTS }}"
mapping_case "wiring-host" "SSH_HOST: \${{ vars.SSH_HOST }}"
mapping_case "wiring-port" "SSH_PORT: \${{ vars.SSH_PORT }}"
mapping_case "wiring-user" "SSH_USER: \${{ vars.SSH_USER }}"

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
