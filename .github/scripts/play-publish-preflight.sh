#!/usr/bin/env bash
# Preflight para publicar el AAB en Google Play.
#
# Corre antes de subir y valida las cosas que pueden fallar tarde y con un
# error criptico de la API de Play:
#
#   1. La tag es una release exacta (vX.Y.Z), sin sufijo de prerelease.
#   2. La version de la app coincide con la tag, y su versionCode es
#      estrictamente mayor al ultimo publicado. El piso publicado no es solo
#      la variable manual: tambien se deduce del historial de releases del
#      repositorio, asi que una variable que quedo vieja no deja pasar un
#      versionCode repetido.
#   3. El bundle existe, esta firmado con el certificado esperado (la upload
#      key registrada en Play Console) y su manifest declara el mismo
#      versionCode que el package.json: se verifica el artefacto que se sube,
#      no solo el manifiesto del repositorio.
#   4. Las credenciales del service account estan presentes, son JSON valido,
#      pertenecen a la cuenta documentada y su clave privada es usable.
#
# Cada fallo dice que esta mal y por que, con codigo de salida 1. En CI el
# fallo sale tambien como anotacion (::error::), para que se vea en el run
# y no solo en el log del paso.
#
# Variables de entorno (pensadas para CI y local):
#   PLAY_TAG                    tag de release, ej. v0.83.0 (obligatorio)
#   PLAY_PACKAGE_JSON           package.json de front (default front/package.json)
#   PLAY_PACKAGE_JSON_REL       path del package.json dentro del repositorio
#                               (default front/package.json): es el que se lee
#                               en cada tag para deducir el historial publicado
#   PLAY_REPO_ROOT              repositorio del que se lee el historial de
#                               releases (default: la raiz de este repositorio)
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
#   PLAY_OPENSSL                binario openssl (default openssl)
#   PLAY_VERIFY_WITH_PLAY       required (default) | off
#                               'required' autentica la credencial contra la
#                               API de Google Play antes de publicar: firma un
#                               JWT, lo cambia por un token y lee los tracks de
#                               la app. Asi una cuenta deshabilitada, una clave
#                               que ya no es de esa cuenta o una cuenta sin
#                               permiso sobre la app fallan en segundos, no
#                               despues del build completo.
#                               'off' se saltea la verificacion (solo para
#                               correr el preflight sin red).
#   PLAY_PACKAGE_NAME           id de la app en Play (default
#                               com.dowardev.onespend): es la app que se
#                               consulta y contra la que se valida el bundle
#   PLAY_TOKEN_URL              endpoint de tokens de Google
#   PLAY_PLAY_API_URL           endpoint de androidpublisher
#   PLAY_NETWORK_TIMEOUT        segundos de timeout de red (default 30)
#   PLAY_PREFLIGHT_SCOPE        full (default) | credentials | bundle
#                               'credentials' valida solo la credencial y la
#                               identidad: sirve para revalidar la variable
#                               exacta que fastlane va a consumir, sin repetir
#                               la parte de tag, version y bundle.
#                               'bundle' valida el artefacto (la firma, el
#                               versionCode, la version y el package del AAB)
#                               y no la credencial: existe para ejercitar el
#                               camino de release en cada pull request, sin
#                               una tag y sin una credencial de Play en el
#                               repositorio. En este scope la verificacion
#                               contra la API de Play va apagada.
#   PLAY_AMBIENT_CREDENTIALS    strict (default) | warn | off
#                               'strict' falla si hay alguna credencial
#                               ambiental de Google: es el comportamiento por
#                               defecto, porque una credencial ambiental
#                               detectada y no bloqueada es una credencial que
#                               puede tomar el upload.
#                               'warn' reporta las que encuentra y sigue: el
#                               upload siempre recibe una credencial explicita
#                               (SUPPLY_JSON_KEY_DATA), que tiene precedencia
#                               sobre Application Default Credentials.
#                               'off' no las revisa.
#   PLAY_FORBID_AMBIENT_CREDENTIALS    1 | 0
#                               Opcion heredada: '1' equivale a 'strict' y
#                               '0' a 'warn'. Solo se aplica si
#                               PLAY_AMBIENT_CREDENTIALS no fue pedida de
#                               forma explicita.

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
PLAY_PREFLIGHT_SCOPE="${PLAY_PREFLIGHT_SCOPE:-full}"
PLAY_AMBIENT_CREDENTIALS="${PLAY_AMBIENT_CREDENTIALS:-}"
# La opcion heredada sigue siendo aceptada: quien la usaba para bloquear las
# credenciales ambientales no puede perder ese bloqueo por un cambio de
# nombre. Solo manda si la politica nueva no fue pedida de forma explicita.
if [ -z "$PLAY_AMBIENT_CREDENTIALS" ] && [ -n "${PLAY_FORBID_AMBIENT_CREDENTIALS:-}" ]; then
  case "$PLAY_FORBID_AMBIENT_CREDENTIALS" in
    1) PLAY_AMBIENT_CREDENTIALS="strict" ;;
    0) PLAY_AMBIENT_CREDENTIALS="warn" ;;
    *) PLAY_AMBIENT_CREDENTIALS="invalid-legacy-policy" ;;
  esac
