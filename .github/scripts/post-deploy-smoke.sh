#!/usr/bin/env bash
# Verifies that the services the deployment declared answer after the deploy.
#
# The release pipeline publishes the backend and the web and finishes without
# checking that anything it published answers: a deploy that breaks the login
# leaves the pipeline green, and the first person to notice is a user trying
# to sign in.
#
# The check can only assert what the deployment declared, because both
# services are optional: the backend is opt-in and the SSO URL is configured
# per deployment. A service that is not declared is reported as skipped and
# never fails the release.
#
# The SSO is probed on a read-only route: the check never writes data on the
# server.
#
# The check reports and stops the promotion. It does not roll back: that stays
# a manual decision.
#
# Environment:
#   SMOKE_SSO_URL           optional. Base URL of the SSO API (VITE_SSO_URL).
#                           When empty the SSO is reported as skipped.
#   SMOKE_API_URL           optional. Base URL of the backend (VITE_API_URL).
#                           When empty the backend is reported as skipped.
#   SMOKE_WEB_URL           optional. Base URL of the published web
#                           (VITE_APP_URL). When empty the web is reported as
#                           skipped.
#   SMOKE_SSO_PATH          optional. Read-only route of the SSO
#                           (default /settings/public).
#   SMOKE_API_PATH          optional. Health route of the backend
#                           (default /up).
#   SMOKE_TIMEOUT           optional. Seconds per request (default 15).
#   SMOKE_ATTEMPTS          optional. Attempts per service (default 3).
#   SMOKE_RETRY_WAIT        optional. Seconds before the first retry
#                           (default 5). Every further retry waits twice as
#                           long, so a flaky network gets more room.
#   SMOKE_BUNDLE_ARCHIVE    optional. Path of the published frontend bundle
#                           (a tar.gz or a directory).
#   SMOKE_BUNDLE_URL        optional. URL the published bundle must carry.
#   SMOKE_BACKEND_DEPLOY_RESULT  optional. How the backend deploy job ended
#                           (success, skipped, failure, cancelled). When it
#                           is not success the check stops the promotion.
#   SMOKE_FRONTEND_DEPLOY_RESULT optional. How the frontend deploy job ended.
#
# Exit code 0 when every declared service answered.

set -uo pipefail

sso_base="${SMOKE_SSO_URL:-}"
api_base="${SMOKE_API_URL:-}"
sso_path="${SMOKE_SSO_PATH:-/settings/public}"
api_path="${SMOKE_API_PATH:-/up}"
timeout="${SMOKE_TIMEOUT:-15}"
attempts="${SMOKE_ATTEMPTS:-3}"
retry_wait="${SMOKE_RETRY_WAIT:-5}"
bundle_archive="${SMOKE_BUNDLE_ARCHIVE:-}"
bundle_url="${SMOKE_BUNDLE_URL:-}"
web_base="${SMOKE_WEB_URL:-}"

# The working directory is created before anything else: without it there is
# nowhere to keep the stderr of the probes, and the trap below must never run
# with an empty path.
work_dir="$(mktemp -d)" || work_dir=""
if [ -z "$work_dir" ] || [ ! -d "$work_dir" ]; then
  echo "::error::the temporary working directory could not be created" >&2
  exit 1
fi
trap 'rm -rf -- "$work_dir"' EXIT
err_file="$work_dir/stderr"

probe_status=0
probe_code=""

# Sanitizes the text that goes into a workflow annotation. The runner parses
# a line that starts with "::" as a workflow command of its own, so a newline
# or a control character inside a message could turn it into another command.
sanitize_note() {
  local text="$1"

  # The control characters go away: a newline would split the annotation in
  # two, and the first half could be read as a command.
  text="$(printf '%s' "$text" | tr -d '\000-\037')"
  # A percent is the escape character of the workflow commands.
  printf '%s' "${text//%/%25}"
}

# Reports a failure as a workflow annotation, with its text sanitized.
fail() {
  echo "::error::$(sanitize_note "$1")" >&2
}

