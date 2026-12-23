#!/usr/bin/env bash
# Tests for .github/scripts/play-publish-preflight.sh.
#
# The preflight gates the Google Play upload, so the test builds a real signed
# jar (with a temporary keystore) that also carries a real AAB manifest
# (protobuf, as the bundle format does) and asserts that the script reports
# the right cause for each failure the Play upload can hit: a prerelease tag,
# a tag that does not match the package, a versionCode that is not greater
# than the last published one, a bundle whose manifest disagrees with the
# package, a missing bundle, a bundle signed with the wrong key, and missing
# or malformed credentials.
#
# Run it from the repository root:  bash .github/scripts/play-publish-preflight.test.sh

set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$script_dir/play-publish-preflight.sh"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

passed=0
failed=0

skip() {
  echo "skip $1"
}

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

# The manifest of a real AAB is a protobuf binary, not XML. The fixture
# builds the same structure the bundler produces: a root element with the
# attributes versionCode, versionName and package.
#
# The last argument lists the attributes the manifest carries, so a case can
# build a bundle that does not declare one of them.
make_manifest() {
  local path="$1" version_code="$2" version_name="$3"
  local attributes="${4:-versionCode versionName package}"
  local package_name="${5:-com.dowardev.onespend}"
  python3 - "$path" "$version_code" "$version_name" "$attributes" "$package_name" <<'PY'
import sys

path, version_code, version_name = sys.argv[1], sys.argv[2], sys.argv[3]
wanted = sys.argv[4].split()
package_name = sys.argv[5]
namespace = b"http://schemas.android.com/apk/res/android"


def varint(value):
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def bytes_field(number, payload):
    return varint((number << 3) | 2) + varint(len(payload)) + payload


def varint_field(number, value):
    return varint((number << 3) | 0) + varint(value)


def attribute(name, value):
    parts = [
        bytes_field(1, namespace),
        bytes_field(2, name.encode()),
        bytes_field(3, value.encode()),
    ]
    try:
        typed = int(value)
    except ValueError:
        typed = None
    if typed is not None:
        parts.append(bytes_field(6, bytes_field(7, varint_field(6, typed))))
    return b"".join(parts)


element = bytes_field(3, b"manifest")
if "versionCode" in wanted:
    element += bytes_field(4, attribute("versionCode", version_code))
if "versionName" in wanted:
    element += bytes_field(4, attribute("versionName", version_name))
if "package" in wanted:
    element += bytes_field(4, attribute("package", package_name))

with open(path, "wb") as handle:
    handle.write(bytes_field(1, element))
PY
  if [ ! -s "$path" ]; then
    echo "FAIL fixtures: could not build the AAB manifest fixture"
    exit 1
  fi
}

package_dir="$work_dir/pkg"
mkdir -p "$package_dir/base/manifest"
echo "oneSpend" > "$package_dir/payload.txt"

sign_dir() {
  local out="$1" source="$2"
  local entries=()
  [ -d "$source/base" ] && entries+=("base")
  entries+=("payload.txt")
  (cd "$source" && jar cf "$out" "${entries[@]}") > /dev/null 2>&1
  (cd "$source" && jarsigner -keystore "$keystore" -storepass "$key_password" \
    -keypass "$key_password" "$out" "$key_alias") > /dev/null 2>&1
}

# The fixture bundle: a signed jar that carries a real AAB manifest.
make_manifest "$package_dir/base/manifest/AndroidManifest.xml" "8300" "0.83.0"
signed_aab="$work_dir/signed.aab"
sign_dir "$signed_aab" "$package_dir"

# A signed bundle whose manifest declares another versionCode: the package
# says 8300, the bundle says 8200.
other_package_dir="$work_dir/pkg-other"
mkdir -p "$other_package_dir/base/manifest"
echo "oneSpend" > "$other_package_dir/payload.txt"
make_manifest "$other_package_dir/base/manifest/AndroidManifest.xml" "8200" "0.82.0"
other_version_aab="$work_dir/other-version.aab"
sign_dir "$other_version_aab" "$other_package_dir"

# A signed bundle without a manifest: not a bundle at all.
plain_package_dir="$work_dir/pkg-plain"
mkdir -p "$plain_package_dir"
echo "oneSpend" > "$plain_package_dir/payload.txt"
signed_jar="$work_dir/signed-plain.aab"
sign_dir "$signed_jar" "$plain_package_dir"

# The same bundle, with another shape of the manifest schema. aapt2 does not
# always write the attributes in field 4: with the attributes in field 3
# (and the name in 2 or in 1) the preflight still has to read the bundle,
# because a schema change cannot leave the uploaded artifact unverifiable.
#
# make_manifest_variant <path> <version_code> <version_name> \
#   <attributes field> <name field> <value field> \
#   <1 if field 1 is the namespace, 0 if it is the name>
make_manifest_variant() {
  local path="$1" version_code="$2" version_name="$3"
  local attribute_field="$4" name_field="$5" value_field="$6" namespace_first="$7"
  python3 - "$path" "$version_code" "$version_name" "$attribute_field" \
    "$name_field" "$value_field" "$namespace_first" <<'PY'
import sys

(path, version_code, version_name, attribute_field, name_field, value_field,
 namespace_first) = sys.argv[1:8]
attribute_field = int(attribute_field)
name_field = int(name_field)
value_field = int(value_field)
namespace_first = int(namespace_first)
package_name = "com.dowardev.onespend"
namespace = b"http://schemas.android.com/apk/res/android"


def varint(value):
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def bytes_field(number, payload):
    return varint((number << 3) | 2) + varint(len(payload)) + payload


def attribute(name, value):
    parts = []
    if namespace_first:
        parts.append(bytes_field(1, namespace))
    parts.append(bytes_field(name_field, name.encode()))
    parts.append(bytes_field(value_field, value.encode()))
    return b"".join(parts)


element = (
    bytes_field(attribute_field, attribute("versionCode", version_code))
    + bytes_field(attribute_field, attribute("versionName", version_name))
    + bytes_field(attribute_field, attribute("package", package_name))
)

with open(path, "wb") as handle:
    handle.write(bytes_field(1, element))
PY
  if [ ! -s "$path" ]; then
    echo "FAIL fixtures: could not build the variant AAB manifest fixture"
    exit 1
  fi
}

variant_package_dir="$work_dir/pkg-variant"
mkdir -p "$variant_package_dir/base/manifest"
echo "oneSpend" > "$variant_package_dir/payload.txt"
make_manifest_variant "$variant_package_dir/base/manifest/AndroidManifest.xml" \
  "8300" "0.83.0" 3 2 3 1
variant_aab="$work_dir/variant.aab"
sign_dir "$variant_aab" "$variant_package_dir"

proto_package_dir="$work_dir/pkg-proto"
mkdir -p "$proto_package_dir/base/manifest"
echo "oneSpend" > "$proto_package_dir/payload.txt"
make_manifest_variant "$proto_package_dir/base/manifest/AndroidManifest.xml" \
  "8300" "0.83.0" 3 1 2 0
proto_aab="$work_dir/proto.aab"
sign_dir "$proto_aab" "$proto_package_dir"

# A bundle whose manifest does not declare the package: the preflight cannot
# confirm that it is the app that is going to be published, and it cannot
# continue silently as if the field had matched.
no_package_dir="$work_dir/pkg-no-package"
mkdir -p "$no_package_dir/base/manifest"
echo "oneSpend" > "$no_package_dir/payload.txt"
make_manifest "$no_package_dir/base/manifest/AndroidManifest.xml" \
  "8300" "0.83.0" "versionCode versionName"
no_package_aab="$work_dir/no-package.aab"
sign_dir "$no_package_aab" "$no_package_dir"

# A bundle whose manifest does not declare the version.
no_version_dir="$work_dir/pkg-no-version"
mkdir -p "$no_version_dir/base/manifest"
echo "oneSpend" > "$no_version_dir/payload.txt"
make_manifest "$no_version_dir/base/manifest/AndroidManifest.xml" \
  "8300" "0.83.0" "versionCode package"
no_version_aab="$work_dir/no-version.aab"
sign_dir "$no_version_aab" "$no_version_dir"

# A bundle of another application.
other_app_dir="$work_dir/pkg-other-app"
mkdir -p "$other_app_dir/base/manifest"
echo "oneSpend" > "$other_app_dir/payload.txt"
make_manifest "$other_app_dir/base/manifest/AndroidManifest.xml" \
  "8300" "0.83.0" "versionCode versionName package" "com.dowardev.otra"
other_app_aab="$work_dir/other-app.aab"
sign_dir "$other_app_aab" "$other_app_dir"

if [ ! -s "$signed_aab" ]; then
  echo "FAIL fixtures: could not create the signed test bundle"
  exit 1
fi

# The fingerprints of the fixture certificate, read the same way the preflight
# reads them.
cert_output=$(keytool -printcert -jarfile "$signed_aab" 2>&1)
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

# The service account fixture carries a real RSA private key: the preflight
# validates that the key is usable, not only that the JSON parses.
service_account_email="play@oneSpend.iam.gserviceaccount.com"
if command -v openssl > /dev/null 2>&1; then
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 \
    -out "$work_dir/sa-key.pem" > /dev/null 2>&1
  service_account=$(python3 - "$work_dir/sa-key.pem" "$service_account_email" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    key = handle.read()

print(json.dumps({
    "type": "service_account",
    "client_email": sys.argv[2],
    "private_key": key,
}))
PY
)
else
  service_account='{"type":"service_account","client_email":"play@oneSpend.iam.gserviceaccount.com","private_key":"-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n"}'
fi

