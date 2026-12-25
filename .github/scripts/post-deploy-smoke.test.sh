#!/usr/bin/env bash
# Tests for .github/scripts/post-deploy-smoke.sh.
#
# The script talks to the deployed services, so the test replaces curl with a
# stub that reproduces each answer a real server can give, and asserts that
# the script reports the right cause, retries only when it should, skips what
# was not declared and returns the right exit code.
#
# Run it from the repository root:  bash .github/scripts/post-deploy-smoke.test.sh

set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$script_dir/post-deploy-smoke.sh"

work_dir="$(mktemp -d)" || work_dir=""
if [ -z "$work_dir" ] || [ ! -d "$work_dir" ]; then
  echo "FAIL setup: the temporary working directory could not be created"
  exit 1
fi
trap 'rm -rf -- "$work_dir"' EXIT
bin_dir="$work_dir/bin"
mkdir -p "$bin_dir"

# The stub answers like the real curl: the HTTP status on stdout, the
# transport error on stderr with a non-zero exit code. It also records every
# probed URL, so the test can assert which route was used and how many times
# it was tried.
cat > "$bin_dir/curl" <<'STUB'
#!/usr/bin/env bash
url=""
for arg in "$@"; do
  case "$arg" in
    http://* | https://*) url="$arg" ;;
  esac
done
printf '%s\n' "$url" >> "${SMOKE_STUB_LOG:-/dev/null}"
if [ -n "${SMOKE_STUB_ARGS_LOG:-}" ]; then
  printf '%s\n' "$*" >> "$SMOKE_STUB_ARGS_LOG"
fi

mode="${SMOKE_STUB_MODE:-ok}"
case "$url" in
  *"/api/settings/public"*) mode="${SMOKE_STUB_SSO_API_MODE:-${SMOKE_STUB_SSO_MODE:-$mode}}" ;;
  *"/settings/public"*) mode="${SMOKE_STUB_SSO_MODE:-$mode}" ;;
  *"/up"*) mode="${SMOKE_STUB_API_MODE:-$mode}" ;;
  *) mode="${SMOKE_STUB_WEB_MODE:-$mode}" ;;
esac

case "$mode" in
  ok) printf '200' ;;
  created) printf '201' ;;
  notfound) printf '404' ;;
  requesttimeout) printf '408' ;;
  ratelimit) printf '429' ;;
  servererror) printf '500' ;;
  refuse) echo "curl: (7) Failed to connect" >&2; exit 7 ;;
  timeout) echo "curl: (28) Operation timed out" >&2; exit 28 ;;
  inject)
    echo "curl: (7) Failed to connect" >&2
    echo "::warning::injected by the transport" >&2
    exit 7
    ;;
esac
exit 0
STUB
chmod +x "$bin_dir/curl"

passed=0
failed=0

# run_case <name> <expected exit code> <expected message fragment> [env assignments...]
run_case() {
  local name="$1" expected_code="$2" expected_message="$3"
  shift 3

  local log_file="$work_dir/log-$name"
  : > "$log_file"

  local output code
  output=$(env PATH="$bin_dir:$PATH" \
    SMOKE_STUB_LOG="$log_file" \
    SMOKE_RETRY_WAIT=0 \
    "$@" \
    bash "$script" 2>&1)
  code=$?

  if [ "$code" != "$expected_code" ]; then
    echo "FAIL $name: expected exit $expected_code, got $code"
    echo "     output: $output"
    failed=$((failed + 1))
    return
  fi
  if ! grep -qF "$expected_message" <<<"$output"; then
    echo "FAIL $name: expected the message to contain '$expected_message'"
    echo "     output: $output"
    failed=$((failed + 1))
    return
  fi
  echo "ok   $name"
  passed=$((passed + 1))
}

# The happy path: both services are declared and both answer.
run_case "both-ok" 0 "post-deploy smoke check OK" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com"

# The SSO answered: the probe used the read-only route, not a write.
run_case "sso-route" 0 "the SSO answered https://sso.example.com/api/settings/public" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com"

