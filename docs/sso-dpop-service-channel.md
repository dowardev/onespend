<!--
SPDX-FileCopyrightText: 2026 DowarDev

SPDX-License-Identifier: AGPL-3.0-only
-->

# SSO: DPoP proof and the service channel

GitHub #47 fixed the `401 DPoP proof required para este token` that broke
every authenticated request of the app. This document records why the fix
has two halves — one in the app, one in the backend — and what each one
needs to keep working.

## The problem

The SSO issues **DPoP-bound access tokens**: every token carries the hash of
a public key (`cnf.jkt`), and the key pair lives in the browser, inside the
SSO client. A request that presents such a token must also present a **DPoP
proof**: a short-lived JWT signed with that private key and bound to the
request.

A server can never produce that proof: the private key never leaves the
device. This is the whole point of the binding — it makes an access token
useless for anyone who steals it.

Two consequences follow, and they shape the fix:

1. **The app has to sign every authenticated request.** A bare
   `Authorization: Bearer <token>` is rejected with a `401`.
2. **The backend cannot ask the SSO who the user is.** Forwarding the user's
   DPoP-bound token to the SSO `GET /me` is a replay of a bound token from a
   server: the SSO answers `401 dpop.incomplete_jwk` and the backend turns
   that into `500 sso_resolve_failed`.

## The app (front)

`front/src/services/dpopProof.ts` builds the proof:

- `buildDpopHtu(url)` returns `scheme://host + pathname`, **without the
  query string**. The server compares the `htu` claim against
  `$request->getSchemeAndHttpHost().$request->getBaseUrl().$request->getPathInfo()`,
  which never carries the query. The published SSO client interceptor signs
  the full URL instead, so it cannot be reused as is.
- `createDpopProofHeader({ method, url, accessToken })` signs the request and
  returns the value of the `DPoP` header, or `null` when no proof can be
  produced.

The signer lives in `SSOClient.dpopService`, which is not part of the public
type surface of `@dowardev/sso-client` (the property is `private` in
TypeScript but present at runtime). The helper reaches it through a narrow
structural cast, the same pattern already reviewed and merged in LifeLine.

Every authenticated call site signs its own request, because the proof
covers the method and the URI:

| File | Requests |
| --- | --- |
| `front/src/services/sync/SyncApiService.ts` | every sync endpoint (`/sync/changes`, `/sync/merge`, `/sync/full`, `/sync/resolve-conflict*`, `/sync/conflicts`, `/sync/active-conflicts`, `/sync/merge-status/{id}`) |
| `front/src/services/attachmentService.ts` | listing, upload, download, delete and batch delete of attachments |
| `front/src/views/suppliers/modals/SupplierFormComponent.vue` | product image download, only when the image is served by our own API |

Two rules keep the signing safe and available:

- **Fail soft.** If the SSO client, the key pair or the signer is not
  available, the request is sent without the `DPoP` header and a warning is
  logged. A missing key must not break the app before the user signs in.
- **Never sign a third-party URL.** The proof hashes the access token, so it
  is only attached to requests that go to our own API.

## The backend (back)

`dowardev/sso-server` 0.2 resolves the roles of a user over a **service
channel**: the backend authenticates itself with `client_credentials` and
asks the SSO for the roles of the user id. There is no `/me` fallback left,
because a `/me` call with a DPoP-bound token can never succeed from a
server.

The channel is mandatory, so the backend needs a service credential:

```dotenv
SSO_CLIENT_ID=onespend-app
SSO_CLIENT_SECRET=<the secret of the client in the SSO>
```

Both variables have to describe the same registration of the SSO. The
`SSO_CLIENT_ID` default of `back/config/sso.php` is the OneSpend client
(`onespend-app`); a deployment that never set the variable used to run as
the client `1`, so it has to set `SSO_CLIENT_ID` explicitly to the client of
its own registration, together with that client's secret.

Without `SSO_CLIENT_SECRET` every role resolution fails with
`SsoConfigurationException` — a deployment fault, reported as such and not
masked by a warm cache. The backend checks the credential at boot (outside `local` and `testing`): it logs the fault as critical instead of refusing to start, so the public routes and the health check keep answering, and the requests that resolve SSO users fail with `503` and the same message. The report is rate limited to one entry per hour: the provider boots on every request, and an unrepeated critical entry would write one line per request and exhaust the log storage of the deployment. A missing `SSO_CLIENT_ID` is reported the same way, naming both variables.

The package requires **PHP 8.3 or newer**, so `back/composer.json` declares
`"php": "^8.3"` and `DEPLOY.md` states the new minimum. CI and the pinned
toolchain already run PHP 8.4.

## What the SSO has to provide

The registration of the client in the SSO (`onespend-app`) must:

- have a secret, and
- allow the `client_credentials` grant.

While it does not, the backend half of this fix cannot run: the requests
reach the app, but the role resolution of the user fails. That part lives in
the SSO repository, not in this one.

## Tests

- `front/tests/unit/dpopProof.spec.ts`: the `htu` drops the query string,
  the `ath` hashes the token without the `Bearer` scheme, and a missing
  client, a missing key pair or a failing signer produce no proof.
- `front/tests/unit/syncApiServiceDpop.spec.ts`: a sync request with a query
  string is signed over the URI without the query, a `POST` is signed with
  its own method, and a request still goes out when no proof can be signed.
- `front/tests/unit/attachmentServiceDpop.spec.ts`: the attachment requests
  carry the `DPoP` header.