# A repository with release history, so the published versionCode can be
# deduced from the tags and not only from the manual variable.
history_repo="$work_dir/history"
mkdir -p "$history_repo/front"
make_package_json "$history_repo/front/package.json" "0.82.0" "8200"
git -C "$history_repo" init -q
git -C "$history_repo" -c user.email=preflight@example.com \
  -c user.name="Preflight Test" add -A
git -C "$history_repo" -c user.email=preflight@example.com \
  -c user.name="Preflight Test" commit -q -m "release 0.82.0"
git -C "$history_repo" tag v0.82.0

# A repository with a single tag: it serves to test the effect of each tag
# separately on the published floor.
make_history_repo() {
  local dir="$1" tag="$2" version="$3" code="$4"
  mkdir -p "$dir/front"
  make_package_json "$dir/front/package.json" "$version" "$code"
  git -C "$dir" init -q
  git -C "$dir" -c user.email=preflight@example.com \
    -c user.name="Preflight Test" add -A
  git -C "$dir" -c user.email=preflight@example.com \
    -c user.name="Preflight Test" commit -q -m "release $version"
  git -C "$dir" tag "$tag"
}

# A tag with a suffix that is not alpha, beta, rc nor dryrun is not a
# release: the workflow gate does not publish it, so its versionCode never
# reached Play and it cannot block a valid versionCode.
history_repo_unknown="$work_dir/history-unknown"
make_history_repo "$history_repo_unknown" "v0.82.0-unofficial.1" "0.82.0" "8400"

# A prerelease (alpha, beta, rc, dryrun) is a release for F-Droid, but it
# does not reach Google Play: its versionCode was never published to Play,
# so it cannot be the floor of what Play already has.
history_repo_rc="$work_dir/history-rc"
make_history_repo "$history_repo_rc" "v0.82.0-rc.1" "0.82.0" "8400"

# A package manifest whose versionCode is below the published one.
make_package_json "$work_dir/package-old-code.json" "0.83.0" "8200"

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
    PLAY_PACKAGE_NAME="com.dowardev.onespend" \
    PLAY_MIN_VERSION_CODE="8200" \
    PLAY_AAB_PATH="$signed_aab" \
    PLAY_EXPECTED_CERT_SHA1="$fixture_sha1" \
    PLAY_EXPECTED_CERT_SHA256="$fixture_sha256" \
    PLAY_SERVICE_ACCOUNT_JSON="$service_account" \
    PLAY_EXPECTED_CLIENT_EMAIL="$service_account_email" \
    PLAY_VERIFY_WITH_PLAY="off" \
    "$@" \
    bash "$script" 2>&1)
  local code=$?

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

# ------------------------------------------- the bundle has to match
# The versionCode that gets uploaded is the one of the bundle. If the AAB
# manifest and the package.json do not match, a different version from the
# reviewed one gets uploaded.
run_case "bundle-version-code-mismatch" 1 "the built bundle declares versionCode 8200" \
  PLAY_AAB_PATH="$other_version_aab"

# A bundle without a manifest is not a bundle: it cannot be tied to the
# version.
run_case "bundle-without-manifest" 1 "has no readable manifest" PLAY_AAB_PATH="$signed_jar"

# A bundle whose manifest does not declare the package cannot be tied to the
# app that is going to be published: the check has to fail, not continue
# silently as if the field had matched.
run_case "bundle-without-package" 1 "does not declare a package" \
  PLAY_AAB_PATH="$no_package_aab"

# The same with the version: a field that cannot be read is not a field that
# matches.
run_case "bundle-without-version-name" 1 "does not declare a version name" \
  PLAY_AAB_PATH="$no_version_aab"

# And a bundle of another application.
run_case "bundle-of-another-app" 1 "but the expected package is" \
  PLAY_AAB_PATH="$other_app_aab"

# The manifest of a bundle can come with another aapt2 layout: the
# attributes in field 3 instead of 4. The preflight has to read the bundle
# anyway, because a schema change cannot leave the uploaded artifact
# unverified.
run_case "manifest-layout-attributes-in-field-3" 0 "play-publish-preflight: OK" \
  PLAY_AAB_PATH="$variant_aab"

# And with the attribute name in field 1 (the Resources.proto layout).
run_case "manifest-layout-resources-proto" 0 "play-publish-preflight: OK" \
  PLAY_AAB_PATH="$proto_aab"

# ------------------------------------ published floor deduced from history
# The manual variable is not the only source of the floor: if it went stale,
# the release history of the repository still says what the last published
# versionCode was, and a repeated versionCode does not pass.
run_case "published-floor-from-history" 1 "is not greater than the last published versionCode 8200" \
  PLAY_PACKAGE_JSON="$work_dir/package-old-code.json" \
  PLAY_MIN_VERSION_CODE="8000" \
  PLAY_REPO_ROOT="$history_repo" \
  PLAY_PACKAGE_JSON_REL="front/package.json"

# With the history available, a new versionCode does pass even if the manual
# variable is stale.
run_case "published-floor-from-history-ok" 0 "play-publish-preflight: OK" \
  PLAY_MIN_VERSION_CODE="8000" \
  PLAY_REPO_ROOT="$history_repo" \
  PLAY_PACKAGE_JSON_REL="front/package.json"

# Without history (a checkout without tags, or a directory that is not a
# repository) the preflight keeps working with the manual variable.
run_case "published-floor-without-history" 0 "play-publish-preflight: OK" \
  PLAY_REPO_ROOT="$work_dir/not-a-repository"

# A tag that is not a release does not count towards the floor: if it did, a
# valid versionCode would be blocked by something that was never published.
run_case "published-floor-ignores-unknown-prerelease" 0 "play-publish-preflight: OK" \
  PLAY_MIN_VERSION_CODE="8000" \
  PLAY_REPO_ROOT="$history_repo_unknown" \
  PLAY_PACKAGE_JSON_REL="front/package.json"

# A prerelease does not count towards the published floor: the prereleases
# go to F-Droid and never to Google Play, so a valid versionCode cannot be
# blocked by a release that Play never saw.
run_case "published-floor-ignores-prerelease" 0 "play-publish-preflight: OK" \
  PLAY_MIN_VERSION_CODE="8000" \
  PLAY_REPO_ROOT="$history_repo_rc" \
  PLAY_PACKAGE_JSON_REL="front/package.json"

# ------------------------------------------- canonical shape of the minimum
# The floor is compared in bash, and bash reads a number with leading zeros
# as octal: a value like 08300 is not a valid number in that base, the
# comparison returns an error and a false status, and the floor would be
# compared against nothing. A non canonical value has to be rejected, not
# accepted.
run_case "play-min-version-code-with-leading-zeros" 1 "must be a decimal number without leading zeros" \
  PLAY_MIN_VERSION_CODE="08300"

# --------------------------------------------------------- identity
# The credential has to belong to the documented identity: a wrong service
# account would publish with an account nobody reviewed.
run_case "identity-mismatch" 1 "but the expected one is" \
  PLAY_EXPECTED_CLIENT_EMAIL="someone-else@oneSpend.iam.gserviceaccount.com"

# Without an expected identity there is nothing to compare against: the
# preflight cannot claim the credential is the right one.
run_case "missing-expected-identity" 1 "PLAY_EXPECTED_CLIENT_EMAIL is empty" \
  PLAY_EXPECTED_CLIENT_EMAIL=""

# ------------------------------------------ usable private key
# With a truncated private key the upload fails while signing the JWT, inside
# the API, with an error that does not say what the problem was.
if command -v openssl > /dev/null 2>&1; then
  run_case "unusable-private-key" 1 "not a usable private key" \
    PLAY_SERVICE_ACCOUNT_JSON='{"type":"service_account","client_email":"play@oneSpend.iam.gserviceaccount.com","private_key":"-----BEGIN PRIVATE KEY-----\nnot-a-key\n-----END PRIVATE KEY-----\n"}'
else
  skip "unusable-private-key (openssl is not available)"
fi

# ------------------------------------------------- ambient credentials
# Supply uses the explicit credential (SUPPLY_JSON_KEY_DATA) and that one
# takes precedence over Application Default Credentials. Without an explicit
# policy the preflight fails closed: the ambient credential is reported as
# an error, not as a warning.
run_case "ambient-credentials-env" 1 "would take over the upload" \
  GOOGLE_APPLICATION_CREDENTIALS="$work_dir/ambient.json"

# The warn mode is still available for whoever asks for it explicitly: there
# the ambient credential is reported but does not block the upload.
run_case "ambient-credentials-warn" 0 "ambient Google credentials are present" \
  PLAY_AMBIENT_CREDENTIALS="warn" \
  GOOGLE_APPLICATION_CREDENTIALS="$work_dir/ambient.json"

# The keytool of the environment can be a version manager shim, and a shim
# needs its own HOME to find the JDK it wraps: the case that changes HOME
# (an ambient credential in ~/.config/gcloud) needs the real binary.
keytool_bin=""
for candidate in /home/dowardev/.local/share/mise/installs/java/latest/bin/keytool \
  "${HOME:-}/.local/share/mise/installs/java/latest/bin/keytool"; do
  if [ -x "$candidate" ]; then
    keytool_bin="$candidate"
    break
  fi
done
[ -n "$keytool_bin" ] || keytool_bin="$(command -v keytool || true)"

mkdir -p "$work_dir/fake-home/.config/gcloud"
echo '{}' > "$work_dir/fake-home/.config/gcloud/application_default_credentials.json"
run_case "ambient-credentials-default-strict" 1 "would take over the upload" \
  HOME="$work_dir/fake-home" PLAY_KEYTOOL="$keytool_bin"