# The backend answered: the health route is outside the API prefix.
run_case "backend-route" 0 "the backend answered https://api.example.com/up" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com"

# A service that was not declared is skipped and does not fail the release.
run_case "sso-skipped" 0 "skip the SSO: no SSO URL was declared" \
  SMOKE_SSO_URL="" SMOKE_API_URL="https://api.example.com"

run_case "backend-skipped" 0 "skip the backend: no API URL was declared" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL=""

run_case "both-skipped" 0 "post-deploy smoke check OK" \
  SMOKE_SSO_URL="" SMOKE_API_URL=""

# The deployed web is a service too: a frontend that is published but does
# not answer has to stop the promotion. Without a declared URL the web is
# skipped, like the other services.
run_case "web-ok" 0 "the web answered https://app.example.com/ with HTTP 200" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_WEB_URL="https://app.example.com"

run_case "web-notfound" 1 "the web did not answer: HTTP 404" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_WEB_URL="https://app.example.com" SMOKE_STUB_WEB_MODE=notfound

run_case "web-skipped" 0 "skip the web: no web URL was declared" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com"

# A route that is not there is a configuration error: the release stops and
# the message names the status.
run_case "sso-notfound" 1 "the SSO did not answer: HTTP 404" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_STUB_SSO_MODE=notfound

# A server error is worth a retry before the release stops.
run_case "backend-servererror" 1 "the backend did not answer after 3 attempts" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_STUB_API_MODE=servererror

# A connection that does not answer is a retryable failure too.
run_case "backend-timeout" 1 "the backend did not answer after 3 attempts" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_STUB_API_MODE=timeout

# The transient answers are retried before the release stops: the server or
# the gateway is busy, not misconfigured.
run_case "backend-ratelimit" 1 "the backend did not answer after 3 attempts" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_STUB_API_MODE=ratelimit

run_case "backend-requesttimeout" 1 "the backend did not answer after 3 attempts" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_STUB_API_MODE=requesttimeout

# Two causes at once: the first URL of the SSO answers 404 and the second one
# fails with a server error. The message names both, so the retryable failure
# is not hidden behind the configuration error.
run_case "sso-mixed-causes" 1 "HTTP 404 from https://sso.example.com/settings/public; the last retryable failure was HTTP 500" \
  SMOKE_SSO_URL="https://sso.example.com" SMOKE_API_URL="https://api.example.com" \
  SMOKE_STUB_SSO_MODE=notfound SMOKE_STUB_SSO_API_MODE=servererror

# A base URL that ends with /api still probes the health route outside the
# prefix.
run_case "backend-api-prefix" 0 "the backend answered https://api.example.com/up" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com/api"

# A SSO base URL without the API prefix still finds the route.
run_case "sso-without-prefix" 0 "the SSO answered https://sso.example.com/api/settings/public" \
  SMOKE_SSO_URL="https://sso.example.com" SMOKE_API_URL="" \
  SMOKE_STUB_SSO_MODE=notfound SMOKE_STUB_SSO_API_MODE=ok

# The retry count: an unreachable service was tried three times, and a route
# that answers 404 was tried once.
unreachable_count=$(grep -c '/up$' "$work_dir/log-backend-timeout")
notfound_count=$(grep -c '/settings/public$' "$work_dir/log-sso-notfound")
if [ "$unreachable_count" != "3" ]; then
  echo "FAIL retry-count: expected 3 attempts, got $unreachable_count"
  failed=$((failed + 1))
else
  echo "ok   an unreachable service is retried three times"
  passed=$((passed + 1))
fi
if [ "$notfound_count" != "1" ]; then
  echo "FAIL no-retry-on-404: expected 1 attempt, got $notfound_count"
  failed=$((failed + 1))
else
  echo "ok   a missing route is not retried"
  passed=$((passed + 1))
fi

# The transient answers are retried, like the transport failures.
ratelimit_count=$(grep -c '/up$' "$work_dir/log-backend-ratelimit")
if [ "$ratelimit_count" != "3" ]; then
  echo "FAIL retry-count-429: expected 3 attempts, got $ratelimit_count"
  failed=$((failed + 1))
