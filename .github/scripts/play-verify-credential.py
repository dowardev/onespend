#!/usr/bin/env python3
"""Verifies the Google Play service account before publishing.

It answers two questions that the preflight could not answer on its own:

  1. Does the credential authenticate?  A JWT is signed with the private
     key of the service account and traded for an access token at the token
     endpoint of Google. A disabled account, an invalid key or a key that
     no longer belongs to the account fail here, with a precise message,
     instead of failing later in the Play API.
  2. Which versionCode is really published?  The tracks of the app are
     read and the status of every release is inspected: only a release
     that Play is serving to users (inProgress, completed) counts as
     published. That is the real floor of the publication: a repository
     variable can go stale, the state of Play does not.

     A release in draft (not served to anyone yet) or halted (not served to
     anyone anymore) is not published, so it is not presented as such.
     Its versionCodes are consumed anyway: Google Play does not reuse a
     versionCode it already received, in any track, not even in a release
     in draft. That is why the script reports both numbers and lets the
     preflight tell one from the other.

The script only uses the standard library. It prints on stdout:

    OK <published_versionCode> <number_of_tracks> <reserved_versionCode>
    PUBLISHED_CODES <versionCode>[,<versionCode>...]

where <published_versionCode> is the highest versionCode of a release that
Play serves to users and <reserved_versionCode> is the highest versionCode of
a release that Play does not serve yet. The second line carries the exact
set of the versionCodes that Play is serving, so that the preflight can tell
an already published build from a build that was never published. On stderr the reason of the failure,
with exit code 1.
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
# Release statuses according to the Play API: only these two are served to
# users (inProgress: to a fraction of users; completed: to all of them).
LIVE_RELEASE_STATUSES = ("inprogress", "completed")
DEFAULT_TOKEN_URL = "https://oauth2.googleapis.com/token"
DEFAULT_PLAY_API_URL = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications"


class ProbeError(Exception):
    """A failure with a message that can be shown to the operator."""


def base64url(raw):
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def sign_rs256(private_key_path, message, openssl):
    """Signs the JWT with the private key (RS256)."""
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
    """Normalizes a versionCode of the API into an integer.

    The API exposes the versionCodes of a release as strings, but a
    variant of the schema can bring them as objects with the versionCode
    field. Both shapes mean the same.
    """
    if isinstance(entry, dict):
        entry = entry.get("versionCode")
    try:
        return int(entry)
    except (TypeError, ValueError):
        return None


def open_edit(token, package_name, play_api_url, timeout):
    """Opens an edit of the app and returns its id.

    In the v3 API the tracks hang from an edit: there is no
    `applications/{packageName}/tracks`, that route answers 404 with an
    HTML page. Reading the tracks there used to make the preflight
    conclude that the service account did not see the app when in reality
    it saw it perfectly. That is why the probe opens an edit first and the
    tracks are read from there.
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
    """Closes the edit. An open edit blocks the following edits."""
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
        pass  # the edit expires on its own: it is not a failure of the probe


def fetch_release_state(token, package_name, play_api_url, timeout):
    """Returns (tracks, live_codes, reserved_codes).

    live_codes: versionCodes of the releases that Play is serving to users
    (inProgress, completed).
    reserved_codes: versionCodes of the releases that are not served to
    users: in draft they were not served yet, in halted they are not served
    anymore.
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
        # The exact set of the versionCodes that Play is serving: the
        # maximum alone cannot tell an already published build from a
        # build that was never published, because a later release can
        # already be live while the candidate is not.
        print("PUBLISHED_CODES %s" % ",".join(str(code) for code in sorted(live_codes)))
        return 0
    finally:
        if key_file and os.path.exists(key_file):
            try:
                os.remove(key_file)
            except OSError:
                pass


if __name__ == "__main__":
    sys.exit(main())
