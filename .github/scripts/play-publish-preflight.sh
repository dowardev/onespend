#!/usr/bin/env bash
# Preflight for publishing the AAB to Google Play.
#
# It runs before the upload and validates the things that can fail late and
# with a cryptic error from the Play API:
#
#   1. The tag is an exact release (vX.Y.Z), with no prerelease suffix.
#   2. The app version matches the tag, and its versionCode is strictly
#      greater than the last published one. The published floor is not only
#      the manual variable: it is also derived from the release history of
#      the repository, so a stale variable cannot let a repeated versionCode
#      through.
#   3. The bundle exists, is signed with the expected certificate (the
#      upload key registered in Play Console) and its manifest declares the
#      same versionCode as the package.json: the artifact that gets uploaded
#      is verified, not only the manifest in the repository.
#   4. The service account credentials are present, are valid JSON, belong to
#      the documented account and its private key is usable.
#
# Every failure says what is wrong and why, with exit code 1. In CI the
# failure also surfaces as an annotation (::error::), so it is visible in the
# run and not only in the step log.
#
# Environment variables (meant for CI and local use):
#   PLAY_TAG                    release tag, e.g. v0.83.0 (required)
#   PLAY_PACKAGE_JSON           front package.json (default front/package.json)
#   PLAY_PACKAGE_JSON_REL       path of the package.json inside the repository
#                               (default front/package.json): this is the one
#                               read in every tag to derive the published
#                               history
#   PLAY_REPO_ROOT              repository the release history is read from
#                               (default: the root of this repository)
#   PLAY_MIN_VERSION_CODE       minimum acceptable versionCode (required, no
#                               default: an empty value is an error, never 0)
#   PLAY_AAB_PATH               bundle to verify
#   PLAY_EXPECTED_CERT_SHA1     SHA-1 of the expected signer (required)
#   PLAY_EXPECTED_CERT_SHA256   SHA-256 of the expected signer (optional)
#   PLAY_SERVICE_ACCOUNT_JSON   content of the service account JSON (required)
#   PLAY_EXPECTED_CLIENT_EMAIL  client_email of the service account allowed to
#                               publish (required: ties the credential to the
#                               documented identity and discards a foreign
#                               account)
#   PLAY_KEYTOOL                keytool binary (default keytool)
#   PLAY_OPENSSL                openssl binary (default openssl)
#   PLAY_KEYSTORE_PATH          keystore to inspect in the 'key' scope
#   PLAY_KEYSTORE_PASSWORD      password of that keystore (read from the
#                               environment by keytool, so it never appears in
#                               the command line)
#   PLAY_KEY_ALIAS              alias of the signing certificate in that
#                               keystore
#   PLAY_VERIFY_WITH_PLAY       required (default) | off
#                               'required' authenticates the credential
#                               against the Google Play API before publishing:
#                               it signs a JWT, exchanges it for a token and
#                               reads the tracks of the app. That way a
#                               disabled account, a key that no longer belongs
#                               to that account or an account without
#                               permission on the app fail in seconds, not
#                               after the whole build.
#                               'off' skips the verification (only for
#                               running the preflight without network).
#   PLAY_PACKAGE_NAME           app id in Play (default
#                               com.dowardev.onespend): it is the app that is
#                               queried and the one the bundle is validated
#                               against
#   PLAY_TOKEN_URL              Google token endpoint
#   PLAY_PLAY_API_URL           androidpublisher endpoint
#   PLAY_NETWORK_TIMEOUT        network timeout in seconds (default 30)
#   PLAY_PREFLIGHT_SCOPE        full (default) | credentials | bundle | key
#                               'credentials' validates only the credential
#                               and the identity: it serves to revalidate the
#                               exact variable fastlane will consume, without
#                               repeating the tag, version and bundle part.
#                               'bundle' validates the artifact (the
#                               signature, the versionCode, the version and
#                               the package of the AAB) and not the
#                               credential: it exists to exercise the release
#                               path on every pull request, without a tag and
#                               without a Play credential in the repository.
#                               In this scope the verification against the
#                               Play API is off.
#                               'key' validates the signing key of the upload
#                               and nothing else: it reads the certificate of
#                               an alias of a keystore and compares it with
#                               the certificate Play expects. Play rejects
#                               any bundle signed with another key, so a
#                               mismatch here is exactly what makes the
#                               upload fail, and it is cheaper to find it
#                               here than in the upload itself. In this scope
#                               the verification against the Play API is off
#                               too: no credential is needed to read the
#                               certificate of a keystore.
#   PLAY_AMBIENT_CREDENTIALS    strict (default) | warn | off
#                               'strict' fails when any ambient Google
#                               credential is present: it is the default
#                               behaviour, because an ambient credential that
#                               is detected and not blocked is a credential
#                               that can take over the upload.
#                               'warn' reports the ones it finds and
#                               continues: the upload always receives an
#                               explicit credential (SUPPLY_JSON_KEY_DATA),
#                               which takes precedence over Application
#                               Default Credentials.
#                               'off' does not check them.
#   PLAY_FORBID_AMBIENT_CREDENTIALS    1 | 0
#                               Legacy option: '1' is equivalent to 'strict'
#                               and '0' to 'warn'. It only applies when
#                               PLAY_AMBIENT_CREDENTIALS was not requested
#                               explicitly.

set -uo pipefail

