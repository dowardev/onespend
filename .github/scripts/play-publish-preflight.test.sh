#!/usr/bin/env bash
# Tests for .github/scripts/play-publish-preflight.sh.
#
# The preflight gates the Google Play upload, so the test builds a real signed
# jar (with a temporary keystore) and asserts that the script reports the right
# cause for each failure the Play upload can hit: a prerelease tag, a tag that
# does not match the package, a versionCode that is not greater than the last
# published one, a missing bundle, a bundle signed with the wrong key, and
# missing or malformed credentials.
#
# Run it from the repository root:  bash .github/scripts/play-publish-preflight.test.sh

set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$script_dir/play-publish-preflight.sh"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

passed=0
failed=0

# ------------------------------------------------------------------ fixtures

# A package.json fixture with the version and the versionCode the case needs.
make_package_json() {
  local path="$1" version="$2" version_code="$3"
  cat > "$path" <<JSON
{
  "name": "oneSpend",
  "version": "$version",
  "versionCode": $version_code
}
JSON
}

# A real signed jar: the preflight reads the certificate with keytool, so the
# fixture has to be signed the same way an .aab is.
keystore="$work_dir/keystore.jks"
key_password="preflight-test"
key_alias="preflight"

keytool -genkeypair \
  -alias "$key_alias" \
  -keyalg RSA -keysize 2048 \
  -validity 365 \
  -dname "CN=Preflight Test, O=oneSpend, C=MX" \
  -keystore "$keystore" \
  -storepass "$key_password" -keypass "$key_password" \
  -storetype JKS > /dev/null 2>&1 || {
  echo "FAIL fixtures: could not create the test keystore"
  exit 1
}

sign_jar() {
  local out="$1"
  local payload="$work_dir/payload.txt"
  echo "oneSpend" > "$payload"
  (cd "$work_dir" && jar cf "$out" payload.txt) > /dev/null 2>&1
  (cd "$work_dir" && jarsigner -keystore "$keystore" -storepass "$key_password" \
    -keypass "$key_password" "$out" "$key_alias") > /dev/null 2>&1
}

signed_jar="$work_dir/signed.aab"
sign_jar "$signed_jar"

if [ ! -s "$signed_jar" ]; then
  echo "FAIL fixtures: could not create the signed test bundle"
  exit 1
fi

# The fingerprints of the fixture certificate, read the same way the preflight
# reads them.
cert_output=$(keytool -printcert -jarfile "$signed_jar" 2>&1)
fixture_sha1=$(printf '%s\n' "$cert_output" | grep -m 1 'SHA1:' | sed 's/.*SHA1: *//' | tr -d ' :' | tr '[:lower:]' '[:upper:]')
fixture_sha256=$(printf '%s\n' "$cert_output" | grep -m 1 'SHA256:' | sed 's/.*SHA256: *//' | tr -d ' :' | tr '[:lower:]' '[:upper:]')

if [ -z "$fixture_sha1" ]; then
  echo "FAIL fixtures: could not read the certificate of the signed test bundle"
  exit 1
fi

# A second keystore, so the wrong-key case has a certificate that is real but
# different from the expected one.
other_keystore="$work_dir/other.jks"
other_password="preflight-other"
keytool -genkeypair \
  -alias "other" \
  -keyalg RSA -keysize 2048 \
  -validity 365 \
  -dname "CN=Other Key, O=oneSpend, C=MX" \
  -keystore "$other_keystore" \
  -storepass "$other_password" -keypass "$other_password" \
  -storetype JKS > /dev/null 2>&1

other_jar="$work_dir/other.aab"
echo "oneSpend" > "$work_dir/payload.txt"
(cd "$work_dir" && jar cf "$other_jar" payload.txt) > /dev/null 2>&1
(cd "$work_dir" && jarsigner -keystore "$other_keystore" -storepass "$other_password" \
  -keypass "$other_password" "$other_jar" "other") > /dev/null 2>&1


service_account='{"type":"service_account","client_email":"play@oneSpend.iam.gserviceaccount.com","private_key":"-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n"}'

# ------------------------------------------------------------------- cases