else
  echo "ok   a rate limit is retried three times"
  passed=$((passed + 1))
fi

# The retries belong to the candidate that failed: a route that answers 404
# is a configuration error and is probed once, even when another candidate of
# the same service has to be retried.
mixed_total=$(grep -c '/settings/public$' "$work_dir/log-sso-mixed-causes")
mixed_api=$(grep -c '/api/settings/public$' "$work_dir/log-sso-mixed-causes")
mixed_plain=$((mixed_total - mixed_api))
if [ "$mixed_plain" != "1" ]; then
  echo "FAIL retry-per-candidate: expected 1 attempt for the 404 candidate, got $mixed_plain"
  failed=$((failed + 1))
else
  echo "ok   a 404 candidate is not probed again by another candidate's retry"
  passed=$((passed + 1))
fi
if [ "$mixed_api" != "3" ]; then
  echo "FAIL retry-per-candidate: expected 3 attempts for the 500 candidate, got $mixed_api"
  failed=$((failed + 1))
else
  echo "ok   the retryable candidate is probed three times"
  passed=$((passed + 1))
fi

# The probes do not accept any transport: only the scheme the deployment
# declared is used, the TLS floor is 1.2 and the redirects are followed up to
# three hops.
env PATH="$bin_dir:$PATH" SMOKE_STUB_LOG="$work_dir/log-transport" \
  SMOKE_STUB_ARGS_LOG="$work_dir/args-transport" SMOKE_RETRY_WAIT=0 \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  bash "$script" >/dev/null 2>&1
transport_args="$(cat "$work_dir/args-transport")"
for flag in --proto --tlsv1.2 --max-redirs; do
  if ! grep -qF -- "$flag" <<<"$transport_args"; then
    echo "FAIL transport-constraints: the probe does not use $flag"
    failed=$((failed + 1))
  else
    echo "ok   transport-constraints ($flag)"
    passed=$((passed + 1))
  fi
done

# The text that comes from outside cannot turn into a workflow command: the
# runner parses a line that starts with "::" as a command of its own.
inject_output=$(env PATH="$bin_dir:$PATH" SMOKE_STUB_LOG="$work_dir/log-inject" \
  SMOKE_RETRY_WAIT=0 SMOKE_SSO_URL="https://sso.example.com/api" \
  SMOKE_API_URL="https://api.example.com" SMOKE_STUB_API_MODE=inject \
  bash "$script" 2>&1)
inject_code=$?
if grep -q '^::warning::' <<<"$inject_output"; then
  echo "FAIL annotation-sanitized: the text of the probe was printed as a workflow command"
  failed=$((failed + 1))
else
  echo "ok   annotation-sanitized"
  passed=$((passed + 1))
fi
if [ "$inject_code" != "1" ] || ! grep -qF "the backend did not answer" <<<"$inject_output"; then
  echo "FAIL annotation-sanitized: the failure was not reported (exit $inject_code)"
  echo "     output: $inject_output"
  failed=$((failed + 1))
else
  echo "ok   annotation-sanitized-report"
  passed=$((passed + 1))
fi

# The published bundle must carry the URL of the service it was built for.
bundle_dir="$work_dir/bundle-src"
mkdir -p "$bundle_dir/assets"
printf 'const api="https://sso.example.com/api";\n' > "$bundle_dir/assets/app.js"
tar -czf "$work_dir/bundle-with-url.tar.gz" -C "$bundle_dir" .

bundle_missing_dir="$work_dir/bundle-missing"
mkdir -p "$bundle_missing_dir/assets"
printf 'const api="https://other.example.com/api";\n' > "$bundle_missing_dir/assets/app.js"
tar -czf "$work_dir/bundle-without-url.tar.gz" -C "$bundle_missing_dir" .

