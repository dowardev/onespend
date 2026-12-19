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
service_account_email="play@oneSpend.iam.gserviceaccount.com"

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
    PLAY_EXPECTED_CLIENT_EMAIL="$service_account_email" \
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
run_case "credentials-without-key" 1 "has no private_key" \
  PLAY_SERVICE_ACCOUNT_JSON='{"client_email":"a@b.c"}' PLAY_EXPECTED_CLIENT_EMAIL="a@b.c"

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

# A versionCode that is not an integer has to fail, not slip through the
# comparison: bash reports an error for a nonnumeric operand and returns a
# false status, so the check would be skipped and the preflight would approve
# a versionCode it never compared.
echo '{"name":"oneSpend","version":"0.83.0","versionCode":8200.5}' > "$work_dir/fractional-version-code.json"
run_case "fractional-version-code" 1 "versionCode" PLAY_PACKAGE_JSON="$work_dir/fractional-version-code.json"

echo '{"name":"oneSpend","version":"0.83.0","versionCode":"8300"}' > "$work_dir/string-version-code.json"
run_case "string-version-code" 1 "versionCode" PLAY_PACKAGE_JSON="$work_dir/string-version-code.json"

# --------------------------------------------------------- identidad
# La credencial tiene que pertenecer a la identidad documentada: un
# service account equivocado publicaria con una cuenta que nadie reviso.
run_case "identity-mismatch" 1 "but the expected one is" \
  PLAY_EXPECTED_CLIENT_EMAIL="someone-else@oneSpend.iam.gserviceaccount.com"

# Sin identidad esperada no hay con que comparar: el preflight no puede
# afirmar que la credencial sea la correcta.
run_case "missing-expected-identity" 1 "PLAY_EXPECTED_CLIENT_EMAIL is empty" \
  PLAY_EXPECTED_CLIENT_EMAIL=""

# ------------------------------------------------- ambient credentials
# Supply cae en Application Default Credentials cuando no recibe credenciales
# explicitas: si el runner las tiene, el upload podria salir con otra
# identidad. El preflight las rechaza.
run_case "ambient-credentials-env" 1 "would take over the upload" \
  GOOGLE_APPLICATION_CREDENTIALS="$work_dir/ambient.json"

mkdir -p "$work_dir/fake-home/.config/gcloud"
echo '{}' > "$work_dir/fake-home/.config/gcloud/application_default_credentials.json"
run_case "ambient-credentials-file" 1 "would take over the upload" \
  HOME="$work_dir/fake-home"

# El switch es 1 o 0, nada mas: un valor mal escrito tiene que dar un error
# de configuracion, no apagar la proteccion en silencio.
run_case "invalid-forbid-ambient-switch" 1 "PLAY_FORBID_AMBIENT_CREDENTIALS must be" \
  PLAY_FORBID_AMBIENT_CREDENTIALS="true"

# Un valor explicito 0 deja pasar la proteccion: es una decision, no un error.
run_case "forbid-ambient-switch-disabled" 0 "play-publish-preflight: OK" \
  PLAY_FORBID_AMBIENT_CREDENTIALS="0"

# ----------------------------------------------------------- python3
# python3 es un requisito duro, no una dependencia opcional: sin el, el
# preflight tiene que decirselo, no fallar con un error raro mas adelante.
#
# El PATH conserva bash y las coreutils habituales pero no python3, para que
# el script pueda correr y reportar el requisito que falta.
mkdir -p "$work_dir/no-python3"
for tool in bash grep sed tr head cat env; do
  tool_path=$(command -v "$tool") || continue
  ln -sf "$tool_path" "$work_dir/no-python3/$tool"
done
run_case "missing-python3" 1 "python3 is required" PATH="$work_dir/no-python3"