fi
# Sin una politica explicita el preflight falla cerrado, igual que antes del
# cambio de nombre.
PLAY_AMBIENT_CREDENTIALS="${PLAY_AMBIENT_CREDENTIALS:-strict}"
PLAY_VERIFY_WITH_PLAY="${PLAY_VERIFY_WITH_PLAY:-required}"
PLAY_PACKAGE_NAME="${PLAY_PACKAGE_NAME:-com.dowardev.onespend}"
PLAY_TOKEN_URL="${PLAY_TOKEN_URL:-https://oauth2.googleapis.com/token}"
PLAY_PLAY_API_URL="${PLAY_PLAY_API_URL:-https://androidpublisher.googleapis.com/androidpublisher/v3/applications}"
PLAY_NETWORK_TIMEOUT="${PLAY_NETWORK_TIMEOUT:-30}"

# El fallo se reporta en stderr y, en GitHub Actions, tambien como anotacion
# del run: un error que solo existe en el log del paso se pierde de vista.
fail() {
  local message="$*"
  if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
    # Una anotacion es una sola linea, y % / CR tienen su propio escapado.
    printf '::error::%s\n' "$(printf '%s' "$message" | sed -e 's/%/%25/g' -e 's/\r/%0D/g' | tr '\n' ' ')"
  fi
  echo "$script_name: ERROR: $message" >&2
  exit 1
}

warn() {
  echo "$script_name: WARNING: $*" >&2
}

case "$PLAY_PREFLIGHT_SCOPE" in
  full | credentials | bundle) ;;
  *) fail "PLAY_PREFLIGHT_SCOPE must be 'full', 'credentials' or 'bundle', got '$PLAY_PREFLIGHT_SCOPE'" ;;
esac

# La politica de credenciales ambientales es una de tres: un valor mal escrito
# tiene que dar un error de configuracion, no dejar la proteccion en un
# estado que nadie pidio.
case "$PLAY_AMBIENT_CREDENTIALS" in
  warn | strict | off) ;;
  invalid-legacy-policy) fail "PLAY_FORBID_AMBIENT_CREDENTIALS must be '1' or '0', got '${PLAY_FORBID_AMBIENT_CREDENTIALS:-}'" ;;
  *) fail "PLAY_AMBIENT_CREDENTIALS must be 'warn', 'strict' or 'off', got '$PLAY_AMBIENT_CREDENTIALS'" ;;
esac

# La verificacion contra la API de Play es una de dos: un valor mal escrito
# tiene que dar un error de configuracion, no dejar la proteccion apagada.
case "$PLAY_VERIFY_WITH_PLAY" in
  required | off) ;;
  *) fail "PLAY_VERIFY_WITH_PLAY must be 'required' or 'off', got '$PLAY_VERIFY_WITH_PLAY'" ;;
esac

# Normaliza un fingerprint: sin dos puntos, en mayusculas.
normalize_fingerprint() {
  printf '%s' "$1" | tr -d ' :' | tr '[:lower:]' '[:upper:]'
}

# ------------------------------------------------- ambient credentials
# Supply cae en Application Default Credentials cuando no recibe credenciales
# explicitas. Este job siempre le pasa una (SUPPLY_JSON_KEY_DATA), y en el
# codigo de Supply esa credencial explicita tiene precedencia: las
# ambientales no se usan. Por eso la presencia de credenciales ambientales no
# es un error por si sola, sino algo que se reporta (y que en modo 'strict'
# bloquea).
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