script_name="play-publish-preflight"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
cd "$repo_root" || exit 1

PLAY_TAG="${PLAY_TAG:-}"
PLAY_PACKAGE_JSON="${PLAY_PACKAGE_JSON:-front/package.json}"
PLAY_PACKAGE_JSON_REL="${PLAY_PACKAGE_JSON_REL:-front/package.json}"
PLAY_REPO_ROOT="${PLAY_REPO_ROOT:-$repo_root}"
PLAY_MIN_VERSION_CODE="${PLAY_MIN_VERSION_CODE:-}"
PLAY_AAB_PATH="${PLAY_AAB_PATH:-front/android/app/build/outputs/bundle/release/app-release.aab}"
PLAY_EXPECTED_CERT_SHA1="${PLAY_EXPECTED_CERT_SHA1:-}"
PLAY_EXPECTED_CERT_SHA256="${PLAY_EXPECTED_CERT_SHA256:-}"
PLAY_SERVICE_ACCOUNT_JSON="${PLAY_SERVICE_ACCOUNT_JSON:-}"
PLAY_EXPECTED_CLIENT_EMAIL="${PLAY_EXPECTED_CLIENT_EMAIL:-}"
PLAY_KEYTOOL="${PLAY_KEYTOOL:-keytool}"
PLAY_OPENSSL="${PLAY_OPENSSL:-openssl}"
PLAY_KEYSTORE_PATH="${PLAY_KEYSTORE_PATH:-}"
PLAY_KEYSTORE_PASSWORD="${PLAY_KEYSTORE_PASSWORD:-}"
PLAY_KEY_ALIAS="${PLAY_KEY_ALIAS:-}"
PLAY_PREFLIGHT_SCOPE="${PLAY_PREFLIGHT_SCOPE:-full}"
PLAY_AMBIENT_CREDENTIALS="${PLAY_AMBIENT_CREDENTIALS:-}"
# The legacy option is still accepted: whoever used it to block ambient
# credentials cannot lose that block because of a rename. It only applies
# when the new policy was not requested explicitly.
if [ -z "$PLAY_AMBIENT_CREDENTIALS" ] && [ -n "${PLAY_FORBID_AMBIENT_CREDENTIALS:-}" ]; then
  case "$PLAY_FORBID_AMBIENT_CREDENTIALS" in
    1) PLAY_AMBIENT_CREDENTIALS="strict" ;;
    0) PLAY_AMBIENT_CREDENTIALS="warn" ;;
    *) PLAY_AMBIENT_CREDENTIALS="invalid-legacy-policy" ;;
  esac
fi
# Without an explicit policy the preflight fails closed. This is a change of
# default: before the rename the default was `warn`, so `warn` has to be
# requested explicitly to keep the old behaviour.
PLAY_AMBIENT_CREDENTIALS="${PLAY_AMBIENT_CREDENTIALS:-strict}"
PLAY_VERIFY_WITH_PLAY="${PLAY_VERIFY_WITH_PLAY:-required}"
PLAY_PACKAGE_NAME="${PLAY_PACKAGE_NAME:-com.dowardev.onespend}"
PLAY_TOKEN_URL="${PLAY_TOKEN_URL:-https://oauth2.googleapis.com/token}"
PLAY_PLAY_API_URL="${PLAY_PLAY_API_URL:-https://androidpublisher.googleapis.com/androidpublisher/v3/applications}"
PLAY_NETWORK_TIMEOUT="${PLAY_NETWORK_TIMEOUT:-30}"

# The failure is reported on stderr and, in GitHub Actions, also as a run
# annotation: an error that only exists in the step log is easy to miss.
fail() {
  local message="$*"
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    # An annotation is a single line, and % / CR have their own escaping.
    printf '::error::%s\n' "$(printf '%s' "$message" | sed -e 's/%/%25/g' -e 's/\r/%0D/g' | tr '\n' ' ')"
  fi
  echo "$script_name: ERROR: $message" >&2
  exit 1
}

warn() {
  echo "$script_name: WARNING: $*" >&2
}

case "$PLAY_PREFLIGHT_SCOPE" in
  full | credentials | bundle | key) ;;
  *) fail "PLAY_PREFLIGHT_SCOPE must be 'full', 'credentials', 'bundle' or 'key', got '$PLAY_PREFLIGHT_SCOPE'" ;;
esac

# The ambient credential policy is one of three: a misspelled value has to
# give a configuration error, not leave the protection in a state nobody
# asked for.
case "$PLAY_AMBIENT_CREDENTIALS" in
  warn | strict | off) ;;
  invalid-legacy-policy) fail "PLAY_FORBID_AMBIENT_CREDENTIALS must be '1' or '0', got '${PLAY_FORBID_AMBIENT_CREDENTIALS:-}'" ;;
  *) fail "PLAY_AMBIENT_CREDENTIALS must be 'warn', 'strict' or 'off', got '$PLAY_AMBIENT_CREDENTIALS'" ;;
esac

# The verification against the Play API is one of two: a misspelled value has
# to give a configuration error, not leave the protection off.
case "$PLAY_VERIFY_WITH_PLAY" in
  required | off) ;;
  *) fail "PLAY_VERIFY_WITH_PLAY must be 'required' or 'off', got '$PLAY_VERIFY_WITH_PLAY'" ;;
esac