# Probes one URL. The transport failure and the HTTP status are told apart:
# a connection that does not answer is worth a retry, an answer that says
# "404" is a configuration error and retrying it only wastes the release.
# The transient answers (408 and 429) are worth a retry too: the server or
# the gateway is busy, not misconfigured.
probe_url() {
  local url="$1"

  # The transport is constrained: only the scheme the deployment declared is
  # accepted, the TLS floor is 1.2 and a redirect chain is followed up to
  # three hops. A plain http URL may be upgraded to https, never downgraded.
  local proto="=https"
  case "$url" in
    http://*) proto="=http,=https" ;;
  esac

  probe_code=$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
    --max-time "$timeout" --location --max-redirs 3 --proto "$proto" --tlsv1.2 \
    "$url" 2>"$err_file")
  probe_status=$?
}

# Checks one declared service. It receives the label of the service and the
# candidate URLs, in order: the first one that answers with a 2xx wins.
#
# Every candidate is retried on its own: a candidate that answers a 4xx is a
# configuration error and is probed once, while a candidate that does not
# answer is probed up to the configured number of attempts. The retries of
# one candidate never probe another one again.
check_service() {
  local label="$1"
  shift

  local attempt=1
  local wait="$retry_wait"
  local client_detail=""
  local other_detail=""
  local retryable=1
  local url=""

  for url in "$@"; do
    attempt=1
    wait="$retry_wait"

    while [ "$attempt" -le "$attempts" ]; do
      probe_url "$url"

      if [ "$probe_status" -ne 0 ]; then
        other_detail="$(cat "$err_file")"
        [ -n "$other_detail" ] || other_detail="the request to $url did not answer"
        retryable=1
      elif [ "$probe_code" -ge 200 ] && [ "$probe_code" -lt 300 ]; then
        echo "ok   $label answered $url with HTTP $probe_code"
        return 0
      elif [ "$probe_code" -ge 400 ] && [ "$probe_code" -lt 500 ]; then
        # 408 and 429 are transient and the rest of the 4xx range is not.
        case "$probe_code" in
          408 | 429)
            other_detail="HTTP $probe_code from $url"
            retryable=1
            ;;
          *)
            client_detail="HTTP $probe_code from $url"
            retryable=0
            ;;
        esac
      else
        other_detail="HTTP $probe_code from $url"
        retryable=1
      fi

      # A configuration error is not retried: the route is not there and a
      # retry would only repeat the same answer.
      [ "$retryable" -eq 1 ] || break

      attempt=$((attempt + 1))
      if [ "$attempt" -le "$attempts" ]; then
        echo "$label did not answer: retrying $url in ${wait}s" >&2
        sleep "$wait"
        wait=$((wait * 2))
      fi
    done
  done

  # Both causes are reported when there are two: hiding the retryable failure
  # behind the configuration error would explain the retries wrong.
  if [ -n "$client_detail" ] && [ -n "$other_detail" ]; then
    fail "$label did not answer: $client_detail; the last retryable failure was $other_detail"
  elif [ -n "$client_detail" ]; then
    fail "$label did not answer: $client_detail"
  else
    fail "$label did not answer after $attempts attempts: ${other_detail:-no answer}"
  fi
  return 1
}

# The published bundle must carry the URL of the service it was built for: a
# bundle that does not carry it ships an app that cannot reach the SSO.
check_bundle() {
  if [ -z "$bundle_archive" ] || [ -z "$bundle_url" ]; then
    echo "skip the published bundle: no bundle archive or no URL was declared"
    return 0
  fi

  if [ ! -e "$bundle_archive" ]; then
    fail "the published bundle $bundle_archive does not exist"
    return 1
  fi

  local dir="$work_dir/bundle"
  mkdir -p "$dir"

  if [ -d "$bundle_archive" ]; then
    cp -R "$bundle_archive/." "$dir/"
  else
    # The members of the archive are read before it is extracted: a member
    # whose name escapes its own directory would write outside of it.
    if ! tar -tzf "$bundle_archive" > "$work_dir/members.txt" 2>"$err_file"; then
      fail "the published bundle could not be read: $(cat "$err_file")"
      return 1
    fi
    if grep -E '(^/|(^|/)\.\.(/|$))' "$work_dir/members.txt" >/dev/null; then
      fail "the published bundle carries a member outside of its own directory"
      return 1
    fi
    # The extraction keeps the safe defaults of tar: the owner of the
    # archive is not restored and the leading slashes are removed.
    if ! tar -xzf "$bundle_archive" --no-same-owner -C "$dir" 2>"$err_file"; then
      fail "the published bundle could not be extracted: $(cat "$err_file")"
      return 1
    fi
  fi

  if grep -rF -q --binary-files=text -- "$bundle_url" "$dir"; then
    echo "ok   the published bundle carries $bundle_url"
    return 0
  fi

  fail "the published bundle does not carry $bundle_url"
  return 1
}