# run_case <name> <expected exit code> <expected message fragment> [env overrides...]
run_case() {
  local name="$1" expected_code="$2" expected_message="$3"
  shift 3

  local package_json="$work_dir/package-$name.json"
  make_package_json "$package_json" "0.83.0" "8300"

  local output
  output=$(env \
    PLAY_TAG="v0.83.0" \
    PLAY_PACKAGE_JSON="$package_json" \
    PLAY_MIN_VERSION_CODE="8200" \
    PLAY_AAB_PATH="$signed_jar" \
    PLAY_EXPECTED_CERT_SHA1="$fixture_sha1" \
    PLAY_EXPECTED_CERT_SHA256="$fixture_sha256" \
    PLAY_SERVICE_ACCOUNT_JSON="$service_account" \
    "$@" \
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

# The happy path: everything the upload needs is in place.
run_case "ok" 0 "play-publish-preflight: OK"

# A prerelease tag is not published to Play.
run_case "prerelease-tag" 1 "must be an exact vX.Y.Z tag" PLAY_TAG="v0.83.0-rc.1"

# Without a tag there is nothing to publish.
run_case "empty-tag" 1 "PLAY_TAG is empty" PLAY_TAG=""

# The tag and the package version have to be the same release.
run_case "tag-version-mismatch" 1 "does not match the package version" PLAY_TAG="v0.84.0"

# Play rejects a versionCode that is not greater than the published one.
run_case "version-code-not-greater" 1 "is not greater than the last published versionCode" \
  PLAY_MIN_VERSION_CODE="8300"

# The bundle has to exist before the upload is attempted.
run_case "missing-bundle" 1 "was not found" PLAY_AAB_PATH="$work_dir/does-not-exist.aab"

# An empty bundle is not a bundle.
: > "$work_dir/empty.aab"
run_case "empty-bundle" 1 "is empty" PLAY_AAB_PATH="$work_dir/empty.aab"

# A bundle signed with another key is refused before the upload.
run_case "wrong-key" 1 "is signed with" PLAY_AAB_PATH="$other_jar"

# Without an expected certificate there is nothing to check the bundle against.
run_case "no-expected-cert" 1 "PLAY_EXPECTED_CERT_SHA1 is empty" PLAY_EXPECTED_CERT_SHA1=""

# The credentials have to be present and parseable.
run_case "empty-credentials" 1 "service account JSON is empty" PLAY_SERVICE_ACCOUNT_JSON=""
run_case "invalid-credentials" 1 "is not valid JSON" PLAY_SERVICE_ACCOUNT_JSON="not json"
run_case "credentials-without-email" 1 "has no client_email" PLAY_SERVICE_ACCOUNT_JSON='{"private_key":"x"}'
run_case "credentials-without-key" 1 "has no private_key" PLAY_SERVICE_ACCOUNT_JSON='{"client_email":"a@b.c"}'

# The bundle has to be signed at all.
echo "not a bundle" > "$work_dir/unsigned.aab"
run_case "unsigned-bundle" 1 "is not a signed bundle" PLAY_AAB_PATH="$work_dir/unsigned.aab"

# The package.json is read from disk, so a missing one is a setup problem.
run_case "missing-package" 1 "was not found" PLAY_PACKAGE_JSON="$work_dir/nope.json"

# A package.json that is not valid JSON is a setup problem too.
echo "{not json" > "$work_dir/broken.json"
run_case "invalid-package" 1 "is not valid JSON" PLAY_PACKAGE_JSON="$work_dir/broken.json"

# A package.json without versionCode cannot be compared with the published one.
echo '{"name":"oneSpend","version":"0.83.0"}' > "$work_dir/no-version-code.json"
run_case "missing-version-code" 1 "has no versionCode" PLAY_PACKAGE_JSON="$work_dir/no-version-code.json"

# ------------------------------------------------------------ workflow wiring

# The workflow that calls the script must pass the credentials and the target:
# a typo in a variable name would only surface at upload time otherwise.
workflows_dir="$script_dir/../workflows"
workflow_file=""
for candidate in "$workflows_dir"/*.yml; do
  [ -f "$candidate" ] || continue
  if grep -q "play-publish-preflight.sh" "$candidate"; then
    workflow_file="$candidate"
    break
  fi
done
if [ -z "$workflow_file" ]; then
  echo "FAIL workflow-wiring: no workflow calls play-publish-preflight.sh"
  failed=$((failed + 1))
else
  missing=""
  for var in PLAY_TAG PLAY_AAB_PATH PLAY_EXPECTED_CERT_SHA1 PLAY_SERVICE_ACCOUNT_JSON PLAY_MIN_VERSION_CODE; do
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

if [ -n "$workflow_file" ]; then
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

  mapping_case "wiring-tag" "PLAY_TAG: \${{ github.ref_name }}"
  mapping_case "wiring-bundle" "PLAY_AAB_PATH:"
  mapping_case "wiring-cert" "PLAY_EXPECTED_CERT_SHA1:"
  mapping_case "wiring-credentials" "PLAY_SERVICE_ACCOUNT_JSON: \${{ secrets.PLAY_SERVICE_ACCOUNT_JSON }}"
  mapping_case "wiring-min-version" "PLAY_MIN_VERSION_CODE:"
fi

echo
echo "passed: $passed, failed: $failed"
[ "$failed" -eq 0 ] || exit 1