# In strict mode they do block: it is a decision, not an error.
run_case "ambient-credentials-strict" 1 "would take over the upload" \
  PLAY_AMBIENT_CREDENTIALS="strict" \
  GOOGLE_APPLICATION_CREDENTIALS="$work_dir/ambient.json"

# The legacy option still rules when the new one was not requested
# explicitly: a '1' blocks and a '0' lets it through with a warning.
run_case "ambient-credentials-legacy-forbid" 1 "would take over the upload" \
  PLAY_FORBID_AMBIENT_CREDENTIALS="1" \
  GOOGLE_APPLICATION_CREDENTIALS="$work_dir/ambient.json"

run_case "ambient-credentials-legacy-allow" 0 "ambient Google credentials are present" \
  PLAY_FORBID_AMBIENT_CREDENTIALS="0" \
  GOOGLE_APPLICATION_CREDENTIALS="$work_dir/ambient.json"

run_case "ambient-credentials-legacy-invalid" 1 "PLAY_FORBID_AMBIENT_CREDENTIALS must be" \
  PLAY_FORBID_AMBIENT_CREDENTIALS="true"

# The explicit new policy wins over the legacy one, whatever the legacy one
# says: the legacy option only applies when the new policy was not requested.
run_case "ambient-credentials-new-wins-over-legacy-forbid" 0 "ambient Google credentials are present" \
  PLAY_AMBIENT_CREDENTIALS="warn" \
  PLAY_FORBID_AMBIENT_CREDENTIALS="1" \
  GOOGLE_APPLICATION_CREDENTIALS="$work_dir/ambient.json"

# The same when the legacy value is not even a valid one: the explicit policy
# makes the legacy option irrelevant, so it cannot fail the preflight.
run_case "ambient-credentials-new-wins-over-invalid-legacy" 0 "play-publish-preflight: OK" \
  PLAY_AMBIENT_CREDENTIALS="off" \
  PLAY_FORBID_AMBIENT_CREDENTIALS="true" \
  GOOGLE_APPLICATION_CREDENTIALS="$work_dir/ambient.json"

# Off means they are not checked.
run_case "ambient-credentials-off" 0 "play-publish-preflight: OK" \
  PLAY_AMBIENT_CREDENTIALS="off" \
  GOOGLE_APPLICATION_CREDENTIALS="$work_dir/ambient.json"

# The policy is one of three: a misspelled value has to give a configuration
# error, not leave the protection in a state nobody asked for.
run_case "invalid-ambient-policy" 1 "PLAY_AMBIENT_CREDENTIALS must be" \
  PLAY_AMBIENT_CREDENTIALS="true"

# The same for the verification against the Play API.
run_case "invalid-play-verification-policy" 1 "PLAY_VERIFY_WITH_PLAY must be" \
  PLAY_VERIFY_WITH_PLAY="maybe"

# ---------------------------------------- verification against the Play API
# A local server that imitates the two Google endpoints: the one that trades
# a JWT for a token and the one that returns the tracks of the app. It makes
# it possible to test the probe without network and without real
# credentials.
fake_play="$work_dir/fake_play.py"
cat > "$fake_play" <<'PY'
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

MODE = sys.argv[1]
PORT_FILE = sys.argv[2]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def reply_html(self, code, payload):
        body = payload.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        self.rfile.read(length)
        path = self.path.split("?")[0]
        if path.endswith("/token"):
            if MODE == "invalid-grant":
                self.reply(400, {"error": "invalid_grant"})
                return
            self.reply(200, {"access_token": "fake-access-token", "expires_in": 3600})
            return
        # POST applications/{pkg}/edits opens the edit the tracks are read
        # from. If the service account does not see the app, the failure is
        # here.
        if path.endswith("/edits"):
            if MODE == "forbidden":
                self.reply(403, {"error": {"message": "the caller does not have permission"}})
                return
            if MODE == "not-found":
                self.reply(404, {"error": {"message": "the application was not found"}})
                return
            self.reply(200, {"id": "fake-edit-id", "expiryTimeSeconds": "1797735634"})
            return
        self.reply(404, {"error": {"message": "unknown route"}})

    def do_DELETE(self):
        self.send_response(204)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        path = self.path.split("?")[0]
        if MODE == "forbidden":
            self.reply(403, {"error": {"message": "the caller does not have permission"}})
            return
        if MODE == "not-found":
            self.reply(404, {"error": {"message": "the application was not found"}})
            return
        # The v3 API has no GET applications/{pkg}/tracks: that route answers
        # 404 with an HTML page, not JSON. If the probe used it, the preflight
        # would conclude that the service account does not see the app when
        # in reality it does.
        if path.endswith("/tracks") and "/edits/" not in path:
            self.reply_html(404, "<html><body>Error 404 (Not Found)</body></html>")
            return
        codes = "8300" if MODE == "published-8300" else "8200"
        if MODE == "published-8400":
            # A later release went out while the candidate was never
            # published: the live versionCode is higher, but the candidate
            # is NOT among the versionCodes that Play is serving.
            self.reply(200, {"tracks": [
                {"track": "internal", "releases": [{"status": "completed", "versionCodes": ["8100"]}]},
                {"track": "beta", "releases": [{"status": "completed", "versionCodes": ["8400"]}]},
            ]})
            return
        if MODE == "published-both":
            # Two published releases: the older one is still served, so its
            # versionCode is published too.
            self.reply(200, {"tracks": [
                {"track": "internal", "releases": [{"status": "completed", "versionCodes": ["8100"]}]},
                {"track": "beta", "releases": [
                    {"status": "completed", "versionCodes": ["8200"]},
                    {"status": "completed", "versionCodes": ["8300"]},
                ]},
            ]})
            return
        if MODE in ("draft-8400", "halted-8400", "draft-8000"):
            # A release Play is not serving to users: in draft it was not
            # served yet, in halted it is not served anymore. Their
            # versionCodes are not a published floor, but Play already
            # received them and does not reuse a versionCode.
            status = "halted" if MODE == "halted-8400" else "draft"
            reserved = "8000" if MODE == "draft-8000" else "8400"
            self.reply(200, {"tracks": [
                {"track": "internal", "releases": [{"status": "completed", "versionCodes": ["8100"]}]},
                {"track": "beta", "releases": [
                    {"status": "completed", "versionCodes": ["8200"]},
                    {"status": status, "versionCodes": [reserved]},
                ]},
            ]})
            return
        self.reply(200, {"tracks": [
            {"track": "internal", "releases": [{"status": "completed", "versionCodes": ["8100"]}]},
            {"track": "beta", "releases": [{"status": "completed", "versionCodes": [codes]}]},
        ]})


server = HTTPServer(("127.0.0.1", 0), Handler)
with open(PORT_FILE, "w", encoding="utf-8") as handle:
    handle.write(str(server.server_port))
server.serve_forever()
PY

fake_pid=""
fake_base=""

start_fake_play() {
  local mode="$1"
  local port_file="$work_dir/fake-port-$mode"
  rm -f "$port_file"
  python3 "$fake_play" "$mode" "$port_file" > /dev/null 2>&1 &
  fake_pid=$!
  local waited=0
  while [ ! -s "$port_file" ] && [ "$waited" -lt 200 ]; do
    sleep 0.05
    waited=$((waited + 1))
  done
  [ -s "$port_file" ] || return 1
  fake_base="http://127.0.0.1:$(cat "$port_file")"
  return 0
}

stop_fake_play() {
  if [ -n "$fake_pid" ]; then
    kill "$fake_pid" > /dev/null 2>&1
    fake_pid=""
  fi
}

