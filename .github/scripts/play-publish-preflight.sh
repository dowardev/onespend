#!/usr/bin/env bash
# Preflight para publicar el AAB en Google Play.
#
# Corre antes de compilar/subir y valida las cuatro cosas que puede fallar
# tarde y con un error criptico de la API de Play:
#
#   1. La tag es una release exacta (vX.Y.Z), sin sufijo de prerelease.
#   2. La version de la app coincide con la tag y su versionCode es
#      estrictamente mayor al ultimo publicado (Play rechaza codes menores).
#   3. El AAB existe y esta firmado con el certificado esperado (la upload key
#      registrada en Play Console).
#   4. Las credenciales del service account estan presentes y son JSON valido.
#
# Cada fallo dice que esta mal y por que, con codigo de salida 1.
#
# Variables de entorno (todas con default sensato, pensadas para CI y local):
#   PLAY_TAG                  tag de release, ej. v0.83.0
#   PLAY_PACKAGE_JSON         package.json de front (default front/package.json)
#   PLAY_MIN_VERSION_CODE     versionCode minimo aceptable (default 0)
#   PLAY_AAB_PATH             bundle a verificar
#   PLAY_EXPECTED_CERT_SHA1   SHA-1 del firmante esperado (obligatorio)
#   PLAY_EXPECTED_CERT_SHA256 SHA-256 del firmante esperado (opcional)
#   PLAY_SERVICE_ACCOUNT_JSON contenido del service account JSON (obligatorio)
#   PLAY_KEYTOOL              binario keytool (default keytool)

set -uo pipefail

script_name="play-publish-preflight"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root" || exit 1

PLAY_TAG="${PLAY_TAG:-}"
PLAY_PACKAGE_JSON="${PLAY_PACKAGE_JSON:-front/package.json}"
PLAY_MIN_VERSION_CODE="${PLAY_MIN_VERSION_CODE:-}"
PLAY_AAB_PATH="${PLAY_AAB_PATH:-front/android/app/build/outputs/bundle/release/app-release.aab}"
PLAY_EXPECTED_CERT_SHA1="${PLAY_EXPECTED_CERT_SHA1:-}"
PLAY_EXPECTED_CERT_SHA256="${PLAY_EXPECTED_CERT_SHA256:-}"
PLAY_SERVICE_ACCOUNT_JSON="${PLAY_SERVICE_ACCOUNT_JSON:-}"
PLAY_KEYTOOL="${PLAY_KEYTOOL:-keytool}"

fail() {
  echo "$script_name: ERROR: $*" >&2
  exit 1
}

# Normaliza un fingerprint: sin dos puntos, en mayusculas.
normalize_fingerprint() {
  printf '%s' "$1" | tr -d ' :' | tr '[:lower:]' '[:upper:]'
}

# ---------------------------------------------------------------- tag
if [ -z "$PLAY_TAG" ]; then
  fail "PLAY_TAG is empty: there is no release tag to publish"
fi
if ! printf '%s' "$PLAY_TAG" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'; then
  fail "release tag '$PLAY_TAG' must be an exact vX.Y.Z tag (prerelease tags are not published to Play)"
fi

# ------------------------------------------------------------ package.json
if [ ! -f "$PLAY_PACKAGE_JSON" ]; then
  fail "package file '$PLAY_PACKAGE_JSON' was not found"
fi

package_version=""
version_code=""
if command -v python3 > /dev/null 2>&1; then
  # python3 lee el package.json como lo que es (un JSON), no con una
  # expresion regular sobre el texto.
  if ! parsed=$(python3 - "$PLAY_PACKAGE_JSON" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        data = json.load(handle)
except Exception as error:
    sys.stderr.write(str(error))
    sys.exit(1)

print(data.get("version", ""), data.get("versionCode", ""))
PY
  ); then
    fail "package file '$PLAY_PACKAGE_JSON' is not valid JSON"
  fi
  read -r package_version version_code <<< "$parsed"
fi
if [ -z "$package_version" ]; then
  package_version=$(sed -n 's/.*"version" *: *"\([^"]*\)".*/\1/p' "$PLAY_PACKAGE_JSON" | head -n 1)
fi
if [ -z "$package_version" ]; then
  fail "package file '$PLAY_PACKAGE_JSON' has no version"
fi

tag_version="${PLAY_TAG#v}"
if [ "$package_version" != "$tag_version" ]; then
  fail "release tag '$PLAY_TAG' does not match the package version '$package_version'"
fi

if [ -z "$version_code" ]; then
  version_code=$(sed -n 's/.*"versionCode" *: *\([0-9][0-9]*\).*/\1/p' "$PLAY_PACKAGE_JSON" | head -n 1)
fi
if [ -z "$version_code" ]; then
  fail "package file '$PLAY_PACKAGE_JSON' has no versionCode"
fi
if [ -z "$PLAY_MIN_VERSION_CODE" ]; then
  fail "PLAY_MIN_VERSION_CODE is empty: set it to the last published versionCode"
fi
if ! printf '%s' "$PLAY_MIN_VERSION_CODE" | grep -Eq '^[0-9]+$'; then
  fail "PLAY_MIN_VERSION_CODE must be a number, got '$PLAY_MIN_VERSION_CODE'"
fi
if [ "$version_code" -le "$PLAY_MIN_VERSION_CODE" ]; then
  fail "versionCode $version_code is not greater than the last published versionCode $PLAY_MIN_VERSION_CODE"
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

# ----------------------------------------------------------- credenciales
if [ -z "$PLAY_SERVICE_ACCOUNT_JSON" ]; then
  fail "the Play service account JSON is empty"
fi
if ! printf '%s' "$PLAY_SERVICE_ACCOUNT_JSON" | python3 -c 'import json,sys; json.load(sys.stdin)' 2> /dev/null; then
  fail "the Play service account JSON is not valid JSON"
fi
if ! printf '%s' "$PLAY_SERVICE_ACCOUNT_JSON" | grep -q '"client_email"'; then
  fail "the Play service account JSON has no client_email"
fi
if ! printf '%s' "$PLAY_SERVICE_ACCOUNT_JSON" | grep -q '"private_key"'; then
  fail "the Play service account JSON has no private_key"
fi

echo "$script_name: OK"
echo "  tag:          $PLAY_TAG"
echo "  version:      $package_version (versionCode $version_code)"
echo "  bundle:       $PLAY_AAB_PATH"
echo "  signer SHA-1: $actual_sha1"
echo "  credentials:  service account JSON present"
