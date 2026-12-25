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

# Probes one URL. The transport failure and the HTTP status are told apart:
# a connection that does not answer is worth a retry, an answer that says
# "404" is a configuration error and retrying it only wastes the release.
# The transient answers (408 and 429) are worth a retry too: the server or
# the gateway is busy, not misconfigured.
probe_url() {
  local url="$1"

  probe_code=$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' \
    --max-time "$timeout" "$url" 2>"$err_file")
  probe_status=$?
}

# Checks one declared service. It receives the label of the service and the
# candidate URLs, in order: the first one that answers with a 2xx wins.
check_service() {
  local label="$1"
  shift

  local attempt=1
  local wait="$retry_wait"
  local client_detail=""
  local other_detail=""
  local retryable=0
  local url=""

  while [ "$attempt" -le "$attempts" ]; do
    client_detail=""
    other_detail=""
    retryable=0

    for url in "$@"; do
      probe_url "$url"

      if [ "$probe_status" -ne 0 ]; then
        other_detail="$(cat "$err_file")"
        [ -n "$other_detail" ] || other_detail="the request to $url did not answer"
        retryable=1
        continue
      fi

      if [ "$probe_code" -ge 200 ] && [ "$probe_code" -lt 300 ]; then
        echo "ok   $label answered $url with HTTP $probe_code"
        return 0
      fi

      if [ "$probe_code" -ge 400 ] && [ "$probe_code" -lt 500 ]; then
        # 408 and 429 are transient and the rest of the 4xx range is not.
        case "$probe_code" in
          408 | 429)
            other_detail="HTTP $probe_code from $url"
            retryable=1
            ;;
          *)
            client_detail="HTTP $probe_code from $url"
            ;;
        esac
      else
        other_detail="HTTP $probe_code from $url"
        retryable=1
      fi
    done

    # Every candidate answered with a 4xx: the route is not there, and a
    # retry would only repeat the same answer.
    [ "$retryable" -eq 1 ] || break

    attempt=$((attempt + 1))
    if [ "$attempt" -le "$attempts" ]; then
      echo "$label did not answer: retrying in ${wait}s" >&2
      sleep "$wait"
      wait=$((wait * 2))
    fi
  done

  # Both causes are reported when there are two: hiding the retryable failure
  # behind the configuration error would explain the retries wrong.
  if [ -n "$client_detail" ] && [ -n "$other_detail" ]; then
    echo "::error::$label did not answer: $client_detail; the last retryable failure was $other_detail" >&2
  elif [ -n "$client_detail" ]; then
    echo "::error::$label did not answer: $client_detail" >&2
  else
    echo "::error::$label did not answer after $attempts attempts: ${other_detail:-no answer}" >&2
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
    echo "::error::the published bundle $bundle_archive does not exist" >&2
    return 1
  fi

  local dir="$work_dir/bundle"
  mkdir -p "$dir"

  if [ -d "$bundle_archive" ]; then
    cp -R "$bundle_archive/." "$dir/"
  elif ! tar -xzf "$bundle_archive" -C "$dir" 2>"$err_file"; then
    echo "::error::the published bundle could not be extracted: $(cat "$err_file")" >&2
    return 1
  fi

  if grep -rF -q --binary-files=text -- "$bundle_url" "$dir"; then
    echo "ok   the published bundle carries $bundle_url"
    return 0
  fi

  echo "::error::the published bundle does not carry $bundle_url" >&2
  return 1
}

# The check only certifies a release whose deployment succeeded. When a
# deploy job failed, the services that answer are the ones of the previous
# release: the check would pass for a release that never landed. The
# workflow passes the result of each deploy job.
check_deploy_result() {
  local name="$1" result="$2"

  [ -n "$result" ] || return 0

  case "$result" in
    success) ;;
    skipped)
      echo "the $name job did not run: there is no deployment to verify"
      ;;
    *)
      echo "::error::the $name job finished as '$result': the deployed services cannot certify this release" >&2
      return 1
      ;;
  esac

  return 0
}

# The deployment comes first: a failed deployment is not certifiable, and
# probing it would only find the services of the previous release.
deploy_failures=0
check_deploy_result "backend_deploy" "${SMOKE_BACKEND_DEPLOY_RESULT:-}" || deploy_failures=$((deploy_failures + 1))
check_deploy_result "frontend_deploy" "${SMOKE_FRONTEND_DEPLOY_RESULT:-}" || deploy_failures=$((deploy_failures + 1))

if [ "$deploy_failures" -gt 0 ]; then
  echo "::error::the post-deploy smoke check failed: $deploy_failures deployment job(s) did not succeed" >&2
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

check_bundle || failures=$((failures + 1))

if [ "$failures" -gt 0 ]; then
  echo "::error::the post-deploy smoke check failed: $failures check(s) did not pass" >&2
  exit 1
fi

echo "post-deploy smoke check OK"
exit 0
