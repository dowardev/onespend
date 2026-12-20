#!/usr/bin/env python3
"""Verifica el service account de Google Play antes de publicar.

Responde a dos preguntas que el preflight no podia responder por si solo:

  1. ¿La credencial autentica?  Se firma un JWT con la clave privada del
     service account y se lo cambia por un access token en el endpoint de
     tokens de Google. Una cuenta deshabilitada, una clave invalida o una
     clave que ya no corresponde a la cuenta fallan aca, con un mensaje
     preciso, en vez de fallar mas tarde en la API de Play.
  2. ¿Que versionCode esta publicado de verdad?  Se leen los tracks de la
     app y se mira el estado de cada release: solo una release que Play
     esta sirviendo a los usuarios (inProgress, completed) cuenta como
     publicada. Ese es el piso real de la publicacion: una variable del
     repositorio puede quedar vieja, el estado de Play no.

     Una release en draft (aun no se sirve a nadie) o detenida (halted, ya no
     se sirve a nadie) no esta publicada, asi que no se presenta como tal.
     Sus versionCodes estan igual consumidos: Google Play no reutiliza un
     versionCode que ya recibio, en ningun track, ni siquiera en una release
     en draft. Por eso el script informa los dos numeros y deja que el
     preflight distinga uno del otro.

El script solo usa la biblioteca estandar. Imprime en stdout:

    OK <versionCode_publicado> <cantidad_de_tracks> <versionCode_reservado>

donde <versionCode_publicado> es el mayor versionCode de una release que Play
sirve a los usuarios y <versionCode_reservado> es el mayor versionCode de una
release que Play todavia no sirve. En stderr el motivo del fallo, con codigo
de salida 1.
"""

import argparse
import base64
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

SCOPE = "https://www.googleapis.com/auth/androidpublisher"
# Estados de una release segun la API de Play: solo estas dos se sirven a los
# usuarios (inProgress: a una fraccion de usuarios; completed: a todos).
LIVE_RELEASE_STATUSES = ("inprogress", "completed")
DEFAULT_TOKEN_URL = "https://oauth2.googleapis.com/token"
DEFAULT_PLAY_API_URL = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications"


class ProbeError(Exception):
    """Un fallo con un mensaje que se puede mostrar al operador."""


def base64url(raw):
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def sign_rs256(private_key_path, message, openssl):
    """Firma el JWT con la clave privada (RS256)."""
    process = subprocess.run(
        [openssl, "dgst", "-sha256", "-sign", private_key_path],
        input=message.encode("ascii"),
        capture_output=True,
        check=False,
    )
    if process.returncode != 0:
        detail = process.stderr.decode("utf-8", "replace").strip().splitlines()
        raise ProbeError(
            "the private key of the service account could not sign the request (openssl: %s)"
            % (detail[0] if detail else "no output")
        )
    return process.stdout


def build_assertion(client_email, private_key_path, token_url, openssl):
    now = int(time.time())
    header = {"alg": "RS256", "typ": "JWT"}
    payload = {
        "iss": client_email,
        "scope": SCOPE,
        "aud": token_url,
        "iat": now,
        "exp": now + 3600,
    }
    signing_input = "%s.%s" % (
        base64url(json.dumps(header, separators=(",", ":")).encode("utf-8")),
        base64url(json.dumps(payload, separators=(",", ":")).encode("utf-8")),
    )
    signature = base64url(sign_rs256(private_key_path, signing_input, openssl))
    return "%s.%s" % (signing_input, signature)


def request_json(url, method="GET", data=None, headers=None, timeout=30):
    request = urllib.request.Request(url, data=data, method=method, headers=headers or {})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            payload = response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as error:
        detail = error.read().decode("utf-8", "replace").strip()
        raise ProbeError("HTTP %s: %s" % (error.code, detail[:300]))
    except urllib.error.URLError as error:
        raise ProbeError("could not reach %s: %s" % (url, error.reason))
    try:
        return json.loads(payload)
    except ValueError as error:
        raise ProbeError("the response of %s is not JSON: %s" % (url, error))


def fetch_access_token(client_email, private_key_path, token_url, timeout, openssl):
    assertion = build_assertion(client_email, private_key_path, token_url, openssl)
    body = urllib.parse.urlencode(
        {
            "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
            "assertion": assertion,
        }
    ).encode("ascii")
    response = request_json(
        token_url,
        method="POST",
        data=body,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        timeout=timeout,
    )
    token = response.get("access_token")
    if not token:
        raise ProbeError("the token response has no access_token")
    return token


def version_code_of(entry):
    """Normaliza un versionCode de la API a entero.

    La API expone los versionCodes de una release como strings, pero una
    variante del esquema puede traerlos como objetos con el campo
    versionCode. Las dos formas valen lo mismo.
    """
    if isinstance(entry, dict):
        entry = entry.get("versionCode")
    try:
        return int(entry)
    except (TypeError, ValueError):
        return None