# ------------------------------------------------------------- scopes
# El scope 'credentials' valida solo la credencial: la parte de tag, version
# y bundle ya se valido en el preflight completo.
run_case "credentials-scope-ok" 0 "play-publish-preflight: OK" \
  PLAY_PREFLIGHT_SCOPE="credentials" PLAY_TAG=""

# Con una identidad que no coincide, el scope de credenciales tambien falla.
run_case "credentials-scope-identity-mismatch" 1 "but the expected one is" \
  PLAY_PREFLIGHT_SCOPE="credentials" \
  PLAY_EXPECTED_CLIENT_EMAIL="someone-else@oneSpend.iam.gserviceaccount.com"

# Un scope desconocido es un error de wiring, no algo que se ignore en
# silencio.
run_case "invalid-scope" 1 "PLAY_PREFLIGHT_SCOPE must be" \
  PLAY_PREFLIGHT_SCOPE="whatever"

# ------------------------------------------------------------ workflow wiring

# The workflow that calls the script must pass the credentials and the target:
# a typo in a variable name would only surface at upload time otherwise.
#
# The check is strict: it looks at the `android_play_publish` job block and
# requires every mandatory variable to be mapped there, with the exact value.
# A grep over the whole file would accept a name that only appears in
# another job or only in a comment, which is exactly the failure to avoid.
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
  job_block=$(awk '
    /^  android_play_publish:/ { in_job = 1 }
    in_job && /^  [a-zA-Z0-9_-]+:/ && !/^  android_play_publish:/ { in_job = 0 }
    in_job { print }
  ' "$workflow_file")

  if [ -z "$job_block" ]; then
    echo "FAIL workflow-wiring: the workflow has no android_play_publish job"
    failed=$((failed + 1))
  else
    missing=""
    for var in PLAY_TAG PLAY_AAB_PATH PLAY_EXPECTED_CERT_SHA1 PLAY_SERVICE_ACCOUNT_JSON \
      PLAY_EXPECTED_CLIENT_EMAIL PLAY_MIN_VERSION_CODE; do
      printf '%s' "$job_block" | grep -q "^ *\($var\):" || missing="$missing $var"
    done
    if [ -n "$missing" ]; then
      echo "FAIL workflow-wiring: the android_play_publish job does not map:$missing"
      failed=$((failed + 1))
    else
      echo "ok   workflow-wiring"
      passed=$((passed + 1))
    fi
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
  mapping_case "wiring-identity" "PLAY_EXPECTED_CLIENT_EMAIL: \${{ vars.PLAY_EXPECTED_CLIENT_EMAIL }}"
  mapping_case "wiring-min-version" "PLAY_MIN_VERSION_CODE:"

  # The signing material is materialized outside the worktree and deleted
  # before the upload: if it comes back into the tree, a later step could
  # carry it along (artifacts, caches, logs).
  mapping_case "wiring-keystore-outside-worktree" "\${{ runner.temp }}/onespend-upload.keystore"
  mapping_case "wiring-keystore-cleanup" "Remove the signing material"
  mapping_case "wiring-signing-deterministic" "Assert the signing inputs are deterministic"

  # The credential fastlane consumes is revalidated before the upload, with the
  # same environment variable the upload uses.
  mapping_case "wiring-credential-verify" "Verify the upload credential"
  mapping_case "wiring-supply-json-key-data" "SUPPLY_JSON_KEY_DATA: \${{ secrets.PLAY_SERVICE_ACCOUNT_JSON }}"

  # The preflight must not run with ambient Google credentials around: if
  # there were any, Supply would use them silently.
  if grep -q "GOOGLE_APPLICATION_CREDENTIALS" "$workflow_file"; then
    echo "FAIL wiring-no-ambient-credentials: the workflow mentions GOOGLE_APPLICATION_CREDENTIALS"
    failed=$((failed + 1))
  else
    echo "ok   wiring-no-ambient-credentials"
    passed=$((passed + 1))
  fi
fi

echo
echo "passed: $passed, failed: $failed"
[ "$failed" -eq 0 ] || exit 1