run_case "bundle-with-url" 0 "the published bundle carries https://sso.example.com/api" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="" \
  SMOKE_BUNDLE_ARCHIVE="$work_dir/bundle-with-url.tar.gz" \
  SMOKE_BUNDLE_URL="https://sso.example.com/api"

run_case "bundle-without-url" 1 "the published bundle does not carry https://sso.example.com/api" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="" \
  SMOKE_BUNDLE_ARCHIVE="$work_dir/bundle-without-url.tar.gz" \
  SMOKE_BUNDLE_URL="https://sso.example.com/api"

run_case "bundle-missing" 1 "does not exist" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="" \
  SMOKE_BUNDLE_ARCHIVE="$work_dir/no-bundle.tar.gz" \
  SMOKE_BUNDLE_URL="https://sso.example.com/api"

# An archive that carries a member outside of its own directory is refused
# before it is extracted: the member would write outside of the directory the
# check extracted it into.
tar -czPf "$work_dir/bundle-traversal.tar.gz" -C "$bundle_dir" \
  --transform 's|^\./assets/app.js|../evil.js|' ./assets/app.js 2>/dev/null
run_case "bundle-traversal" 1 "the published bundle carries a member outside of its own directory" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="" \
  SMOKE_BUNDLE_ARCHIVE="$work_dir/bundle-traversal.tar.gz" \
  SMOKE_BUNDLE_URL="https://sso.example.com/api"

if find "$work_dir" -maxdepth 2 -name 'evil.js' | grep -q . ; then
  echo "FAIL bundle-traversal: the archive was extracted outside of its directory"
  failed=$((failed + 1))
else
  echo "ok   bundle-traversal-not-extracted"
  passed=$((passed + 1))
fi

# Without a bundle the check says so instead of pretending it verified one.
run_case "bundle-skipped" 0 "skip the published bundle" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL=""

# A deployment that failed cannot be certified: the services that answer may
# be the ones of the previous release, so the check stops the promotion.
run_case "deploy-failed" 1 "the backend_deploy job finished as 'failure'" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_BACKEND_DEPLOY_RESULT=failure

run_case "frontend-deploy-failed" 1 "the frontend_deploy job finished as 'failure'" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_FRONTEND_DEPLOY_RESULT=failure

# A deployment that did not run leaves nothing to certify: the services that
# answer are the ones of the previous release, so the check stops the
# promotion instead of letting the old release certify the new one.
run_case "deploy-not-run" 1 "the backend_deploy job did not run" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_BACKEND_DEPLOY_RESULT=skipped SMOKE_FRONTEND_DEPLOY_RESULT=skipped

run_case "frontend-deploy-not-run" 1 "the frontend_deploy job did not run" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_WEB_URL="https://app.example.com" \
  SMOKE_BACKEND_DEPLOY_RESULT=success SMOKE_FRONTEND_DEPLOY_RESULT=skipped

# A deployment that did not run and that published no declared service is
# skipped: the services are optional, so a release that declares none of
# them has nothing of that deployment to certify.
run_case "optional-backend-deploy-not-run" 0 "skip the backend_deploy job" \
  SMOKE_SSO_URL="" SMOKE_API_URL="" SMOKE_WEB_URL="https://app.example.com" \
  SMOKE_BACKEND_DEPLOY_RESULT=skipped SMOKE_FRONTEND_DEPLOY_RESULT=success

run_case "optional-web-deploy-not-run" 0 "skip the frontend_deploy job" \
  SMOKE_SSO_URL="https://sso.example.com/api" SMOKE_API_URL="https://api.example.com" \
  SMOKE_WEB_URL="" \
  SMOKE_BACKEND_DEPLOY_RESULT=success SMOKE_FRONTEND_DEPLOY_RESULT=skipped

