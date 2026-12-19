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
#   4. Las credenciales del service account estan presentes, son JSON valido y
#      pertenecen a la cuenta documentada.
#
# Cada fallo dice que esta mal y por que, con codigo de salida 1.
#
# Variables de entorno (pensadas para CI y local):
#   PLAY_TAG                    tag de release, ej. v0.83.0 (obligatorio)
#   PLAY_PACKAGE_JSON           package.json de front (default front/package.json)
#   PLAY_MIN_VERSION_CODE       versionCode minimo aceptable (obligatorio, sin default:
#                               un valor vacio es un error, nunca 0)
#   PLAY_AAB_PATH               bundle a verificar
#   PLAY_EXPECTED_CERT_SHA1     SHA-1 del firmante esperado (obligatorio)
#   PLAY_EXPECTED_CERT_SHA256   SHA-256 del firmante esperado (opcional)
#   PLAY_SERVICE_ACCOUNT_JSON   contenido del service account JSON (obligatorio)
#   PLAY_EXPECTED_CLIENT_EMAIL  client_email del service account autorizado
#                               (obligatorio: ata la credencial a la identidad
#                               documentada y descarta una cuenta ajena)
#   PLAY_KEYTOOL                binario keytool (default keytool)
#   PLAY_PREFLIGHT_SCOPE        full (default) | credentials
#                               'credentials' valida solo la credencial y la
#                               identidad: sirve para revalidar la variable
#                               exacta que fastlane va a consumir, sin repetir
#                               la parte de tag, version y bundle.
#   PLAY_FORBID_AMBIENT_CREDENTIALS  1 (default) | 0
#                               En 1 falla si hay credenciales ambientales de
#                               Google (GOOGLE_APPLICATION_CREDENTIALS o el
#                               archivo de Application Default Credentials),
#                               porque Supply las usaria en silencio si la
#                               credencial explicita no llegara a consumirse.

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
PLAY_EXPECTED_CLIENT_EMAIL="${PLAY_EXPECTED_CLIENT_EMAIL:-}"
PLAY_KEYTOOL="${PLAY_KEYTOOL:-keytool}"
PLAY_PREFLIGHT_SCOPE="${PLAY_PREFLIGHT_SCOPE:-full}"
PLAY_FORBID_AMBIENT_CREDENTIALS="${PLAY_FORBID_AMBIENT_CREDENTIALS:-1}"

fail() {
  echo "$script_name: ERROR: $*" >&2
  exit 1
}

case "$PLAY_PREFLIGHT_SCOPE" in
  full | credentials) ;;
  *) fail "PLAY_PREFLIGHT_SCOPE must be 'full' or 'credentials', got '$PLAY_PREFLIGHT_SCOPE'" ;;
esac

# El switch es 1 o 0: cualquier otro valor es un error de configuracion. Aceptar
# 'true' como si fuera 0 apagaria la proteccion contra credenciales ambientales
# sin que nadie lo pidiera.
case "$PLAY_FORBID_AMBIENT_CREDENTIALS" in
  1 | 0) ;;
  *) fail "PLAY_FORBID_AMBIENT_CREDENTIALS must be '1' or '0', got '$PLAY_FORBID_AMBIENT_CREDENTIALS'" ;;
esac

# Normaliza un fingerprint: sin dos puntos, en mayusculas.
normalize_fingerprint() {
  printf '%s' "$1" | tr -d ' :' | tr '[:lower:]' '[:upper:]'
}

# ------------------------------------------------- ambient credentials
# Supply cae en Application Default Credentials cuando no recibe credenciales
# explicitas: si las hay en el entorno, el upload podria publicarse con una
# identidad que nadie reviso. Con la credencial explicita atada a la identidad
# documentada, esas credenciales ambientales sobran.
if [ "$PLAY_FORBID_AMBIENT_CREDENTIALS" = "1" ]; then
  if [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ]; then
    fail "GOOGLE_APPLICATION_CREDENTIALS is set: ambient Google credentials would take over the upload"
  fi
  adc_path="${HOME:-/root}/.config/gcloud/application_default_credentials.json"
  if [ -f "$adc_path" ]; then
    fail "ambient Google credentials exist at '$adc_path': they would take over the upload"
  fi
fi

# python3 es un requisito duro: sin el no se puede leer el package.json como
# JSON ni validar el service account. Se comprueba una vez, al principio, para
# que el fallo sea explicito y no un error raro mas adelante.
if ! command -v python3 > /dev/null 2>&1; then
  fail "python3 is required to read the package manifest and to validate the Play service account JSON"
fi

if [ "$PLAY_PREFLIGHT_SCOPE" = "credentials" ]; then
  # Solo la credencial: la parte de tag, version y bundle ya se valido en el
  # preflight completo, y aca lo que importa es la variable exacta que
  # fastlane va a consumir.
  :
else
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

version = data.get("version", "")
version_code = data.get("versionCode", "")
# El tipo importa: un versionCode de texto ("8300") no es un entero aunque se
# imprima igual que uno numerico, y la comparacion con -le necesita un entero.
is_integer = isinstance(version_code, int) and not isinstance(version_code, bool)
# Separador explicito: un valor ausente tiene que viajar como campo vacio y
# no como la palabra que ocupa su lugar.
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
# El versionCode tiene que ser un entero: bash compara con -le, y con un
# operando no numerico devuelve error y estado falso, con lo cual la
# comparacion se saltaria y el preflight aprobaria un versionCode que nunca
# comparo contra el minimo publicado.
if [ "$version_code_is_integer" != "yes" ]; then
  fail "package file '$PLAY_PACKAGE_JSON' has a versionCode that is not an integer: '$version_code'"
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
fi

# ----------------------------------------------------------- credenciales
# Esta parte corre en los dos scopes: la credencial que fastlane consume es
# la que tiene que estar atada a la identidad documentada, se valide lo que se
# valide alrededor.
if [ -z "$PLAY_SERVICE_ACCOUNT_JSON" ]; then
  fail "the Play service account JSON is empty"
fi
if [ -z "$PLAY_EXPECTED_CLIENT_EMAIL" ]; then
  fail "PLAY_EXPECTED_CLIENT_EMAIL is empty: set it to the client_email of the service account allowed to publish"
fi
if ! printf '%s' "$PLAY_SERVICE_ACCOUNT_JSON" | python3 -c 'import json,sys; json.load(sys.stdin)' 2> /dev/null; then
  fail "the Play service account JSON is not valid JSON"
fi

# El service account se lee del JSON, no con un grep: la identidad que
# publica tiene que ser exactamente la documentada.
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

echo "$script_name: OK"
echo "  credentials:  service account $account_email"
if [ "$PLAY_PREFLIGHT_SCOPE" = "full" ]; then
  echo "  tag:          $PLAY_TAG"
  echo "  version:      $package_version (versionCode $version_code)"
  echo "  bundle:       $PLAY_AAB_PATH"
  echo "  signer SHA-1: $actual_sha1"
fi