def open_edit(token, package_name, play_api_url, timeout):
    """Abre un edit de la app y devuelve su id.

    En la API v3 los tracks cuelgan de un edit: no existe un
    `applications/{packageName}/tracks`, esa ruta responde 404 con una pagina
    HTML. Leer los tracks por ahi hacia creer que la service account no
    veia la app cuando en realidad la veia perfecto. Por eso el probe abre
    un edit primero y los tracks se leen de ahi.
    """
    url = "%s/%s/edits" % (play_api_url.rstrip("/"), urllib.parse.quote(package_name))
    try:
        response = request_json(
            url,
            method="POST",
            data=b"{}",
            headers={
                "Authorization": "Bearer %s" % token,
                "Content-Type": "application/json",
            },
            timeout=timeout,
        )
    except ProbeError as error:
        raise ProbeError(
            "the service account cannot open an edit on the app %s, so it has no access to it: %s"
            % (package_name, error)
        )
    edit_id = response.get("id")
    if not edit_id:
        raise ProbeError(
            "the Play API did not return an edit id for the app %s: %s"
            % (package_name, json.dumps(response)[:300])
        )
    return edit_id


def close_edit(token, package_name, play_api_url, edit_id, timeout):
    """Cierra el edit. Un edit abierto bloquea los edits siguientes."""
    url = "%s/%s/edits/%s" % (
        play_api_url.rstrip("/"),
        urllib.parse.quote(package_name),
        edit_id,
    )
    request = urllib.request.Request(
        url, method="DELETE", headers={"Authorization": "Bearer %s" % token}
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout):
            pass
    except Exception:
        pass  # el edit expira solo: no es un fallo del probe


def fetch_release_state(token, package_name, play_api_url, timeout):
    """Devuelve (tracks, codes_vivos, codes_reservados).

    codes_vivos: versionCodes de releases que Play esta sirviendo a los
    usuarios (inProgress, completed).
    codes_reservados: versionCodes de releases que no se sirven a los
    usuarios: en draft todavia no se servieron, en halted ya no se sirven.
    """
    edit_id = open_edit(token, package_name, play_api_url, timeout)
    try:
        url = "%s/%s/edits/%s/tracks" % (
            play_api_url.rstrip("/"),
            urllib.parse.quote(package_name),
            edit_id,
        )
        response = request_json(
            url, headers={"Authorization": "Bearer %s" % token}, timeout=timeout
        )
    finally:
        close_edit(token, package_name, play_api_url, edit_id, timeout)
    tracks = response.get("tracks") or []
    live_codes = []
    reserved_codes = []
    for track in tracks:
        for release in track.get("releases") or []:
            status = str(release.get("status") or "").strip().lower()
            for entry in release.get("versionCodes") or []:
                number = version_code_of(entry)
                if number is None:
                    continue
                if status in LIVE_RELEASE_STATUSES:
                    live_codes.append(number)
                else:
                    reserved_codes.append(number)
    return tracks, live_codes, reserved_codes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--service-account-file", required=True)
    parser.add_argument("--package-name", required=True)
    parser.add_argument("--token-url", default=DEFAULT_TOKEN_URL)
    parser.add_argument("--play-api-url", default=DEFAULT_PLAY_API_URL)
    parser.add_argument("--timeout", type=int, default=30)
    parser.add_argument("--openssl", default="openssl")
    arguments = parser.parse_args()

    try:
        with open(arguments.service_account_file, encoding="utf-8") as handle:
            account = json.load(handle)
    except Exception as error:
        print("the service account JSON could not be read: %s" % error, file=sys.stderr)
        return 1

    client_email = account.get("client_email") or ""
    private_key = account.get("private_key") or ""
    if not client_email:
        print("the service account JSON has no client_email", file=sys.stderr)
        return 1
    if not private_key:
        print("the service account JSON has no private_key", file=sys.stderr)
        return 1

    key_file = None
    try:
        handle, key_file = tempfile.mkstemp(prefix="play-service-account-", suffix=".key")
        os.fchmod(handle, 0o600)
        with os.fdopen(handle, "w", encoding="utf-8") as key_handle:
            key_handle.write(private_key)

        try:
            token = fetch_access_token(
                client_email, key_file, arguments.token_url, arguments.timeout, arguments.openssl
            )
        except ProbeError as error:
            print(
                "the service account %s could not authenticate against Google: %s" % (client_email, error),
                file=sys.stderr,
            )
            return 1

        try:
            tracks, live_codes, reserved_codes = fetch_release_state(
                token, arguments.package_name, arguments.play_api_url, arguments.timeout
            )
        except ProbeError as error:
            print(
                "the service account %s authenticated but could not read the app %s: %s"
                % (client_email, arguments.package_name, error),
                file=sys.stderr,
            )
            return 1

        live = max(live_codes) if live_codes else 0
        reserved = max(reserved_codes) if reserved_codes else 0
        print("OK %d %d %d" % (live, len(tracks), reserved))
        return 0
    finally:
        if key_file and os.path.exists(key_file):
            try:
                os.remove(key_file)
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main())