# Normalizes a fingerprint: without colons, uppercase.
normalize_fingerprint() {
  printf '%s' "$1" | tr -d ' :' | tr '[:lower:]' '[:upper:]'
}

# ------------------------------------------------- ambient credentials
# Supply falls back to Application Default Credentials when it does not get
# an explicit credential. This job always passes one (SUPPLY_JSON_KEY_DATA),
# and in the Supply code that explicit credential takes precedence: the
# ambient ones are not used. That is why the presence of ambient credentials
# is not an error on its own, but something that is reported (and that in
# 'strict' mode blocks).
ambient_credential_sources() {
  local found=()
  if [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ]; then
    found+=("GOOGLE_APPLICATION_CREDENTIALS=$GOOGLE_APPLICATION_CREDENTIALS")
  fi
  local home="${HOME:-}"
  if [ -n "$home" ]; then
    local adc="$home/.config/gcloud/application_default_credentials.json"
    [ -f "$adc" ] && found+=("$adc")
  fi
  if [ -n "${CLOUDSDK_CONFIG:-}" ]; then
    local adc="$CLOUDSDK_CONFIG/application_default_credentials.json"
    [ -f "$adc" ] && found+=("$adc")
  fi
  printf '%s\n' "${found[@]+"${found[@]}"}"
}

if [ "$PLAY_AMBIENT_CREDENTIALS" != "off" ]; then
  ambient_sources=$(ambient_credential_sources)
  if [ -n "$ambient_sources" ]; then
    if [ "$PLAY_AMBIENT_CREDENTIALS" = "strict" ]; then
      fail "ambient Google credentials are present ($ambient_sources): they would take over the upload"
    fi
    warn "ambient Google credentials are present ($ambient_sources): they are ignored, the upload uses the explicit service account (SUPPLY_JSON_KEY_DATA)"
  fi
fi

# python3 is a hard requirement: without it the package.json cannot be read
# as JSON, the service account cannot be validated and the published history
# cannot be derived. It is checked once, at the beginning, so the failure is
# explicit instead of a weird error later on.
if ! command -v python3 > /dev/null 2>&1; then
  fail "python3 is required to read the package manifest, to validate the Play service account JSON and to read the published version history"
fi