# The workflow that calls the script must map the declared variables to the
# names the script reads: a typo would only surface at deploy time otherwise.
# The mapping is checked inside the job that runs the script and not in the
# whole file: a string that lives in another job proves nothing.
workflows_dir="$script_dir/../workflows"
workflow_file=""
smoke_body=""
for candidate in "$workflows_dir"/*.yml; do
  [ -f "$candidate" ] || continue
  if grep -q "post-deploy-smoke.sh" "$candidate"; then
    workflow_file="$candidate"
    break
  fi
done

# Prints the body of the job with the given name.
job_body() {
  awk -v job="$1" '
    $0 ~ "^  " job ":" { inside = 1; next }
    inside && /^  [A-Za-z0-9_-]+:/ { inside = 0 }
    inside { print }
  ' "$workflow_file"
}

# True when the given body contains the expected token. The commented lines
# are discarded, so a token that only lives in a comment does not configure
# the job and cannot satisfy a check.
# This is a token presence check, not a mapping validation: the caller passes
# the token it expects to find (a variable name or a full mapping fragment).
# The grep reads all of its input (no -q): a grep that exits on the first
# match closes the pipe and, with pipefail, the status of the pipeline would
# depend on a race.
body_contains_token() {
  local body="$1" expected="$2"
  printf '%s\n' "$body" | awk '/^[[:space:]]*#/ { next } { print }' | grep -F -- "$expected" >/dev/null
}

# Prints the value of a key of the job with the given name. The commented
# lines are discarded, so a commented line cannot satisfy a check: the value
# has to be in the job itself.
# The awk reads all of its input on purpose: an awk that exits on the first
# match closes the pipe of the awk that feeds it, and with pipefail the
# status of the pipeline would depend on a race.
job_field() {
  local job="$1" key="$2"
  job_body "$job" | awk -v key="$key" '
    /^[[:space:]]*#/ { next }
    !done && $0 ~ "^[[:space:]]+" key ":" {
      sub(/^[[:space:]]*[A-Za-z0-9_-]+:[[:space:]]*/, "")
      print
      done = 1
    }
  '
}

# True when the needs of the job contain the given job. The list is split on
# its commas, so a job whose name contains another one is not counted.
# The grep reads all of its input (no -q): a grep that exits on the first
# match closes the pipe and, with pipefail, the status of the pipeline would
# depend on a race.
needs_contains() {
  local job="$1" wanted="$2"
  job_field "$job" needs | tr ',' '\n' | tr -d ' []' | grep -xF "$wanted" >/dev/null
}

if [ -z "$workflow_file" ]; then
  echo "FAIL workflow-wiring: no workflow calls post-deploy-smoke.sh"
  failed=$((failed + 1))