if command -v openssl > /dev/null 2>&1 && start_fake_play ok; then
  # The probe authenticates and the preflight takes the real state of the
  # publication as the floor: the versionCode 8200 is live in Play, so a
  # package with 8300 gets published, but with the manual variable at 8200
  # it would not be enough.
  run_case "play-state-ok" 0 "live versionCode 8200" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications" \
    PLAY_MIN_VERSION_CODE="8000"

  # Play does not reuse a versionCode it already received: when the release
  # of this tag is already published, the upload is skipped instead of
  # failing the deployment of the rest of the monorepo.
  stop_fake_play
  start_fake_play published-8300
  run_case "play-state-already-published-is-skipped" 0 "already published in Google Play" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications" \
    PLAY_MIN_VERSION_CODE="8000"

  # The workflow reads this marker to skip the upload: without it the job
  # would try to upload a versionCode that Play already has.
  marker_package="$work_dir/package-skip-marker.json"
  make_package_json "$marker_package" "0.83.0" "8300"
  marker_output=$(env \
    PLAY_TAG="v0.83.0" \
    PLAY_PACKAGE_JSON="$marker_package" \
    PLAY_PACKAGE_NAME="com.dowardev.onespend" \
    PLAY_MIN_VERSION_CODE="8000" \
    PLAY_AAB_PATH="$signed_aab" \
    PLAY_EXPECTED_CERT_SHA1="$fixture_sha1" \
    PLAY_EXPECTED_CERT_SHA256="$fixture_sha256" \
    PLAY_SERVICE_ACCOUNT_JSON="$service_account" \
    PLAY_EXPECTED_CLIENT_EMAIL="$service_account_email" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications" \
    bash "$script" 2>&1) && marker_code=0 || marker_code=$?
  if [ "$marker_code" -ne 0 ]; then
    echo "FAIL play-state-skip-marker: the preflight failed instead of skipping"
    echo "     output: $marker_output"
    failed=$((failed + 1))
  elif ! grep -qF "PLAY_UPLOAD_STATUS=already_published" <<<"$marker_output"; then
    echo "FAIL play-state-skip-marker: the preflight did not report the skip marker"
    echo "     output: $marker_output"
    failed=$((failed + 1))
  else
    echo "ok   play-state-skip-marker"
    passed=$((passed + 1))
  fi

  # A build that is older than what Play already published is skipped too,
  # but only when its own versionCode was published: Play does not reuse
  # one, and the release of that build exists.
  stop_fake_play
  start_fake_play published-both
  run_case "play-state-older-published-build-is-skipped" 0 "already published in Google Play" \
    PLAY_PACKAGE_JSON="$work_dir/package-old-code.json" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications" \
    PLAY_MIN_VERSION_CODE="8000"

  # A build that is older than what Play already published but was NEVER
  # published is not published: the upload cannot be skipped, and the
  # preflight has to say why instead of approving a missing release.
  stop_fake_play
  start_fake_play published-8300
  run_case "play-state-older-build-is-not-published" 1 "is not greater than the last published versionCode" \
    PLAY_PACKAGE_JSON="$work_dir/package-old-code.json" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications" \
    PLAY_MIN_VERSION_CODE="8000"

  # A later release that is live does not make the candidate published:
  # skipping the upload here would turn a missing release into a green
  # deployment.
  stop_fake_play
  start_fake_play published-8400
  run_case "play-state-later-release-does-not-hide-a-missing-release" 1 "is not greater than the last published versionCode" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications" \
    PLAY_MIN_VERSION_CODE="8000"

  # A release Play is not serving to users is not a published floor: its
  # versionCode does not show up as the live versionCode of Play.
  stop_fake_play
  start_fake_play draft-8000
  run_case "play-state-draft-is-not-live" 0 "live versionCode 8200" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications" \
    PLAY_MIN_VERSION_CODE="8000"

  # A versionCode Play already received in a draft release cannot be used
  # again, but the reason is not that it is published: the message has to
  # say so, because the published floor and the reserved one are different
  # things.
  stop_fake_play
  start_fake_play draft-8400
  run_case "play-state-draft-version-code-is-reserved" 1 "that Google Play already reserved in a release that is not published to users" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications" \
    PLAY_MIN_VERSION_CODE="8000"

  # A halted release is not served to users either: its versionCode is not a
  # published floor either.
  stop_fake_play
  start_fake_play halted-8400
  run_case "play-state-halted-version-code-is-reserved" 1 "that Google Play already reserved in a release that is not published to users" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications" \
    PLAY_MIN_VERSION_CODE="8000"

  # The credential has to authenticate: a disabled account or a key that no
  # longer belongs to that account fails in the preflight, not in the Play
  # API.
  stop_fake_play
  start_fake_play invalid-grant
  run_case "play-auth-rejected" 1 "could not be verified against Google Play" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications"

  # Authenticating is not enough: the account has to have permission on the
  # app.
  stop_fake_play
  start_fake_play forbidden
  run_case "play-access-denied" 1 "could not be verified against Google Play" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications"

  # An app the account does not see is a configuration error, not a
  # permission that can be requested later.
  stop_fake_play
  start_fake_play not-found
  run_case "play-app-not-found" 1 "could not be verified against Google Play" \
    PLAY_VERIFY_WITH_PLAY="required" \
    PLAY_TOKEN_URL="$fake_base/token" \
    PLAY_PLAY_API_URL="$fake_base/androidpublisher/v3/applications"

  stop_fake_play
else
  skip "play-state-* (openssl is not available or the fake server did not start)"
fi

# ----------------------------------------------------------- python3
# python3 is a hard requirement, not an optional dependency: without it the
# preflight has to say so, not fail with a weird error later on.
#
# The PATH keeps bash and the usual coreutils but not python3, so that the
# script can run and report the missing requirement.
mkdir -p "$work_dir/no-python3"
for tool in bash grep sed tr head cat env; do
  tool_path=$(command -v "$tool") || continue
  ln -sf "$tool_path" "$work_dir/no-python3/$tool"
done
run_case "missing-python3" 1 "python3 is required" PATH="$work_dir/no-python3"

# -------------------------------------------------------- annotations
# In CI the failure has to surface as a run annotation, not only as a step
# log: an error that only exists in the log is easy to miss.
run_case "github-annotation" 1 "::error::" GITHUB_ACTIONS="true" PLAY_TAG="v0.83.0-rc.1"

# ------------------------------------------------------------- scopes
# The 'credentials' scope validates only the credential: the tag, version
# and bundle part was already validated in the full preflight.
run_case "credentials-scope-ok" 0 "play-publish-preflight: OK" \
  PLAY_PREFLIGHT_SCOPE="credentials" PLAY_TAG=""

# With a mismatching identity the credentials scope fails too.
run_case "credentials-scope-identity-mismatch" 1 "but the expected one is" \
  PLAY_PREFLIGHT_SCOPE="credentials" \
  PLAY_EXPECTED_CLIENT_EMAIL="someone-else@oneSpend.iam.gserviceaccount.com"

# An unknown scope is a wiring error, not something to ignore silently.
run_case "invalid-scope" 1 "PLAY_PREFLIGHT_SCOPE must be" \
  PLAY_PREFLIGHT_SCOPE="whatever"

# The 'bundle' scope validates the artifact and not the credential: it
# exists to exercise the release path (native build, signing, preflight) on
# every pull request, without a release tag and without a Play credential in
# the repository.
run_case "bundle-scope-ok" 0 "play-publish-preflight: OK" \
  PLAY_PREFLIGHT_SCOPE="bundle" \
  PLAY_SERVICE_ACCOUNT_JSON="" \
  PLAY_EXPECTED_CLIENT_EMAIL="" \
  PLAY_VERIFY_WITH_PLAY="off"

# The 'bundle' scope still validates the bundle: without the expected
# signature the artifact is rejected anyway.
run_case "bundle-scope-checks-the-signature" 1 "is signed with" \
  PLAY_PREFLIGHT_SCOPE="bundle" \
  PLAY_SERVICE_ACCOUNT_JSON="" \
  PLAY_EXPECTED_CLIENT_EMAIL="" \
  PLAY_EXPECTED_CERT_SHA1="AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99"

# The 'bundle' scope does not authenticate against the Play API: the
# credential is not there, and this scope does not need it.
run_case "bundle-scope-rejects-the-play-api" 1 "does not authenticate against the Play API" \
  PLAY_PREFLIGHT_SCOPE="bundle" \
  PLAY_SERVICE_ACCOUNT_JSON="" \
  PLAY_EXPECTED_CLIENT_EMAIL="" \
  PLAY_VERIFY_WITH_PLAY="required"

# The 'key' scope validates the signing key of the upload and nothing
# else: it reads the certificate of an alias of a keystore and compares it
# with the certificate Play expects. It needs no credential and contacts
# nothing.
run_case "key-scope-ok" 0 "play-publish-preflight: OK" \
  PLAY_PREFLIGHT_SCOPE="key" \
  PLAY_KEYSTORE_PATH="$keystore" \
  PLAY_KEYSTORE_PASSWORD="$key_password" \
  PLAY_KEY_ALIAS="$key_alias" \
  PLAY_SERVICE_ACCOUNT_JSON="" \
  PLAY_EXPECTED_CLIENT_EMAIL="" \
  PLAY_VERIFY_WITH_PLAY="off"

# The key that signs the release has to be the one Play registered: Play
# rejects any artifact signed with another key.
run_case "key-scope-wrong-key" 1 "but the expected upload key is" \
  PLAY_PREFLIGHT_SCOPE="key" \
  PLAY_KEYSTORE_PATH="$keystore" \
  PLAY_KEYSTORE_PASSWORD="$key_password" \
  PLAY_KEY_ALIAS="$key_alias" \
  PLAY_EXPECTED_CERT_SHA1="AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99"

# The SHA-256 of the certificate is checked too, when it is given.
run_case "key-scope-wrong-sha256" 1 "the expected certificate is" \
  PLAY_PREFLIGHT_SCOPE="key" \
  PLAY_KEYSTORE_PATH="$keystore" \
  PLAY_KEYSTORE_PASSWORD="$key_password" \
  PLAY_KEY_ALIAS="$key_alias" \
  PLAY_EXPECTED_CERT_SHA256="AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99"

# A keystore that is not there cannot be checked.
run_case "key-scope-missing-keystore" 1 "was not found" \
  PLAY_PREFLIGHT_SCOPE="key" \
  PLAY_KEYSTORE_PATH="$work_dir/does-not-exist.jks" \
  PLAY_KEYSTORE_PASSWORD="$key_password" \
  PLAY_KEY_ALIAS="$key_alias"

# Without the path there is nothing to open.
run_case "key-scope-missing-keystore-path" 1 "PLAY_KEYSTORE_PATH is empty" \
  PLAY_PREFLIGHT_SCOPE="key" \
  PLAY_KEYSTORE_PATH="" \
  PLAY_KEYSTORE_PASSWORD="$key_password" \
  PLAY_KEY_ALIAS="$key_alias"

# Without the password the keystore cannot be opened.
run_case "key-scope-missing-password" 1 "PLAY_KEYSTORE_PASSWORD is empty" \
  PLAY_PREFLIGHT_SCOPE="key" \
  PLAY_KEYSTORE_PATH="$keystore" \
  PLAY_KEYSTORE_PASSWORD="" \
  PLAY_KEY_ALIAS="$key_alias"

# Without an alias there is no certificate to read.
run_case "key-scope-missing-alias" 1 "PLAY_KEY_ALIAS is empty" \
  PLAY_PREFLIGHT_SCOPE="key" \
  PLAY_KEYSTORE_PATH="$keystore" \
  PLAY_KEYSTORE_PASSWORD="$key_password" \
  PLAY_KEY_ALIAS=""

# An alias that does not exist in the keystore is not a certificate.
run_case "key-scope-unknown-alias" 1 "could not be read" \
  PLAY_PREFLIGHT_SCOPE="key" \
  PLAY_KEYSTORE_PATH="$keystore" \
  PLAY_KEYSTORE_PASSWORD="$key_password" \
  PLAY_KEY_ALIAS="does-not-exist"

# Without the expected certificate there is nothing to check the key
# against.
run_case "key-scope-missing-expected-cert" 1 "PLAY_EXPECTED_CERT_SHA1 is empty" \
  PLAY_PREFLIGHT_SCOPE="key" \
  PLAY_KEYSTORE_PATH="$keystore" \
  PLAY_KEYSTORE_PASSWORD="$key_password" \
  PLAY_KEY_ALIAS="$key_alias" \
  PLAY_EXPECTED_CERT_SHA1=""

# The 'key' scope does not authenticate against the Play API: the
# credential is not there, and a keystore does not need it.
run_case "key-scope-rejects-the-play-api" 1 "does not authenticate against the Play API" \
  PLAY_PREFLIGHT_SCOPE="key" \
  PLAY_KEYSTORE_PATH="$keystore" \
  PLAY_KEYSTORE_PASSWORD="$key_password" \
  PLAY_KEY_ALIAS="$key_alias" \
  PLAY_SERVICE_ACCOUNT_JSON="" \
  PLAY_EXPECTED_CLIENT_EMAIL="" \
  PLAY_VERIFY_WITH_PLAY="required"

# The 'bundle' scope does not print an account identity: it read none.
bundle_package="$work_dir/package-bundle-without-identity.json"
make_package_json "$bundle_package" "0.83.0" "8300"
bundle_output=$(env \
  PLAY_TAG="v0.83.0" \
  PLAY_PACKAGE_JSON="$bundle_package" \
  PLAY_PACKAGE_NAME="com.dowardev.onespend" \
  PLAY_MIN_VERSION_CODE="8200" \
  PLAY_AAB_PATH="$signed_aab" \
  PLAY_EXPECTED_CERT_SHA1="$fixture_sha1" \
  PLAY_EXPECTED_CERT_SHA256="$fixture_sha256" \
  PLAY_SERVICE_ACCOUNT_JSON="" \
  PLAY_EXPECTED_CLIENT_EMAIL="" \
  PLAY_VERIFY_WITH_PLAY="off" \
  PLAY_PREFLIGHT_SCOPE="bundle" \
  bash "$script" 2>&1)
if grep -q "service account" <<<"$bundle_output"; then
  echo "FAIL bundle-scope-without-identity: the bundle scope reported a service account"
  echo "     output: $bundle_output"
  failed=$((failed + 1))
else
  echo "ok   bundle-scope-without-identity"
  passed=$((passed + 1))
fi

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

job_block() {
  awk -v job="$1" '
    $0 ~ "^  " job ":" { in_job = 1 }
    in_job && /^  [a-zA-Z0-9_-]+:/ && $0 !~ "^  " job ":" { in_job = 0 }
    in_job { print }
  ' "$workflow_file"
}

# The block of a step: from its "- name:" to the next "- name:", inside the
# job that contains it: a step repeated in another job does not count.
step_block() {
  local job="$1" step="$2"
  job_block "$job" | awk -v step="$step" '
    $0 ~ "^      - name: " step "$" { in_step = 1 }
    in_step && /^      - name: / && $0 !~ "^      - name: " step "$" { in_step = 0 }
    in_step { print }
  '
}

if [ -z "$workflow_file" ]; then
  echo "FAIL workflow-wiring: no workflow calls play-publish-preflight.sh"
  failed=$((failed + 1))
else
  publish_block="$(job_block android_play_publish)"

  if [ -z "$publish_block" ]; then
    echo "FAIL workflow-wiring: the workflow has no android_play_publish job"
    failed=$((failed + 1))
  else
    missing=""
    for var in PLAY_TAG PLAY_AAB_PATH PLAY_EXPECTED_CERT_SHA1 PLAY_SERVICE_ACCOUNT_JSON \
      PLAY_EXPECTED_CLIENT_EMAIL PLAY_MIN_VERSION_CODE; do
      grep -q "^ *\($var\):" <<<"$publish_block" || missing="$missing $var"
    done
    if [ -n "$missing" ]; then
      echo "FAIL workflow-wiring: the android_play_publish job does not map:$missing"
      failed=$((failed + 1))
    else
      echo "ok   workflow-wiring"
      passed=$((passed + 1))
    fi
  fi

  # Every mapping is looked up inside the job block: a name that only appears
  # in another job is not a wiring of this one.
  mapping_case() {
    local name="$1" expected="$2"
    if ! grep -qF -- "$expected" <<<"$publish_block"; then
      echo "FAIL $name: the android_play_publish job does not map $expected"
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

  # The upload is skipped when the preflight reports that the release of
  # this tag is already published in Google Play: the marker of the
  # preflight is what conditions the upload step.
  mapping_case "wiring-skip-marker" "PLAY_UPLOAD_STATUS"
  mapping_case "wiring-skip-upload" "steps.publish_preflight.outputs.play_upload_status != 'already_published'"

  # The job that builds and validates the bundle on every pull request uses
  # the 'bundle' scope and turns the API verification off: the credential is
  # not tested there, it is tested in the 'credentials' scope.
  bundle_block="$(job_block android_play_bundle)"
  if [ -z "$bundle_block" ]; then
    echo "FAIL wiring-bundle-job: the workflow has no android_play_bundle job"
    failed=$((failed + 1))
  else
    bundle_mapping_case() {
      local name="$1" expected="$2"
      if ! grep -qF -- "$expected" <<<"$bundle_block"; then
        echo "FAIL $name: the android_play_bundle job does not map $expected"
        failed=$((failed + 1))
        return
      fi
      echo "ok   $name"
      passed=$((passed + 1))
    }

    bundle_mapping_case "wiring-bundle-scope" "PLAY_PREFLIGHT_SCOPE: bundle"
    bundle_mapping_case "wiring-bundle-no-play-api" "PLAY_VERIFY_WITH_PLAY: off"
    bundle_mapping_case "wiring-bundle-cert" "PLAY_EXPECTED_CERT_SHA1:"
    bundle_mapping_case "wiring-bundle-builds" "bundleRelease"
    bundle_mapping_case "wiring-bundle-signs" "CI_KEYSTORE_BASE64"
    bundle_mapping_case "wiring-bundle-cert-ci" "PLAY_EXPECTED_CERT_SHA1: \${{ vars.PLAY_CI_KEY_SHA1 }}"

    # The GitHub release with the signed APK is the source of the binary
    # that F-Droid downloads, so it signs with the upload key of the
    # 'production' environment and it does not ask for that approval in
    # vain: the job that publishes the release is the one that is gated.
    release_block="$(job_block android_release)"
    if [ -z "$release_block" ]; then
      echo "FAIL wiring-release-job: the workflow has no android_release job"
      failed=$((failed + 1))
    else
      release_mapping_case() {
        local name="$1" expected="$2"
        if ! grep -qF -- "$expected" <<<"$release_block"; then
          echo "FAIL $name: the android_release job does not map $expected"
          failed=$((failed + 1))
          return
        fi
        echo "ok   $name"
        passed=$((passed + 1))
      }

      release_mapping_case "wiring-release-environment" "environment: production"
      release_mapping_case "wiring-release-upload-key" "secrets.PLAY_KEYSTORE_BASE64"
      release_mapping_case "wiring-release-key-alias" "vars.PLAY_KEY_ALIAS"
      release_mapping_case "wiring-release-builds-apk" "assembleRelease"
      release_mapping_case "wiring-release-verifies-the-signature" "verify --print-certs"
      release_mapping_case "wiring-release-uses-the-notes" "github-release-notes.sh"
      release_mapping_case "wiring-release-requires-the-release-on-main" "needs.release_gate.outputs.on_main == 'true'"
      release_mapping_case "wiring-release-asset" "onespend-\$version.apk"

      # The GitHub release is the last step of the release: it cannot be
      # published while the deployment of the rest of the monorepo is
      # pending or failed, or F-Droid would consume the binary of an
      # incomplete release.
      release_mapping_case "wiring-release-needs-the-play-upload" "android_play_publish]"
      release_mapping_case "wiring-release-needs-the-backend-deploy" "backend_deploy,"
      release_mapping_case "wiring-release-needs-the-frontend-deploy" "frontend_deploy,"

      # The published asset is only replaced when the release belongs to
      # the same commit: a moved tag must not replace the binary that the
      # consumers of the stable URL download.
      release_mapping_case "wiring-release-checks-the-target" "targetCommitish"
      release_mapping_case "wiring-release-pins-the-target" '--target "$GITHUB_SHA"'

      # The published asset is never replaced: the upload of a replacement
      # removes the existing asset first, and a failed upload would leave
      # the release without the binary that F-Droid downloads.
      if grep -qF -- 'gh release upload "$tag" "$staged" --clobber' <<<"$release_block"; then
        echo "FAIL wiring-release-keeps-the-published-asset: the android_release job replaces the published asset"
        failed=$((failed + 1))
      else
        echo "ok   wiring-release-keeps-the-published-asset"
        passed=$((passed + 1))
      fi
      release_mapping_case "wiring-release-checks-the-published-assets" "--json assets"

      # The CI key signs a build that is never published: the release that
      # F-Droid downloads has to carry the upload key.
      if grep -q "CI_KEYSTORE_BASE64" <<<"$release_block"; then
        echo "FAIL wiring-release-uses-the-upload-key: the android_release job maps the CI key"
        failed=$((failed + 1))
      else
        echo "ok   wiring-release-uses-the-upload-key"
        passed=$((passed + 1))
      fi
    fi

    # The Play upload key must NOT be available in this job: the job runs on
    # every pull request and there the code is the one of the pull request,
    # so the upload key cannot be mapped here.
    if grep -qE "PLAY_KEYSTORE_BASE64|PLAY_KEYSTORE_PASSWORD|PLAY_UPLOAD_KEY_SHA" <<<"$bundle_block"; then
      echo "FAIL wiring-bundle-without-upload-key: the android_play_bundle job maps the Play upload key"
      failed=$((failed + 1))
    else
      echo "ok   wiring-bundle-without-upload-key"
      passed=$((passed + 1))
    fi

    # The credential is not needed to validate the bundle: if this job starts
    # requiring it, the check goes back to depending on a secret that does
    # not exist and the pull request goes red for a reason that is not about
    # the artifact.
    if grep -q "PLAY_SERVICE_ACCOUNT_JSON" <<<"$bundle_block"; then
      echo "FAIL wiring-bundle-without-credentials: the android_play_bundle job maps the Play service account"
      failed=$((failed + 1))
    else
      echo "ok   wiring-bundle-without-credentials"
      passed=$((passed + 1))
    fi

    # This job does not publish: a job that uploads to Play without the
    # approval of the 'production' environment would be a backdoor to
    # publishing.
    if grep -q "fastlane supply" <<<"$bundle_block"; then
      echo "FAIL wiring-bundle-does-not-publish: the android_play_bundle job uploads to Play"
      failed=$((failed + 1))
    else
      echo "ok   wiring-bundle-does-not-publish"
      passed=$((passed + 1))
    fi

    # This job does not ask for the approval of the production environment:
    # its only job is to build and validate the artifact.
    if grep -q "environment: production" <<<"$bundle_block"; then
      echo "FAIL wiring-bundle-without-production-environment: the android_play_bundle job requires the production approval"
      failed=$((failed + 1))
    else
      echo "ok   wiring-bundle-without-production-environment"
      passed=$((passed + 1))
    fi

    # The artifact consumed by the manual validation is produced by this job.
    # The name has to carry the run_id and the path has to be the one of the
    # signed AAB: without this check, a change on either end breaks the
    # manual validation silently.
    upload_step="$(step_block android_play_bundle 'Upload the signed bundle as evidence of the manual run')"
    if [ -z "$upload_step" ]; then
      echo "FAIL wiring-bundle-uploads-the-artifact: the android_play_bundle job has no upload step for the signed bundle"
      failed=$((failed + 1))
    else
      bundle_upload_case() {
        local name="$1" expected="$2"
        if ! grep -qF -- "$expected" <<<"$upload_step"; then
          echo "FAIL $name: the upload step of the signed bundle does not declare $expected"
          failed=$((failed + 1))
          return
        fi
        echo "ok   $name"
        passed=$((passed + 1))
      }

      bundle_upload_case "wiring-bundle-uploads-the-artifact" "play-aab-\${{ github.run_id }}"
      bundle_upload_case "wiring-bundle-uploads-the-aab" "front/android/app/build/outputs/bundle/release/app-release.aab"

      # The validation job waits for the approval of the production
      # environment. A retention of one day would expire the artifact before
      # that approval arrives, so the retention has to be longer.
      bundle_upload_case "wiring-bundle-keeps-the-artifact" "retention-days: 30"

      # The artifact is only uploaded in the manual run: on a pull request
      # there is nobody to consume it.
      if grep -qF "github.event_name == 'workflow_dispatch'" <<<"$upload_step"; then
        echo "ok   wiring-bundle-uploads-on-manual"
        passed=$((passed + 1))
      else
        echo "FAIL wiring-bundle-uploads-on-manual: the signed bundle is uploaded outside the manual run"
        failed=$((failed + 1))
      fi
    fi
  fi

  # The manual validation job rehearses the publishing side of the release:
  # it runs only by manual dispatch, it asks for the 'production' approval
  # and it does not create a release.
  #
  # It does NOT upload anything to Play. `fastlane supply --validate_only`
  # is not a local check: in fastlane 2.243.0 the AAB is uploaded BEFORE
  # the validation, into an open edit that is validated and never
  # committed. The bundle of this pipeline is signed with the CI key and
  # Play only accepts the registered upload key, so that upload could only
  # fail. These checks keep the job from ever sending the CI bundle to Play
  # again.
  validate_block="$(job_block android_play_validate)"
  if [ -z "$validate_block" ]; then
    echo "FAIL wiring-validate-job: the workflow has no android_play_validate job"
    failed=$((failed + 1))
  else
    validate_mapping_case() {
      local name="$1" expected="$2"
      # '--' separates the grep options from the pattern: an expected value
      # that starts with '--' (a fastlane flag, for example) is not an
      # option.
      if ! grep -qF -- "$expected" <<<"$validate_block"; then
        echo "FAIL $name: the android_play_validate job does not map $expected"
        failed=$((failed + 1))
        return
      fi
      echo "ok   $name"
      passed=$((passed + 1))
    }

    validate_mapping_case "wiring-validate-credentials" "SUPPLY_JSON_KEY_DATA: \${{ secrets.PLAY_SERVICE_ACCOUNT_JSON }}"
    validate_mapping_case "wiring-validate-manual" "github.event_name == 'workflow_dispatch'"
    validate_mapping_case "wiring-validate-identity" "PLAY_EXPECTED_CLIENT_EMAIL: \${{ vars.PLAY_EXPECTED_CLIENT_EMAIL }}"

    # The upload key is checked here, before a tag is cut: Play rejects any
    # artifact signed with another key, and the certificate of the key that
    # will sign the release is compared with the one Play expects.
    validate_mapping_case "wiring-validate-verifies-the-upload-key" "PLAY_EXPECTED_CERT_SHA1: \${{ vars.PLAY_UPLOAD_KEY_SHA1 }}"
    validate_mapping_case "wiring-validate-reads-the-keystore" "PLAY_KEYSTORE_PATH: \${{ runner.temp }}/onespend-upload.keystore"
    validate_mapping_case "wiring-validate-keystore-password" "PLAY_KEYSTORE_PASSWORD: \${{ secrets.PLAY_KEYSTORE_PASSWORD }}"
    validate_mapping_case "wiring-validate-key-scope" "PLAY_PREFLIGHT_SCOPE: key"

    # It never uploads to Play: the rehearsal is done against the live API
    # and against the keystore, not against an upload. The comments of the
    # job talk about the upload on purpose, so they are not part of the
    # check.
    validate_code="$(grep -vE '^[[:space:]]*#' <<<"$validate_block")"
    if grep -qE 'fastlane supply|--validate_only' <<<"$validate_code"; then
      echo "FAIL wiring-validate-does-not-upload-to-play: the android_play_validate job uploads to Play"
      failed=$((failed + 1))
    else
      echo "ok   wiring-validate-does-not-upload-to-play"
      passed=$((passed + 1))
    fi

    # And it never consumes the bundle signed with the CI key: that bundle
    # cannot be sent to Play.
    if grep -qE 'play-aab/app-release\.aab|play-aab-\$\{\{ github\.run_id \}\}|download-artifact' <<<"$validate_code"; then
      echo "FAIL wiring-validate-does-not-use-the-ci-bundle: the android_play_validate job consumes the bundle signed with the CI key"
      failed=$((failed + 1))
    else
      echo "ok   wiring-validate-does-not-use-the-ci-bundle"
      passed=$((passed + 1))
    fi

    # It does not publish: a release in a track from the validation would be
    # a backdoor to publishing, without the 'production' approval.
    if grep -qE '^[[:space:]]+--(track|release_status)' <<<"$validate_block"; then
      echo "FAIL wiring-validate-no-release: the android_play_validate job creates a release"
      failed=$((failed + 1))
    else
      echo "ok   wiring-validate-no-release"
      passed=$((passed + 1))
    fi

    # The validation asks for the SAME approval as the job that publishes.
    # The Play credential is a secret of the 'production' environment, not of
    # the repository: a job that does not declare that environment does not
    # see it, and the human approval with its branch policy is the
    # server-side boundary.
    #
    # The match is anchored to the real job key: a comment that mentions the
    # environment does not count as the protection.
    if grep -qE '^[[:space:]]*environment: production[[:space:]]*$' <<<"$validate_block"; then
      echo "ok   wiring-validate-with-production-environment"
      passed=$((passed + 1))
    else
      echo "FAIL wiring-validate-with-production-environment: the android_play_validate job does not require the production approval"
      failed=$((failed + 1))
    fi
  fi

  # The Play credential must not stay available to the whole workflow of an
  # arbitrary ref. While it was a repository secret, any job of any ref saw
  # it; as a secret of the 'production' environment only the jobs that
  # declare that environment see it, and only after the human approval. This
  # check is the one that prevents it from slipping back into a job without
  # the environment.
  # The upload key follows the same rule as the credential.
  credential_jobs="$(awk '
    /^  [a-zA-Z0-9_-]+:$/ {
      if (name != "" && has_credential && !has_env) print name
      name = $1
      sub(/:$/, "", name)
      has_credential = 0
      has_env = 0
      next
    }
    {
      if ($0 ~ /PLAY_SERVICE_ACCOUNT_JSON|SUPPLY_JSON_KEY_DATA|PLAY_KEYSTORE_BASE64|PLAY_KEYSTORE_PASSWORD/) has_credential = 1
      if ($0 ~ /^[[:space:]]*environment: production[[:space:]]*$/) has_env = 1
    }
    END {
      if (name != "" && has_credential && !has_env) print name
    }
  ' "$workflow_file")"
  if [ -n "$credential_jobs" ]; then
    echo "FAIL wiring-credential-requires-production-environment: these jobs map the Play credential without the production environment:$(echo $credential_jobs)"
    failed=$((failed + 1))
  else
    echo "ok   wiring-credential-requires-production-environment"
    passed=$((passed + 1))
  fi

  # A manual Play validation does not touch the server nor the web: the
  # rollbacks must not run in that run. The guard was introduced with the
  # validation job and without a check it can fall silently.
  for rollback_job in rollback_backend rollback_frontend; do
    rollback_block="$(job_block "$rollback_job")"
    if [ -z "$rollback_block" ]; then
      echo "FAIL wiring-rollback-guard-$rollback_job: the workflow has no $rollback_job job"
      failed=$((failed + 1))
    elif grep -qE '^[[:space:]]*if:.*inputs\.play_validate != true' <<<"$rollback_block"; then
      echo "ok   wiring-rollback-guard-$rollback_job"
      passed=$((passed + 1))
    else
      echo "FAIL wiring-rollback-guard-$rollback_job: the $rollback_job job runs during a manual Play validation"
      failed=$((failed + 1))
    fi
  done

  # The documentation must not freeze the state of the publication: a
  # versionCode written as if it were the current one goes stale on the
  # first release and nobody notices.
  android_doc="$script_dir/../../front/ANDROID.md"
  if [ -f "$android_doc" ] && grep -q 'current .versionCode. (' "$android_doc"; then
    echo "FAIL docs-no-frozen-version-code: front/ANDROID.md states a fixed versionCode as the current one"
    failed=$((failed + 1))
  else
    echo "ok   docs-no-frozen-version-code"
    passed=$((passed + 1))
  fi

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

  # The upload has to neutralize the ambient credentials: the explicit
  # service account is the one that publishes, and nothing else can answer.
  mapping_case "wiring-no-ambient-credentials" "unset GOOGLE_APPLICATION_CREDENTIALS"

  # The cleanup of the signing material has to run even when the job fails:
  # otherwise the keystore stays on the runner.
  if grep -A 3 "Remove the signing material" <<<"$publish_block" | grep -c "if: always()" > /dev/null; then
    echo "ok   wiring-keystore-cleanup-always"
    passed=$((passed + 1))
  else
    echo "FAIL wiring-keystore-cleanup-always: the cleanup of the signing material is not 'if: always()'"
    failed=$((failed + 1))
  fi

  # The upload keystore must not exist while the build scripts run: a script
  # of the build could read it. It is restored right before the signing.
  build_line=$(grep -n "Build the native app" <<<"$publish_block" | head -n 1 | cut -d: -f1)
  keystore_line=$(grep -n "Restore the upload keystore" <<<"$publish_block" | head -n 1 | cut -d: -f1)
  if [ -z "$build_line" ] || [ -z "$keystore_line" ] || [ "$keystore_line" -le "$build_line" ]; then
    echo "FAIL wiring-keystore-after-build: the upload keystore is restored before the native build"
    failed=$((failed + 1))
  else
    echo "ok   wiring-keystore-after-build"
    passed=$((passed + 1))
  fi

  # Fastlane is installed before the build: if Ruby or the gem cannot be
  # installed, the failure has to come before spending minutes compiling a
  # bundle that could not be uploaded.
  fastlane_line=$(grep -n "Install Fastlane" <<<"$publish_block" | head -n 1 | cut -d: -f1)
  if [ -z "$fastlane_line" ] || [ -z "$build_line" ] || [ "$fastlane_line" -ge "$build_line" ]; then
    echo "FAIL wiring-toolchain-before-build: Fastlane is installed after the native build"
    failed=$((failed + 1))
  else
    echo "ok   wiring-toolchain-before-build"
    passed=$((passed + 1))
  fi

  # The credential is authenticated against the Play API before the build: a
  # credential that cannot authenticate has to fail in seconds, and not after
  # a complete native build.
  credential_line=$(grep -n "Verify the Play credential" <<<"$publish_block" | head -n 1 | cut -d: -f1)
  if [ -z "$credential_line" ] || [ -z "$build_line" ] || [ "$credential_line" -ge "$build_line" ]; then
    echo "FAIL wiring-credential-verified-before-build: the Play credential is not verified before the native build"
    failed=$((failed + 1))
  else
    echo "ok   wiring-credential-verified-before-build"
    passed=$((passed + 1))
  fi

  # The verification against the API is not optional in CI: without it the
  # credential is only parsed, never authenticated.
  mapping_case "wiring-verify-with-play" "PLAY_VERIFY_WITH_PLAY: required"

  # The app that is published is named in a variable, so that the preflight
  # and the upload do not talk about different apps.
  mapping_case "wiring-package-name" "PLAY_PACKAGE_NAME: \${{ vars.PLAY_PACKAGE_NAME || 'com.dowardev.onespend' }}"

  # The step that revalidates the credential has to query the same app that
  # is published: if the step goes with the default package and the upload
  # goes with the configured one, one app is verified and another one is
  # published.
  credential_step_block="$(step_block android_play_publish "Verify the upload credential")"
  if [ -z "$credential_step_block" ]; then
    echo "FAIL wiring-credential-step-package-name: the workflow has no step named 'Verify the upload credential'"
    failed=$((failed + 1))
  else
    if grep -qF "PLAY_PACKAGE_NAME: \${{ vars.PLAY_PACKAGE_NAME || 'com.dowardev.onespend' }}" <<<"$credential_step_block"; then
      echo "ok   wiring-credential-step-package-name"
      passed=$((passed + 1))
    else
      echo "FAIL wiring-credential-step-package-name: the step that verifies the upload credential does not map PLAY_PACKAGE_NAME"
      failed=$((failed + 1))
    fi

    # The literal is wanted, not its expansion: the step has to pass the
    # variable it maps, not the value it holds.
    # shellcheck disable=SC2016
    if grep -qF 'PLAY_PACKAGE_NAME="$PLAY_PACKAGE_NAME"' <<<"$credential_step_block"; then
      echo "ok   wiring-credential-step-package-name-passed"
      passed=$((passed + 1))
    else
      echo "FAIL wiring-credential-step-package-name-passed: the preflight call of the credential step does not receive PLAY_PACKAGE_NAME"
      failed=$((failed + 1))
    fi
  fi

  # A GitHub Action step cannot have 'uses' and 'run' at the same time: the
  # workflow schema rejects it and the whole workflow stops running (the run
  # fails in 0 seconds, without log). The whole file is reviewed, not only
  # this job.
  #
  # The review is textual on purpose: it does not depend on PyYAML, which is
  # not guaranteed in the CI runner.
  mixed_steps=$(awk '
    function spaces(count,   result, i) {
      result = ""
      for (i = 0; i < count; i++) { result = result " " }
      return result
    }
    function flush_step() {
      if (has_uses && has_run) {
        mixed = mixed (mixed == "" ? "" : ", ") step_label
      }
      has_uses = 0
      has_run = 0
      step_label = ""
    }
    /^[ ]*-[ ]/ {
      flush_step()
      dash_indent = match($0, /[^ ]/) - 1
      step_indent = dash_indent + 2
      step_label = ""
      if ($0 ~ /^[ ]*-[ ]*name:/) {
        step_label = $0
        sub(/^[ ]*-[ ]*name:[ ]*/, "", step_label)
      }
      next
    }
    step_indent > 0 {
      if (substr($0, 1, step_indent) == spaces(step_indent)) {
        rest = substr($0, step_indent + 1)
        if (rest ~ /^uses:/) { has_uses = 1 }
        if (rest ~ /^run:/) { has_run = 1 }
      }
    }
    END { flush_step(); print mixed }
  ' "$workflow_file" 2>&1)
  awk_status=$?
  if [ "$awk_status" -ne 0 ]; then
    echo "FAIL workflow-no-mixed-step: the workflow scan itself failed: $mixed_steps"
    failed=$((failed + 1))
  elif [ -n "$mixed_steps" ]; then
    echo "FAIL workflow-no-mixed-step: these steps use both 'uses' and 'run': $mixed_steps"
    failed=$((failed + 1))
  else
    echo "ok   workflow-no-mixed-step"
    passed=$((passed + 1))
  fi

  # The tag grammar lives in one script: the gate and the preflight have to
  # read the same one, or the workflow can select a release that the preflight
  # then rejects.
  gate_block="$(job_block release_gate)"
  if grep -q "release-tag.sh" <<<"$gate_block"; then
    echo "ok   wiring-shared-tag-grammar"
    passed=$((passed + 1))
  else
    echo "FAIL wiring-shared-tag-grammar: the release_gate job does not use .github/scripts/release-tag.sh"
    failed=$((failed + 1))
  fi
  if grep -qE '\^v\[0-9\]' <<<"$gate_block"; then
    echo "FAIL wiring-no-duplicated-tag-grammar: the release_gate job still carries its own copy of the tag pattern"
    failed=$((failed + 1))
  else
    echo "ok   wiring-no-duplicated-tag-grammar"
    passed=$((passed + 1))
  fi

  # The preflight does not carry its own copy either: it reads the pattern
  # from release-tag.sh, so the two copies cannot drift apart. From the Play
  # history it reads the pattern of the stable tags.
  if grep -q "stable_version_pattern" "$script_dir/release-tag.sh" && \
    grep -q "stable_version_pattern" "$script_dir/play-publish-preflight.sh"; then
    echo "ok   wiring-preflight-shared-tag-grammar"
    passed=$((passed + 1))
  else
    echo "FAIL wiring-preflight-shared-tag-grammar: the preflight does not read the tag grammar from release-tag.sh"
    failed=$((failed + 1))
  fi
  if grep -qE '\^v(\(|\[|\\)' "$script_dir/play-publish-preflight.sh"; then
    echo "FAIL wiring-preflight-no-duplicated-tag-grammar: the preflight still carries its own copy of the tag pattern"
    failed=$((failed + 1))
  else
    echo "ok   wiring-preflight-no-duplicated-tag-grammar"
    passed=$((passed + 1))
  fi
  # The gate reads the shared grammar from the repository: without a checkout
  # the script is not on disk and the gate rejects every tag.
  if grep -q "actions/checkout" <<<"$gate_block"; then
    echo "ok   wiring-release-gate-checkout"
    passed=$((passed + 1))
  else
    echo "FAIL wiring-release-gate-checkout: the release_gate job does not check out the repository"
    failed=$((failed + 1))
  fi
fi

# A tag from a branch serves to test the publication on Google Play without
# moving the server nor the web. The production deploys can only run when
# the tagged commit is already integrated in the default branch: otherwise a
# test tag takes the server to a state that is not integrated.
deploys_gate_ok=1
for deploy_job in backend_deploy frontend_deploy; do
  deploy_block="$(job_block "$deploy_job")"
  if ! grep -qF "needs.release_gate.outputs.on_main == 'true'" <<<"$deploy_block"; then
    echo "FAIL wiring-deploys-require-the-release-on-main: $deploy_job can deploy a tag that is not integrated"
    failed=$((failed + 1))
    deploys_gate_ok=0
  fi
done
if [ "$deploys_gate_ok" -eq 1 ]; then
  echo "ok   wiring-deploys-require-the-release-on-main"
  passed=$((passed + 1))
fi

# The gate is only for the deploys: the publication on Play has to be able
# to run from a branch, which is exactly the case the gate enables.
publish_block="$(job_block android_play_publish)"
if grep -qF "on_main" <<<"$publish_block"; then
  echo "FAIL wiring-play-publish-not-gated-by-on-main: android_play_publish is gated by the integration of the release"
  failed=$((failed + 1))
else
  echo "ok   wiring-play-publish-not-gated-by-on-main"
  passed=$((passed + 1))
fi

# The gate has to exist for real: the release_gate has to expose the output
# and the step that computes it.
release_gate_block="$(job_block release_gate)"
if ! grep -qF "on_main: \${{ steps.on_main.outputs.on_main }}" <<<"$release_gate_block"; then
  echo "FAIL wiring-release-gate-computes-on-main: the release_gate job has no on_main output"
  failed=$((failed + 1))
elif ! grep -qF "id: on_main" <<<"$release_gate_block"; then
  echo "FAIL wiring-release-gate-computes-on-main: the release_gate job has no step that computes on_main"
  failed=$((failed + 1))
else
  echo "ok   wiring-release-gate-computes-on-main"
  passed=$((passed + 1))
fi

# ----------------------------------------------------------- release notes
#
# The release notes are uploaded with the binary, in the same Play edit: a
# release that is already published discards the notes that are added
# later. The script builds the metadata path that receives `fastlane
# supply`: the changelog of the versionCode that is published, with the
# locales that Play accepts.

notes_script="$script_dir/play-release-notes.sh"
notes_source="$work_dir/metadata/android"
mkdir -p "$notes_source/en-US/changelogs" "$notes_source/es/changelogs"
printf 'v0.83.0\nEnglish notes\n' > "$notes_source/en-US/changelogs/8300.txt"
printf 'v0.83.0\nNotas en espanol\n' > "$notes_source/es/changelogs/8300.txt"
printf 'v0.82.0\nOld notes\n' > "$notes_source/en-US/changelogs/8200.txt"
notes_destination=""

notes_ok=1
if ! notes_destination="$(bash "$notes_script" 8300 "$notes_source" 2> "$work_dir/notes.log")"; then
  echo "FAIL notes-prepare-play-locales: the script failed on a metadata directory with notes"
  sed 's/^/       /' "$work_dir/notes.log"
  failed=$((failed + 1))
  notes_ok=0
fi

if [ "$notes_ok" -eq 1 ]; then
  # The locale Play accepts is `es-ES`, not the `es` of the repository.
  for expected in "en-US/changelogs/8300.txt" "es-ES/changelogs/8300.txt"; do
    if [ ! -f "$notes_destination/$expected" ]; then
      echo "FAIL notes-prepare-play-locales: $expected is missing from the prepared metadata path"
      failed=$((failed + 1))
      notes_ok=0
    fi
  done

  # The locale of the repository must not travel to Play.
  if [ -d "$notes_destination/es" ]; then
    echo "FAIL notes-prepare-drops-the-repository-locale: the prepared metadata path keeps the es locale"
    failed=$((failed + 1))
    notes_ok=0
  fi

  # Only the changelog of the version that is published travels: the
  # historical ones already consumed their versionCode.
  if [ -f "$notes_destination/en-US/changelogs/8200.txt" ]; then
    echo "FAIL notes-prepare-only-the-published-version: the prepared metadata path carries a historical changelog"
    failed=$((failed + 1))
    notes_ok=0
  fi

  # The text of the notes is the one of the repository, without cuts.
  if ! grep -q "English notes" "$notes_destination/en-US/changelogs/8300.txt" 2> /dev/null; then
    echo "FAIL notes-prepare-keeps-the-text: the English notes were not copied as they are"
    failed=$((failed + 1))
    notes_ok=0
  fi
  if ! grep -q "Notas en espanol" "$notes_destination/es-ES/changelogs/8300.txt" 2> /dev/null; then
    echo "FAIL notes-prepare-keeps-the-text: the Spanish notes were not copied as they are"
    failed=$((failed + 1))
    notes_ok=0
  fi

  # The script writes in its own directory: the source is never the
  # destination.
  if [ "$notes_destination" = "$notes_source" ]; then
    echo "FAIL notes-prepare-owns-the-destination: the prepared metadata path is the source directory"
    failed=$((failed + 1))
    notes_ok=0
  fi
fi

if [ "$notes_ok" -eq 1 ]; then
  echo "ok   notes-prepare-play-locales"
  passed=$((passed + 1))
fi

# Without the notes of the version that is published, the job cannot
# continue: the release would be published without release notes again.
if bash "$notes_script" 8400 "$notes_source" > "$work_dir/notes-missing.log" 2>&1; then
  echo "FAIL notes-prepare-requires-notes: the script accepted a versionCode without notes"
  failed=$((failed + 1))
else
  echo "ok   notes-prepare-requires-notes"
  passed=$((passed + 1))
fi

# A versionCode that is not an integer cannot name a changelog.
if bash "$notes_script" "not-a-number" "$notes_source" > "$work_dir/notes-invalid.log" 2>&1; then
  echo "FAIL notes-prepare-rejects-invalid-version-code: the script accepted a non integer versionCode"
  failed=$((failed + 1))
else
  echo "ok   notes-prepare-rejects-invalid-version-code"
  passed=$((passed + 1))
fi

# A partial set of locales would publish the release with incomplete notes:
# the script fails instead of publishing half of them.
partial_source="$work_dir/metadata-partial/android"
mkdir -p "$partial_source/en-US/changelogs"
printf 'v0.83.0\nEnglish notes\n' > "$partial_source/en-US/changelogs/8300.txt"
if bash "$notes_script" 8300 "$partial_source" > "$work_dir/notes-partial.log" 2>&1; then
  echo "FAIL notes-prepare-requires-every-locale: the script accepted a metadata directory without the Spanish notes"
  failed=$((failed + 1))
else
  echo "ok   notes-prepare-requires-every-locale"
  passed=$((passed + 1))
fi

# A failure of the script must not delete the notes of the repository.
if [ ! -f "$notes_source/es/changelogs/8300.txt" ] || [ ! -f "$notes_source/en-US/changelogs/8300.txt" ]; then
  echo "FAIL notes-prepare-keeps-the-source: a failed run removed the source release notes"
  failed=$((failed + 1))
else
  echo "ok   notes-prepare-keeps-the-source"
  passed=$((passed + 1))
fi

# The upload has to use the prepared metadata path and must not skip the
# notes.
publish_block="$(job_block android_play_publish)"
if grep -qF -- "--skip_upload_changelogs" <<<"$publish_block"; then
  echo "FAIL wiring-publish-uploads-release-notes: android_play_publish skips the release notes"
  failed=$((failed + 1))
else
  echo "ok   wiring-publish-uploads-release-notes"
  passed=$((passed + 1))
fi

if ! grep -qF "play-release-notes.sh" <<<"$publish_block"; then
  echo "FAIL wiring-publish-prepares-the-release-notes: android_play_publish does not prepare the notes"
  failed=$((failed + 1))
else
  echo "ok   wiring-publish-prepares-the-release-notes"
  passed=$((passed + 1))
fi

if ! grep -qF -- "--metadata_path" <<<"$publish_block"; then
  echo "FAIL wiring-publish-uses-the-prepared-notes: android_play_publish does not pass the prepared metadata path"
  failed=$((failed + 1))
else
  echo "ok   wiring-publish-uses-the-prepared-notes"
  passed=$((passed + 1))
fi

# The upload has to use the directory that the script prepared, not a fixed
# one.
if ! grep -qF "steps.play_notes.outputs.notes_root" <<<"$publish_block"; then
  echo "FAIL wiring-publish-uses-the-prepared-directory: android_play_publish does not use the prepared metadata path"
  failed=$((failed + 1))
else
  echo "ok   wiring-publish-uses-the-prepared-directory"
  passed=$((passed + 1))
fi

echo
echo "passed: $passed, failed: $failed"
[ "$failed" -eq 0 ] || exit 1