# ----------------------------------------------------------- credentials
# This part runs in both scopes: the credential fastlane consumes is the one
# that has to be tied to the documented identity, whatever else is validated
# around it.
#
# It lives HERE, before the tag and version part, for two reasons: the
# 'credentials' scope is the early check that runs before the native build,
# and the verification against the API (below) has to be able to raise the
# published versionCode floor.
# The 'bundle' and the 'key' scopes do NOT use this part. The 'bundle' one
# exists to exercise the release path (native build, signing with the upload
# key, artifact preflight) on every pull request, without a release tag and
# without a Play credential in the repository. The 'key' one reads a
# keystore, and a keystore says nothing about the account that publishes.
# What a bundle cannot say without a credential is whether the account can
# publish, and that is what the 'credentials' scope answers.
account_email=""
if [ "$PLAY_PREFLIGHT_SCOPE" != "bundle" ] && [ "$PLAY_PREFLIGHT_SCOPE" != "key" ]; then
  if [ -z "$PLAY_SERVICE_ACCOUNT_JSON" ]; then
    fail "the Play service account JSON is empty"
  fi
  if [ -z "$PLAY_EXPECTED_CLIENT_EMAIL" ]; then
    fail "PLAY_EXPECTED_CLIENT_EMAIL is empty: set it to the client_email of the service account allowed to publish"
  fi
  if ! printf '%s' "$PLAY_SERVICE_ACCOUNT_JSON" | python3 -c 'import json,sys; json.load(sys.stdin)' 2> /dev/null; then
    fail "the Play service account JSON is not valid JSON"
  fi

  # The service account is read from the JSON, not with a grep: the identity
  # that publishes has to be exactly the documented one.
  account_email=$(printf '%s' "$PLAY_SERVICE_ACCOUNT_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("client_email") or "")' 2> /dev/null)
  if [ -z "$account_email" ]; then
    fail "the Play service account JSON has no client_email"
  fi
  if [ "$account_email" != "$PLAY_EXPECTED_CLIENT_EMAIL" ]; then
    fail "the Play service account is '$account_email' but the expected one is '$PLAY_EXPECTED_CLIENT_EMAIL'"
  fi

  account_key=$(printf '%s' "$PLAY_SERVICE_ACCOUNT_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("private_key") or "")' 2> /dev/null)
  if [ -z "$account_key" ]; then
    fail "the Play service account JSON has no private_key"
  fi

  # The private key has to be a usable private key, not a truncated or
  # corrupted body: with an invalid body the upload fails while signing the
  # JWT, inside the API, with an error that does not say what the problem
  # was.
  if command -v "$PLAY_OPENSSL" > /dev/null 2>&1; then
    key_file="$(mktemp "${TMPDIR:-/tmp}/play-publish-key.XXXXXX")" || key_file=""
    if [ -n "$key_file" ]; then
      chmod 600 "$key_file"
      printf '%s\n' "$account_key" > "$key_file"
      if ! "$PLAY_OPENSSL" pkey -in "$key_file" -noout -check > /dev/null 2>&1; then
        rm -f "$key_file"
        fail "the private key of the Play service account is not a usable private key"
      fi
      rm -f "$key_file"
    fi
  else
    warn "openssl was not found: the private key of the service account could not be validated offline"
  fi
fi

# --------------------------------------------------------------- upload key
# The 'bundle' and the 'key' scopes do not authenticate against the Play
# API: a caller that asks for that verification with one of them is asking
# for something the scope cannot do, and it has to be said instead of
# silently ignored.
if [ "$PLAY_PREFLIGHT_SCOPE" = "bundle" ] || [ "$PLAY_PREFLIGHT_SCOPE" = "key" ]; then
  if [ "$PLAY_VERIFY_WITH_PLAY" = "required" ]; then
    fail "the $PLAY_PREFLIGHT_SCOPE scope does not authenticate against the Play API: set PLAY_VERIFY_WITH_PLAY=off"
  fi
fi

# The key that signs the published bundle is the one Play has registered for
# the app. Play rejects any artifact signed with another key, and the error
# it returns names both certificates, so a mismatch is easy to find and
# expensive to discover late: it only shows up in the upload.
#
# This scope reads the certificate of an alias of a keystore and compares it
# with the certificate Play expects. It contacts nothing: the password is
# read from the environment by keytool ('-storepass:env'), so it never
# appears in the command line, and no credential is involved.
if [ "$PLAY_PREFLIGHT_SCOPE" = "key" ]; then
  if [ -z "$PLAY_KEYSTORE_PATH" ]; then
    fail "PLAY_KEYSTORE_PATH is empty: there is no keystore to check"
  fi
  if [ ! -f "$PLAY_KEYSTORE_PATH" ]; then
    fail "the keystore '$PLAY_KEYSTORE_PATH' was not found"
  fi
  if [ ! -s "$PLAY_KEYSTORE_PATH" ]; then
    fail "the keystore '$PLAY_KEYSTORE_PATH' is empty"
  fi
  if [ -z "$PLAY_KEYSTORE_PASSWORD" ]; then
    fail "PLAY_KEYSTORE_PASSWORD is empty: the keystore cannot be opened"
  fi
  if [ -z "$PLAY_KEY_ALIAS" ]; then
    fail "PLAY_KEY_ALIAS is empty: there is no alias to check"
  fi
  if [ -z "$PLAY_EXPECTED_CERT_SHA1" ]; then
    fail "PLAY_EXPECTED_CERT_SHA1 is empty: there is no expected signing certificate to check the keystore against"
  fi
  if ! command -v "$PLAY_KEYTOOL" > /dev/null 2>&1; then
    fail "keytool was not found (set PLAY_KEYTOOL to its path)"
  fi

  # The password is exported so that keytool can read it from the
  # environment: it must not travel in the command line, where any process
  # of the runner could read it.
  export PLAY_KEYSTORE_PASSWORD

  if ! keytool_output=$("$PLAY_KEYTOOL" -list -v \
    -keystore "$PLAY_KEYSTORE_PATH" \
    -storepass:env PLAY_KEYSTORE_PASSWORD \
    -alias "$PLAY_KEY_ALIAS" 2>&1); then
    fail "the keystore '$PLAY_KEYSTORE_PATH' could not be read: $(printf '%s' "$keytool_output" | head -n 1)"
  fi

  actual_sha1=$(printf '%s\n' "$keytool_output" | grep -m 1 'SHA1:' | sed 's/.*SHA1: *//')
  actual_sha1=$(normalize_fingerprint "$actual_sha1")
  if [ -z "$actual_sha1" ]; then
    fail "the certificate of the alias '$PLAY_KEY_ALIAS' could not be read from '$PLAY_KEYSTORE_PATH'"
  fi

  expected_sha1=$(normalize_fingerprint "$PLAY_EXPECTED_CERT_SHA1")
  if [ "$actual_sha1" != "$expected_sha1" ]; then
    fail "the upload key signs with SHA-1 $actual_sha1 but the expected upload key is $expected_sha1: Play only accepts the registered key"
  fi

  actual_sha256=""
  if [ -n "$PLAY_EXPECTED_CERT_SHA256" ]; then
    actual_sha256=$(printf '%s\n' "$keytool_output" | grep -m 1 'SHA256:' | sed 's/.*SHA256: *//')
    actual_sha256=$(normalize_fingerprint "$actual_sha256")
    expected_sha256=$(normalize_fingerprint "$PLAY_EXPECTED_CERT_SHA256")
    if [ "$actual_sha256" != "$expected_sha256" ]; then
      fail "the upload key signs with SHA-256 $actual_sha256 but the expected certificate is $expected_sha256"
    fi
  fi

  echo "$script_name: OK"
  echo "  key:          alias '$PLAY_KEY_ALIAS' of '$PLAY_KEYSTORE_PATH'"
  echo "  signer SHA-1: $actual_sha1"
  if [ -n "$actual_sha256" ]; then
    echo "  signer SHA-256: $actual_sha256"
  fi
  exit 0
fi

# ------------------------------------------------ verification against Play
# The offline check above does NOT prove that the account is enabled in
# Google Cloud, that the key still belongs to that account, or that the
# account has permission on the app. That is only known by authenticating: a
# JWT is signed with the private key, exchanged for an access token and the
# tracks of the app are read with that token.
#
# The same call returns the real state of the publication: the highest
# versionCode Play is serving to users and, separately, the highest
# versionCode Play has reserved in a release that is not serving yet (draft
# or halted). The first is the floor that no repository variable can
# guarantee, because a variable can go stale and nobody notices; the second
# is not a published floor, but Play does not reuse a versionCode it already
# received, so nothing can be published with it either.
live_published_code=""
reserved_published_code=""
published_codes=""
if [ "$PLAY_VERIFY_WITH_PLAY" = "required" ]; then
  if ! command -v "$PLAY_OPENSSL" > /dev/null 2>&1; then
    fail "openssl is required to authenticate the Play service account (set PLAY_VERIFY_WITH_PLAY=off to skip the check)"
  fi

  account_file="$(mktemp "${TMPDIR:-/tmp}/play-service-account.XXXXXX")" || account_file=""
  if [ -z "$account_file" ]; then
    fail "the temporary file for the service account could not be created"
  fi
  chmod 600 "$account_file"
  printf '%s' "$PLAY_SERVICE_ACCOUNT_JSON" > "$account_file"

  probe_output=""
  if ! probe_output=$(python3 "$script_dir/play-verify-credential.py" \
    --service-account-file "$account_file" \
    --package-name "$PLAY_PACKAGE_NAME" \
    --token-url "$PLAY_TOKEN_URL" \
    --play-api-url "$PLAY_PLAY_API_URL" \
    --timeout "$PLAY_NETWORK_TIMEOUT" \
    --openssl "$PLAY_OPENSSL" 2>&1); then
    rm -f "$account_file"
    fail "the Play service account could not be verified against Google Play: $probe_output"
  fi
  rm -f "$account_file"

  IFS=' ' read -r probe_status probe_live_code probe_tracks probe_reserved_code <<< "$probe_output"
  if [ "$probe_status" != "OK" ] || ! printf '%s' "$probe_live_code" | grep -Eq '^[0-9]+$' \
    || ! printf '%s' "$probe_reserved_code" | grep -Eq '^[0-9]+$'; then
    fail "the Play credential verification returned an unexpected result: '$probe_output'"
  fi
  live_published_code="$probe_live_code"
  reserved_published_code="$probe_reserved_code"
  # The exact set of the versionCodes that Play is serving to users. The
  # maximum is not enough: a later release can already be live while the
  # candidate was never published, and a numeric comparison would read
  # that as an already published build.
  published_codes="$(printf '%s\n' "$probe_output" | sed -n 's/^PUBLISHED_CODES //p' | head -n 1)"
fi

if [ "$PLAY_PREFLIGHT_SCOPE" = "credentials" ]; then
  # Only the credential: the tag, version and bundle part was already
  # validated in the full preflight, and what matters here is the exact
  # variable fastlane is going to consume.
  echo "$script_name: OK"
  echo "  credentials:  service account $account_email"
  if [ -n "$live_published_code" ]; then
    echo "  play state:   live versionCode $live_published_code ($probe_tracks tracks)"
    if [ "$reserved_published_code" -gt 0 ]; then
      echo "  reserved:     versionCode $reserved_published_code (a release that is not published to users)"
    fi
  fi
  exit 0
fi

# ---------------------------------------------------------------- tag
if [ -z "$PLAY_TAG" ]; then
  fail "PLAY_TAG is empty: there is no release tag to publish"
fi
# The tag grammar lives in a single file, shared with the workflow gate: if
# it is duplicated, the gate and the preflight can disagree.
if ! bash "$script_dir/release-tag.sh" stable "$PLAY_TAG"; then
  fail "release tag '$PLAY_TAG' must be an exact vX.Y.Z tag (prerelease tags are not published to Play)"
fi

# ------------------------------------------------------------ package.json
if [ ! -f "$PLAY_PACKAGE_JSON" ]; then
  fail "package file '$PLAY_PACKAGE_JSON' was not found"
fi

package_version=""
version_code=""
# python3 reads the package.json as what it is (JSON), not with a regular
# expression over the text.
if ! parsed=$(python3 - "$PLAY_PACKAGE_JSON" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        data = json.load(handle)
except Exception as error:
    sys.stderr.write(str(error))
    sys.exit(1)

version = data.get("version", "")
version_code = data.get("versionCode", "")
# The type matters: a text versionCode ("8300") is not an integer even if it
# prints like a numeric one, and the comparison with -le needs an integer.
is_integer = isinstance(version_code, int) and not isinstance(version_code, bool)
# Explicit separator: an absent value has to travel as an empty field and not
# as the word that occupies its place.
print("%s|%s|%s" % (version, version_code, "yes" if is_integer else "no"))
PY
); then
  fail "package file '$PLAY_PACKAGE_JSON' is not valid JSON"
fi
IFS='|' read -r package_version version_code version_code_is_integer <<< "$parsed"
if [ -z "$package_version" ]; then
  fail "package file '$PLAY_PACKAGE_JSON' has no version"
fi

tag_version="${PLAY_TAG#v}"
if [ "$package_version" != "$tag_version" ]; then
  fail "release tag '$PLAY_TAG' does not match the package version '$package_version'"
fi

if [ -z "$version_code" ]; then
  fail "package file '$PLAY_PACKAGE_JSON' has no versionCode"
fi
# The versionCode has to be an integer: bash compares with -le, and with a
# non numeric operand it returns an error and a false status, which would
# skip the comparison and let the preflight approve a versionCode that was
# never compared against the published minimum.
if [ "$version_code_is_integer" != "yes" ]; then
  fail "package file '$PLAY_PACKAGE_JSON' has a versionCode that is not an integer: '$version_code'"
fi
if [ -z "$PLAY_MIN_VERSION_CODE" ]; then
  fail "PLAY_MIN_VERSION_CODE is empty: set it to the last published versionCode"
fi
if ! printf '%s' "$PLAY_MIN_VERSION_CODE" | grep -Eq '^[0-9]+$'; then
  fail "PLAY_MIN_VERSION_CODE must be a number, got '$PLAY_MIN_VERSION_CODE'"
fi
# The decimal form has to be canonical. Bash reads a number with leading
# zeros as octal: a value like 08300 is not a valid number in that base, the
# comparison with -le or -gt returns an error and a false status, and the
# floor would be compared against nothing. A non canonical value is rejected
# before comparing, not after.
if ! printf '%s' "$PLAY_MIN_VERSION_CODE" | grep -Eq '^(0|[1-9][0-9]*)$'; then
  fail "PLAY_MIN_VERSION_CODE must be a decimal number without leading zeros, got '$PLAY_MIN_VERSION_CODE'"
fi

# ---------------------------------------------- published versionCode floor
# The manual variable is a part of the floor, not the whole floor: if the
# operator publishes a release and does not bump the variable, the history of
# the repository still says what the last really published versionCode was.
# The effective floor is the greater of the two.
#
# Only the releases before the one being published are considered: the
# current release is not published yet, and the later ones cannot have come
# out yet.
#
# Only stable tags (vX.Y.Z) count from the history: Google Play receives one
# release per exact tag, and the prereleases (alpha, beta, rc, dryrun) go to
# F-Droid and are never published to Play. If a prerelease counted towards
# the floor, a valid versionCode would be blocked by a release Google Play
# never saw.
published_floor=$(python3 - "$PLAY_REPO_ROOT" "$package_version" "$PLAY_PACKAGE_JSON_REL" "$script_dir/release-tag.sh" <<'PY'
import json
import re
import subprocess
import sys

root, current_version, manifest_rel, tag_script = (
    sys.argv[1],
    sys.argv[2],
    sys.argv[3],
    sys.argv[4],
)


def stable_pattern(path):
    """The tag grammar lives in release-tag.sh.

    Copying it here would let the two copies drift apart: the preflight
    would count towards the floor a tag that the workflow gate does not
    recognise as a release (for example a suffix that is not alpha, beta, rc
    nor dryrun), and the floor would stop being the floor.

    From the Play history the pattern of the stable tags is read: the
    prereleases are releases for F-Droid, but they do not reach Google Play,
    and their versionCode cannot be the floor of what Play already
    published.
    """
    try:
        with open(path, encoding="utf-8") as handle:
            for line in handle:
                if line.startswith("stable_version_pattern="):
                    pattern = line.split("=", 1)[1].strip().strip("'\"")
                    return re.compile(pattern)
    except OSError:
        pass
    sys.stderr.write("the release tag grammar could not be read from %s" % path)
    sys.exit(3)


stable_re = stable_pattern(tag_script)


def git(*args):
    return subprocess.run(
        ["git", "-C", root, *args], capture_output=True, text=True, check=False
    )


try:
    current = tuple(int(part) for part in current_version.split("."))
except ValueError:
    sys.exit(0)

if len(current) != 3:
    sys.exit(0)

tags = git("tag", "--list")
if tags.returncode != 0:
    sys.exit(0)

best = None
for tag in tags.stdout.split():
    match = stable_re.match(tag)
    if not match:
        continue
    # The stable pattern captures the three numbers of the version.
    try:
        version = tuple(int(part) for part in match.groups()[:3])
    except ValueError:
        continue
    # Only the earlier releases: the current one is not published yet.
    if version >= current:
        continue
    shown = git("show", "%s:%s" % (tag, manifest_rel))
    if shown.returncode != 0:
        continue
    try:
        data = json.loads(shown.stdout)
    except Exception:
        continue
    code = data.get("versionCode")
    if not isinstance(code, int) or isinstance(code, bool):
        # Same fallback the Gradle build uses when the manifest does not
        # carry an explicit versionCode.
        code = version[0] * 100000 + version[1] * 100 + version[2]
    if best is None or code > best:
        best = code

if best is not None:
    print(best)
PY
) || fail "the published versionCode floor could not be computed from the release history"
published_floor="${published_floor//[^0-9]/}"

effective_floor="$PLAY_MIN_VERSION_CODE"
floor_source="PLAY_MIN_VERSION_CODE"
if [ -n "$published_floor" ]; then
  if [ "$((10#$published_floor))" -gt "$((10#$effective_floor))" ]; then
    effective_floor="$published_floor"
    floor_source="the release history of the repository"
  else
    floor_source="PLAY_MIN_VERSION_CODE and the release history of the repository"
  fi
else
  floor_source="PLAY_MIN_VERSION_CODE (the release history was not available)"
fi

# The real state of Play wins: it is the only floor that does not depend on
# someone keeping a variable up to date. If the live state already has a
# higher versionCode, that is the floor, and a release with an equal or lower
# versionCode is rejected before touching the API.
#
# All the arithmetic is explicitly decimal (10#): with an operand that has
# leading zeros bash would read it as octal, the comparison would return an
# error and a false status, and the floor would be compared against nothing.
if [ -n "$live_published_code" ]; then
  if [ "$((10#$live_published_code))" -gt "$((10#$effective_floor))" ]; then
    effective_floor="$live_published_code"
    floor_source="the live state of Google Play"
  else
    floor_source="$floor_source and the live state of Google Play"
  fi
fi

# A versionCode that Google Play already published cannot be uploaded again.
# That is not a defect of the tag: it is the state of the release. The same
# tag can be re-run (the tag was moved to a commit that is already released)
# and the upload has to be skipped instead of failing the whole deployment.
#
# The marker below is the only thing the workflow reads to skip the upload:
# the preflight itself never mutates anything.
#
# The candidate counts as published only when its exact versionCode is one
# of the versionCodes that Play is serving. A higher live versionCode is
# NOT evidence of that: it may belong to a later release that went out
# while this candidate was never published, and skipping the upload then
# would turn a missing release into a green deployment.
if [ -n "$published_codes" ] && [[ ",$published_codes," == *",$version_code,"* ]]; then
  echo "$script_name: the release is already published in Google Play: the versionCode $version_code is one of the versionCodes that Play is serving"
  echo "PLAY_UPLOAD_STATUS=already_published"
  exit 0
fi

if [ "$((10#$version_code))" -le "$((10#$effective_floor))" ]; then
  fail "versionCode $version_code is not greater than the last published versionCode $effective_floor ($floor_source)"
fi

# A versionCode that Play already received cannot be used again, and not only
# the one of a live release: also the one of a release in draft (not serving
# users yet) or halted (not serving anymore). That is why it is checked
# apart from the published floor, with its own message: it is not a
# published versionCode, but it is consumed.
if [ -n "$reserved_published_code" ] && [ "$((10#$reserved_published_code))" -ge "$((10#$version_code))" ]; then
  fail "versionCode $version_code is not greater than the versionCode $reserved_published_code that Google Play already reserved in a release that is not published to users: Play does not reuse a versionCode it already received"
fi

# ------------------------------------------------------------------- AAB
if [ ! -f "$PLAY_AAB_PATH" ]; then
  fail "the Android App Bundle '$PLAY_AAB_PATH' was not found"
fi
if [ ! -s "$PLAY_AAB_PATH" ]; then
  fail "the Android App Bundle '$PLAY_AAB_PATH' is empty"
fi
if [ -z "$PLAY_EXPECTED_CERT_SHA1" ]; then
  fail "PLAY_EXPECTED_CERT_SHA1 is empty: there is no expected signing certificate to check the bundle against"
fi

if ! command -v "$PLAY_KEYTOOL" > /dev/null 2>&1; then
  fail "keytool was not found (set PLAY_KEYTOOL to its path)"
fi

if ! cert_output=$("$PLAY_KEYTOOL" -printcert -jarfile "$PLAY_AAB_PATH" 2>&1); then
  fail "the Android App Bundle '$PLAY_AAB_PATH' is not a signed bundle: $(printf '%s' "$cert_output" | head -n 1)"
fi

actual_sha1=$(printf '%s\n' "$cert_output" | grep -m 1 'SHA1:' | sed 's/.*SHA1: *//')
actual_sha1=$(normalize_fingerprint "$actual_sha1")
if [ -z "$actual_sha1" ]; then
  fail "the signing certificate of '$PLAY_AAB_PATH' could not be read"
fi

expected_sha1=$(normalize_fingerprint "$PLAY_EXPECTED_CERT_SHA1")
if [ "$actual_sha1" != "$expected_sha1" ]; then
  fail "the Android App Bundle is signed with $actual_sha1 but the expected upload key is $expected_sha1"
fi

if [ -n "$PLAY_EXPECTED_CERT_SHA256" ]; then
  actual_sha256=$(printf '%s\n' "$cert_output" | grep -m 1 'SHA256:' | sed 's/.*SHA256: *//')
  actual_sha256=$(normalize_fingerprint "$actual_sha256")
  expected_sha256=$(normalize_fingerprint "$PLAY_EXPECTED_CERT_SHA256")
  if [ "$actual_sha256" != "$expected_sha256" ]; then
    fail "the Android App Bundle is signed with SHA-256 $actual_sha256 but the expected certificate is $expected_sha256"
  fi
fi

# ------------------------------- the bundle and the package.json must match
# The manifest of an AAB is a binary protobuf (not an XML), so it is read by
# decoding its fields. The versionCode that gets uploaded is the one of the
# bundle: if the package.json and the bundle do not match, a different
# version is uploaded than the one that was supposedly reviewed.
if ! bundle_manifest=$(python3 - "$PLAY_AAB_PATH" <<'PY'
import sys
import zipfile


def read_varint(data, index):
    result = 0
    shift = 0
    while True:
        byte = data[index]
        index += 1
        result |= (byte & 0x7F) << shift
        if not byte & 0x80:
            return result, index
        shift += 7


def fields(data):
    index = 0
    parsed = []
    while index < len(data):
        key, index = read_varint(data, index)
        number, wire = key >> 3, key & 7
        if wire == 0:
            value, index = read_varint(data, index)
            parsed.append((number, "varint", value))
        elif wire == 2:
            length, index = read_varint(data, index)
            parsed.append((number, "bytes", data[index:index + length]))
            index += length
        elif wire == 5:
            index += 4
            parsed.append((number, "fixed32", None))
        elif wire == 1:
            index += 8
            parsed.append((number, "fixed64", None))
        else:
            raise ValueError("unsupported wire type %d" % wire)
    return parsed


def as_text(data):
    try:
        text = data.decode("utf-8")
    except Exception:
        return None
    if not text or any(character < " " for character in text):
        return None
    return text


def attributes_of(element):
    """The attributes of a manifest element (name, value).

    The manifest of a real AAB is a binary aapt2 protobuf. In the real
    bundle the attributes of the element arrive in field 4 and each
    attribute carries the name in field 2 and the value in field 3.

    The other two known shapes are accepted, because a change in the aapt2
    schema cannot leave the preflight unable to read a bundle that is
    indeed valid:
      * the attributes in field 3, with the name in 2 and the value in 3;
      * the attributes in field 3, with the name in 1 and the value in 2 (the
        Resources.proto schema).
    The shape of the real bundle is read first: if the name is read wrong,
    the preflight fails instead of approving the wrong bundle.
    """
    found = []
    try:
        parsed = fields(element)
    except Exception:
        return found
    for number, kind, value in parsed:
        if number not in (3, 4) or kind != "bytes":
            continue
        try:
            inner = fields(value)
        except Exception:
            continue
        name = None
        text = None
        fallback_name = None
        fallback_text = None
        for inner_number, inner_kind, inner_value in inner:
            if inner_kind != "bytes":
                continue
            if inner_number == 1:
                fallback_name = as_text(inner_value)
            elif inner_number == 2:
                name = as_text(inner_value)
                fallback_text = as_text(inner_value)
            elif inner_number == 3:
                text = as_text(inner_value)
        if name is not None and text is not None:
            found.append((name, text))
        elif fallback_name is not None and fallback_text is not None:
            found.append((fallback_name, fallback_text))
    return found


def collect(data, depth=0, found=None):
    """Looks for the manifest attributes in the whole tree."""
    if found is None:
        found = []
    try:
        parsed = fields(data)
    except Exception:
        return found
    for number, kind, value in parsed:
        if kind != "bytes":
            continue
        for name, text in attributes_of(value):
            found.append((depth, name, text))
        if number in (1, 4, 5, 7):
            collect(value, depth + 1, found)
    return found


try:
    with zipfile.ZipFile(sys.argv[1]) as bundle:
        raw = bundle.read("base/manifest/AndroidManifest.xml")
except KeyError:
    sys.stderr.write("the bundle has no base/manifest/AndroidManifest.xml")
    sys.exit(2)
except Exception as error:
    sys.stderr.write(str(error))
    sys.exit(2)

values = {}
for depth, name, text in collect(raw):
    if name in ("versionCode", "versionName", "package") and name not in values:
        values[name] = text if text is not None else ""

print("%s|%s|%s" % (
    values.get("versionCode", ""),
    values.get("versionName", ""),
    values.get("package", ""),
))
PY
); then
  fail "the Android App Bundle '$PLAY_AAB_PATH' has no readable manifest: the bundle cannot be tied to the package version"
fi
IFS='|' read -r bundle_version_code bundle_version_name bundle_package_name <<< "$bundle_manifest"

if [ -z "$bundle_version_code" ]; then
  fail "the Android App Bundle '$PLAY_AAB_PATH' does not declare a versionCode"
fi
# A field that cannot be read is not a field that matches: if the
# comparison is skipped, a bundle without package (or without version) would
# pass the check without having shown that it is the one of the app that is
# going to be published.
if [ -z "$bundle_package_name" ]; then
  fail "the Android App Bundle '$PLAY_AAB_PATH' does not declare a package: the bundle cannot be tied to the app that is going to be published"
fi
# The bundle has to be the app that is going to be published: an AAB of
# another application would reach the Play API and fail there, with an error
# that does not say the problem was the wrong bundle.
if [ -n "$PLAY_PACKAGE_NAME" ] && [ "$bundle_package_name" != "$PLAY_PACKAGE_NAME" ]; then
  fail "the built bundle declares package '$bundle_package_name' but the expected package is '$PLAY_PACKAGE_NAME'"
fi
if [ "$bundle_version_code" != "$version_code" ]; then
  fail "the built bundle declares versionCode $bundle_version_code but the package manifest declares $version_code"
fi
if [ -z "$bundle_version_name" ]; then
  fail "the Android App Bundle '$PLAY_AAB_PATH' does not declare a version name"
fi
if [ "$bundle_version_name" != "$package_version" ]; then
  fail "the built bundle declares version $bundle_version_name but the package manifest declares $package_version"
fi

echo "$script_name: OK"
if [ -n "$account_email" ]; then
  echo "  credentials:  service account $account_email"
fi
if [ -n "$live_published_code" ]; then
  echo "  play state:   live versionCode $live_published_code ($probe_tracks tracks)"
  if [ "$reserved_published_code" -gt 0 ]; then
    echo "  reserved:     versionCode $reserved_published_code (a release that is not published to users)"
  fi
fi
echo "  tag:          $PLAY_TAG"
echo "  version:      $package_version (versionCode $version_code)"
echo "  bundle:       $PLAY_AAB_PATH (versionCode $bundle_version_code)"
echo "  signer SHA-1: $actual_sha1"
echo "  published:    versionCode $effective_floor ($floor_source)"