else
  smoke_body="$(job_body post_deploy_smoke)"
  if [ -z "$smoke_body" ]; then
    echo "FAIL workflow-wiring: the workflow has no post_deploy_smoke job"
    failed=$((failed + 1))
  else
    missing=""
    for var in SMOKE_SSO_URL SMOKE_API_URL SMOKE_WEB_URL VITE_SSO_URL VITE_API_URL VITE_APP_URL; do
      body_contains_token "$smoke_body" "$var" || missing="$missing $var"
    done
    if [ -n "$missing" ]; then
      echo "FAIL workflow-wiring: the post_deploy_smoke job does not pass:$missing"
      failed=$((failed + 1))
    else
      echo "ok   workflow-wiring"
      passed=$((passed + 1))
    fi
  fi

  # The release publication waits for the smoke check: a declared service
  # that did not answer has to stop the promotion, not to run next to it.
  if ! needs_contains android_release post_deploy_smoke; then
    echo "FAIL wiring-gate: the android_release job does not depend on post_deploy_smoke"
    failed=$((failed + 1))
  else
    echo "ok   wiring-gate"
    passed=$((passed + 1))
  fi

  # The Play publication is a promotion too, so it waits for the same check.
  # The check that failed has to block it. A check that did not run (nothing
  # was deployed: the tag is not on main) does not block a publication that
  # never had a deployment to verify.
  if ! needs_contains android_play_publish post_deploy_smoke; then
    echo "FAIL wiring-gate-play: the android_play_publish job does not depend on post_deploy_smoke"
    failed=$((failed + 1))
  else
    echo "ok   wiring-gate-play-needs"
    passed=$((passed + 1))
  fi

  # A failed dependency must not turn the check into a skip: when a deploy
  # fails, the check has to run and fail, so the promotion stops. Only a
  # condition that is false on its own (there was no deployment to verify)
  # leaves the check skipped.
  smoke_if="$(job_field post_deploy_smoke if)"
  if ! printf '%s\n' "$smoke_if" | grep -F 'always()' >/dev/null; then
    echo "FAIL wiring-gate-smoke-condition: the post_deploy_smoke condition does not run the check when a deploy failed"
    failed=$((failed + 1))
  else
    echo "ok   wiring-gate-smoke-condition"
    passed=$((passed + 1))
  fi

  play_if="$(job_field android_play_publish if)"
  if [ -z "$play_if" ]; then
    echo "FAIL wiring-gate-play: the android_play_publish job has no condition"
    failed=$((failed + 1))
  elif ! printf '%s\n' "$play_if" | grep -F 'needs.post_deploy_smoke.result' >/dev/null; then
    echo "FAIL wiring-gate-play: the android_play_publish condition does not read the result of the smoke check"
    failed=$((failed + 1))
  elif printf '%s\n' "$play_if" | grep -F "'failure'" >/dev/null; then
    echo "FAIL wiring-gate-play: the android_play_publish condition accepts a failed smoke check"
    failed=$((failed + 1))
  elif ! printf '%s\n' "$play_if" | grep -F "'success'" >/dev/null || ! printf '%s\n' "$play_if" | grep -F "'skipped'" >/dev/null; then
    echo "FAIL wiring-gate-play: the android_play_publish condition does not accept the results of the smoke check"
    failed=$((failed + 1))
  else
    echo "ok   wiring-gate-play-condition"
    passed=$((passed + 1))
  fi
fi

# The mapping must use the exact name the script reads.
mapping_case() {
  local name="$1" expected="$2"
  if ! body_contains_token "$smoke_body" "$expected"; then
    echo "FAIL $name: the post_deploy_smoke job does not map $expected"
    failed=$((failed + 1))
    return
  fi
  echo "ok   $name"
  passed=$((passed + 1))
}

mapping_case "wiring-sso-url" "SMOKE_SSO_URL: \${{ vars.VITE_SSO_URL }}"
mapping_case "wiring-api-url" "SMOKE_API_URL: \${{ vars.VITE_API_URL }}"
mapping_case "wiring-web-url" "SMOKE_WEB_URL: \${{ vars.VITE_APP_URL }}"

# The check has to know how the deployment ended: without these two the
# script cannot tell a failed deployment from a successful one, and the
# services of the previous release would certify a release that never landed.
mapping_case "wiring-backend-deploy-result" "SMOKE_BACKEND_DEPLOY_RESULT: \${{ needs.backend_deploy.result }}"
mapping_case "wiring-frontend-deploy-result" "SMOKE_FRONTEND_DEPLOY_RESULT: \${{ needs.frontend_deploy.result }}"

# A mapping that only lives in a comment does not configure the job: the
# check has to reject it, otherwise a commented-out mapping could pass the
# wiring while the job runs without the variable it needs.
commented_body="    env:
      # SMOKE_SSO_URL: \${{ vars.VITE_SSO_URL }}
"
if body_contains_token "$commented_body" "SMOKE_SSO_URL: \${{ vars.VITE_SSO_URL }}"; then
  echo "FAIL wiring-mapping-comment: a commented mapping satisfies the check"
  failed=$((failed + 1))
else
  echo "ok   wiring-mapping-comment"
  passed=$((passed + 1))
fi

# The script has its own test and the pipeline runs it on every run.
if ! grep -qF "post-deploy-smoke.test.sh" "$workflow_file"; then
  echo "FAIL wiring-test: the workflow does not run post-deploy-smoke.test.sh"
  failed=$((failed + 1))
else
  echo "ok   wiring-test"
  passed=$((passed + 1))
fi

echo
echo "passed: $passed, failed: $failed"
[ "$failed" -eq 0 ] || exit 1