# python3 es un requisito duro: sin el no se puede leer el package.json como
# JSON, ni validar el service account, ni deducir el historial publicado. Se
# comprueba una vez, al principio, para que el fallo sea explicito y no un
# error raro mas adelante.
if ! command -v python3 > /dev/null 2>&1; then
  fail "python3 is required to read the package manifest, to validate the Play service account JSON and to read the published version history"
fi

# ----------------------------------------------------------- credenciales
# Esta parte corre en los dos scopes: la credencial que fastlane consume es
# la que tiene que estar atada a la identidad documentada, se valide lo que se
# valide alrededor.
#
# Vive ACIA, antes de la parte de tag y version, por dos razones: el scope
# 'credentials' es el chequeo temprano que corre antes del build nativo, y la
# verificacion contra la API (abajo) tiene que poder subir el piso de
# versionCode publicado.
# El scope 'bundle' NO usa esta parte. Existe para ejercitar el camino de
# release (build nativo, firma con la upload key, preflight del artefacto) en
# cada pull request, sin una tag de release y sin una credencial de Play en el
# repositorio. Lo que un bundle no puede decir sin credencial es si la cuenta
# sirve para publicar, y eso lo responde el scope 'credentials'.
account_email=""
if [ "$PLAY_PREFLIGHT_SCOPE" != "bundle" ]; then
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

  # La clave privada tiene que ser una clave privada usable, no un cuerpo
  # truncado o corrupto: con un cuerpo invalido el upload falla al firmar el
  # JWT, en la API, con un error que no dice cual fue el problema.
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

# ------------------------------------------------ verificacion contra Play
# El chequeo offline de arriba NO prueba que la cuenta este habilitada en
# Google Cloud, que la clave siga siendo la de esa cuenta, ni que la cuenta
# tenga permiso sobre la app. Eso solo se sabe autenticando: se firma un JWT
# con la clave privada, se lo cambia por un access token y con ese token se
# leen los tracks de la app.
#
# La misma llamada devuelve el estado real de la publicacion: el mayor
# versionCode que Play esta sirviendo a los usuarios y, aparte, el mayor
# versionCode que Play tiene reservado en una release que todavia no sirve
# (en draft o detenida). El primero es el piso que ninguna variable del
# repositorio puede garantizar, porque una variable puede quedar vieja y
# nadie se entera; el segundo no es un piso publicado, pero Play no reutiliza
# un versionCode que ya recibio, asi que tampoco se puede publicar con el.
live_published_code=""
reserved_published_code=""
if [ "$PLAY_VERIFY_WITH_PLAY" = "required" ]; then
  if [ "$PLAY_PREFLIGHT_SCOPE" = "bundle" ]; then
    fail "the bundle scope does not authenticate against the Play API: set PLAY_VERIFY_WITH_PLAY=off"
  fi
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
fi

if [ "$PLAY_PREFLIGHT_SCOPE" = "credentials" ]; then
  # Solo la credencial: la parte de tag, version y bundle ya se valido en el
  # preflight completo, y aca lo que importa es la variable exacta que
  # fastlane va a consumir.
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
# La gramatica de las tags vive en un solo archivo, compartido con el gate del
# workflow: si se duplica, el gate y el preflight pueden discrepar.
if ! bash "$script_dir/release-tag.sh" stable "$PLAY_TAG"; then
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
# La forma decimal tiene que ser canonica. Bash lee un numero con ceros a la
# izquierda como octal: un valor como 08300 no es un numero valido en esa
# base, la comparacion con -le o -gt devuelve error y estado falso, y el
# piso se compararia contra nada. Un valor no canonico se rechaza antes de
# comparar, no despues.
if ! printf '%s' "$PLAY_MIN_VERSION_CODE" | grep -Eq '^(0|[1-9][0-9]*)$'; then
  fail "PLAY_MIN_VERSION_CODE must be a decimal number without leading zeros, got '$PLAY_MIN_VERSION_CODE'"
fi