# The check only certifies a release whose deployment succeeded. When a
# deploy job failed or did not run, the services that answer are the ones
# of the previous release: the check would pass for a release that never
# landed. The workflow passes the result of each deploy job.
#
# The services are optional, so a deployment that published no declared
# service has nothing of this release to certify: that deployment is
# skipped instead of failing the release. A deployment that did publish a
# declared service has to have run.
check_deploy_result() {
  local name="$1" result="$2" declared="$3"

  [ -n "$result" ] || return 0

  case "$result" in
    success) ;;
    skipped)
      if [ "$declared" != "yes" ]; then
        echo "skip the $name job: it did not run and it published no declared service"
        return 0
      fi
      # A deploy job that did not run did not deploy this release: the
      # services that answer are the ones of the previous release, so they
      # cannot certify this one.
      fail "the $name job did not run: the deployed services cannot certify this release"
      return 1
      ;;
    *)
      fail "the $name job finished as '$result': the deployed services cannot certify this release"
      return 1
      ;;
  esac

  return 0
}

# A deployment that publishes a declared service cannot be left out: the
# declared service has to be the one of this release. The backend job also
# publishes the SSO, so both declarations count for it.
backend_declared=no
if [ -n "$api_base" ] || [ -n "$sso_base" ]; then
  backend_declared=yes
fi
web_declared=no
if [ -n "$web_base" ]; then
  web_declared=yes
fi

# The deployment comes first: a failed deployment is not certifiable, and
# probing it would only find the services of the previous release.
deploy_failures=0
check_deploy_result "backend_deploy" "${SMOKE_BACKEND_DEPLOY_RESULT:-}" "$backend_declared" || deploy_failures=$((deploy_failures + 1))
check_deploy_result "frontend_deploy" "${SMOKE_FRONTEND_DEPLOY_RESULT:-}" "$web_declared" || deploy_failures=$((deploy_failures + 1))

if [ "$deploy_failures" -gt 0 ]; then
  fail "the post-deploy smoke check failed: $deploy_failures deployment job(s) did not succeed"
  exit 1
fi

failures=0

# The SSO base URL is the API base: the official configuration ends with
# /api. When it does not, the API prefix is tried as well, so the check
# answers for the two shapes a deployment can declare.
sso_base="${sso_base%/}"
if [ -n "$sso_base" ]; then
  sso_candidates=("$sso_base$sso_path")
  case "$sso_base" in
    */api) ;;
    *) sso_candidates+=("$sso_base/api$sso_path") ;;
  esac
  check_service "the SSO" "${sso_candidates[@]}" || failures=$((failures + 1))
else
  echo "skip the SSO: no SSO URL was declared"
fi

# The health route of the backend is registered outside the API prefix, so a
# base URL that ends with /api is stripped before the probe.
api_base="${api_base%/}"
api_root="$api_base"
case "$api_root" in
  */api) api_root="${api_root%/api}" ;;
esac
if [ -n "$api_root" ]; then
  check_service "the backend" "$api_root$api_path" || failures=$((failures + 1))
else
  echo "skip the backend: no API URL was declared"
fi

# The published web is a service too: a frontend that is published and does
# not answer would send the promotion to a release that nobody can open.
web_base="${web_base%/}"
if [ -n "$web_base" ]; then
  check_service "the web" "$web_base/" || failures=$((failures + 1))
else
  echo "skip the web: no web URL was declared"
fi

check_bundle || failures=$((failures + 1))

if [ "$failures" -gt 0 ]; then
  fail "the post-deploy smoke check failed: $failures check(s) did not pass"
  exit 1
fi

echo "post-deploy smoke check OK"
exit 0