# ---------------------------------------------- piso de versionCode publicado
# La variable manual es una parte del piso, no todo el piso: si el operador
# publica una release y no avanza la variable, el historial del repositorio
# sigue diciendo cual fue el ultimo versionCode realmente publicado. El piso
# efectivo es el mayor de los dos.
#
# Se consideran solo las releases anteriores a la que se esta publicando: la
# release actual todavia no esta publicada, y las posteriores no pueden
# haber salido todavia.
#
# Del historial solo cuentan las tags estables (vX.Y.Z): a Google Play llega
# unicamente una release por tag exacta, y las prereleases (alpha, beta, rc,
# dryrun) van a F-Droid y nunca se publican en Play. Si una prerelease
# contara en el piso, un versionCode valido quedaria bloqueado por una
# release que Google Play nunca vio.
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
    """La gramatica de las tags vive en release-tag.sh.

    Copiarla aqui hacia que las dos copias se separen: el preflight
    contaria en el piso un tag que el gate del workflow no reconoce como
    release (por ejemplo un sufijo que no es alpha, beta, rc ni dryrun), y
    el piso dejaria de ser el piso.

    Del historial de Play se lee el patron de las tags estables: las
    prereleases son releases para F-Droid, pero no llegan a Google Play, y
    su versionCode no puede ser el piso de lo que Play ya publico.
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
    # El patron estable captura los tres numeros de la version.
    try:
        version = tuple(int(part) for part in match.groups()[:3])
    except ValueError:
        continue
    # Solo las releases anteriores: la actual todavia no se publico.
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
        # Mismo fallback que usa el build de Gradle cuando el manifiesto no
        # trae un versionCode explicito.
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

# El estado real de Play manda: es el unico piso que no depende de que
# alguien mantenga una variable al dia. Si el estado vivo ya tiene un
# versionCode mayor, ese es el piso, y una release con un versionCode igual o
# menor se rechaza antes de tocar la API.
#
# Toda la aritmetica es decimal explicita (10#): con un operando que tenga
# ceros a la izquierda bash lo leeria como octal, la comparacion devolveria
# error y estado falso, y el piso no se compararia contra nada.
if [ -n "$live_published_code" ]; then
  if [ "$((10#$live_published_code))" -gt "$((10#$effective_floor))" ]; then
    effective_floor="$live_published_code"
    floor_source="the live state of Google Play"
  else
    floor_source="$floor_source and the live state of Google Play"
  fi
fi

if [ "$((10#$version_code))" -le "$((10#$effective_floor))" ]; then
  fail "versionCode $version_code is not greater than the last published versionCode $effective_floor ($floor_source)"
fi

# Un versionCode que Play ya recibio no se puede volver a usar, y no solo el
# de una release viva: tambien el de una release en draft (todavia no se
# sirve a los usuarios) o detenida (ya no se sirve). Por eso se revisa aparte
# del piso publicado, con su propio mensaje: no es un versionCode publicado,
# pero si esta consumido.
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

# ------------------------------- el bundle y el package.json deben coincidir
# El manifest de un AAB es un protobuf binario (no un XML), asi que se lee
# decodificando sus campos. El versionCode que se sube es el del bundle: si
# el package.json y el bundle no coinciden, se sube otra version que la que
# se cree estar revisando.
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
    """Los atributos de un elemento del manifest (nombre, valor).

    El manifest de un AAB real es un protobuf binario de aapt2. En el bundle
    real los atributos del elemento llegan en el campo 4 y cada atributo
    trae el nombre en el campo 2 y el valor en el 3.

    Se aceptan las otras dos formas conocidas, porque un cambio de esquema
    de aapt2 no puede dejar al preflight sin poder leer el bundle que si es
    valido:
      * los atributos en el campo 3, con nombre en 2 y valor en 3;
      * los atributos en el campo 3, con nombre en 1 y valor en 2 (el schema
        de Resources.proto).
    La forma del bundle real se lee primero: si el nombre se lee mal, el
    preflight falla y no aprueba un bundle equivocado.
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
    """Busca los atributos del manifest en todo el arbol."""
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
# Un campo que no se puede leer no es un campo que coincide: si la
# comparacion se salta, un bundle sin package (o sin version) pasaria el
# control sin haber demostrado que es el de la app que se va a publicar.
if [ -z "$bundle_package_name" ]; then
  fail "the Android App Bundle '$PLAY_AAB_PATH' does not declare a package: the bundle cannot be tied to the app that is going to be published"
fi
# El bundle tiene que ser de la app que se va a publicar: un AAB de otra
# aplicacion llegaria a la API de Play y fallaria ahi, con un error que no
# dice que el problema era el bundle equivocado.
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
