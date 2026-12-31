<!--
SPDX-FileCopyrightText: 2026 DowarDev

SPDX-License-Identifier: AGPL-3.0-only
-->

# Deployment Guide

This guide covers deploying OneSpend on shared Apache hosting with SSH support.

> **Note:** Deployment can be done **manually** (SSH, documented here)
> or **automatically** via GitHub Actions with tags (see section 9).

---

## 1. Prerequisites

- [mise](https://mise.jdx.dev/) (recommended): the toolchain is pinned per
  project with `mise install` — PHP 8.4 (`back/mise.toml`), Node 26 and
  Java 21 (`front/mise.toml`)
- PHP 8.3+ (8.4 is the pinned version) — `dowardev/sso-server` 0.2 requires PHP 8.3 or newer
- Composer
- Node.js 20+
- pnpm
- MariaDB/MySQL (provided by hosting)
- Apache with mod_rewrite
- SSH access
- Cron

---

## 2. SSO Authentication

OneSpend uses an external SSO server for authentication
([source code](https://github.com/dowardev/sso)).
You must set up the SSO server first, then configure the apps.

### Configure the SSO Server

1. Log into the SSO admin panel
2. Register OneSpend as a new application:
   - **Client ID:** pick a name (e.g. `onespend-app`)
   - **Redirect URIs:** `https://app.yourdomain.com/callback`
   - **Client Secret:** auto-generated

### Auth Flow

1. Frontend redirects the user to the SSO login page
2. SSO returns a signed JWT after successful login
3. Backend verifies the JWT via `sso.auth` middleware
4. Protected routes use `sso.auth` and `sso.user`
   from the `tu-org/sso-server` package

---

## 3. Backend Deployment

### 1. Install Dependencies

```bash
cd back
composer install --no-dev --optimize-autoloader
```

> `--no-dev` skips dev packages (tests, linters).
> `--optimize-autoloader` generates an optimized class map
> for better performance.

### 2. Configure Environment

Create `back/.env` from the example:

```bash
cp .env.example .env
php artisan key:generate
```

Edit the following variables in `.env`:

<!-- markdownlint-disable MD013 -->
| Variable           | Description            | Example                          |
| ------------------ | ---------------------- | -------------------------------- |
| `APP_ENV`          | Environment            | `production`                     |
| `APP_DEBUG`        | Debug mode             | `false`                          |
| `APP_URL`          | Backend URL            | `https://api.yourdomain.com`     |
| `DB_HOST`          | MySQL host             | `[provider_host]`                |
| `DB_PORT`          | MySQL port             | `3306`                           |
| `DB_DATABASE`      | Database name          | `[db_name]`                      |
| `DB_USERNAME`      | Database user          | `[db_user]`                      |
| `DB_PASSWORD`      | Database password      | `[db_password]`                  |
| `SESSION_DRIVER`   | Session driver         | `database`                       |
| `MAIL_MAILER`      | Mail driver            | `smtp`                           |
| `MAIL_HOST`        | SMTP server            | `smtp.yourdomain.com`            |
| `MAIL_PORT`        | SMTP port              | `587`                            |
| `MAIL_USERNAME`    | SMTP user              | `[email]`                        |
| `MAIL_PASSWORD`    | SMTP password          | `[password]`                     |
| `MAIL_FROM_ADDRESS`| Sender email           | `noreply@yourdomain.com`         |
| `SSO_URL`          | SSO Server API URL     | `https://sso.yourdomain.com/api` |
| `SSO_JWT_ISSUER`   | JWT issuer             | `https://sso.yourdomain.com`     |
| `SSO_CLIENT_ID`    | Your SSO client ID     | `[your_client_id]`               |
| `SSO_CLIENT_SECRET`| Your SSO client secret | `[your_client_secret]`           |
| `FRONTEND_URL`     | Frontend URL (CORS)    | `https://app.yourdomain.com`     |
| `QUEUE_CONNECTION` | Queue driver           | `sync`                           |
<!-- markdownlint-enable MD013 -->

> See [section 2](#2-sso-authentication) to obtain SSO credentials.

The Android app needs its **own** SSO client: the server matches `redirect_url`
exactly and a client stores a single value, so the web client (https callback)
cannot authorise the app (custom scheme). `pnpm run build:native` reads
`SSO_CLIENT_ID_NATIVE`; the web build keeps using `VITE_SSO_CLIENT_ID`.
>
> **Queue:** OneSpend uses a queue for background sync tasks.
> In production, set `QUEUE_CONNECTION=sync` in your `.env`.
> This runs jobs immediately (no worker process needed).
> No extra setup required beyond this variable.

### 3. Upload Files

Upload the `back/` folder to your hosting. Typical path:

- `/home/[user]/onespend/back/`

### 4. Run Migrations & Cache

```bash
php artisan migrate --force
php artisan config:cache
php artisan route:cache
php artisan view:cache
php artisan storage:link
```

> `--force` disables the interactive prompt.
> Required for automated / CI deployments.

---

## 4. Frontend Deployment

### 1. Configure Environment

Create `front/.env.production` from the example:

```bash
cp .env.production.example .env.production
```

<!-- markdownlint-disable MD013 -->
| Variable                | Description            | Example                          |
| ----------------------- | ---------------------- | -------------------------------- |
| `VITE_API_URL`          | Laravel backend URL    | `https://api.yourdomain.com`     |
| `VITE_SSO_URL`          | SSO Server API URL     | `https://sso.yourdomain.com/api` |
| `VITE_SSO_FRONTEND_URL` | SSO frontend URL       | `https://sso.yourdomain.com`     |
| `VITE_SSO_CLIENT_ID`    | Your SSO client ID     | `[your_client_id]`               |
| `SSO_CLIENT_ID_NATIVE`  | SSO client for the Android app build (see [front/ANDROID.md](front/ANDROID.md)) | `onespend-android` |
| `VITE_DEV_BYPASS_AUTH`  | Dev/e2e only: skips the SSO login and enters the app as a test user. Never set it in a production build. | `true` (dev and e2e only) |
| `VITE_E2E`              | Dev/e2e only: removes the fixed dev-mode banner that would otherwise swallow clicks in Playwright. | `true` (dev and e2e only) |

> The two last variables are set by the e2e runner itself
> (`front/playwright.config.ts`); a local `pnpm run dev` can set them to
> reach the app without an SSO round trip.
<!-- markdownlint-enable MD013 -->

> See [section 2](#2-sso-authentication) to obtain SSO credentials.

### `VITE_API_URL` is overridable from the in-app **Conexiones** menu

`VITE_API_URL` is baked into the bundle as the **placeholder** the app
shows on the **Conexiones** screen (Settings → Conexiones, route
`/settings/connections`). Sync is opt-in:

1. The user opens **Ajustes → Conexiones** and flips the **Sincronización** toggle on.
2. The app shows the URL field pre-filled with the value of
   `VITE_API_URL` from the build. The user can paste any other URL
   (their own backend, a staging instance, a friend's self-hosted
   server) and tap save.
3. The app then makes HTTP requests to the URL the user actually
   entered, not the bundled one.

Implication for deploys: you do **not** need to rebuild the APK / web
bundle every time the backend moves or a new user wants a different
server. Ship a build with any reachable URL (or your prod one), and
let the user override it from the menu. An empty `VITE_API_URL` is
also valid — it produces an empty placeholder, and the user must
paste a URL before sync can start.

The default UI language (Spanish) and the user-facing language
selector (Menu → Idioma) are not driven by an env var on purpose;
see [Languages (i18n)](#4-languages-i18n) below for how to add a
locale or change the default.

### 2. Build for Production

```bash
cd front
pnpm install --frozen-lockfile
pnpm run build
```

### 3. Upload Frontend Files

Upload `front/dist/` to the hosting public directory:

- `/home/[user]/public_html/`

#### The CI build and the SSO settings

The pipeline builds the frontend with `pnpm run build`, and Vite bakes the
`VITE_*` values into the bundle at build time. The CI job reads them from
the **repository variables** (`VITE_API_URL`, `VITE_SSO_URL`,
`VITE_SSO_FRONTEND_URL`, `VITE_SSO_CLIENT_ID`) — they are public
identifiers, not secrets, so they are variables and not secrets.

If they are not set, the bundle ships with no login server: the app still
starts and shows the login screen, but nobody can sign in. The
self-hosted path (building with your own `front/.env.production` and
uploading `front/dist/` by hand) keeps working exactly as before.

### Mobile (Android)

Android APK/AAB builds are documented in [front/ANDROID.md](front/ANDROID.md).
They are produced from the terminal with Gradle and Capacitor — no Android
Studio required.

### 4. Languages (i18n)

The UI is wrapped for **Spanish** (default) and **English** via
`vue-i18n` 9. The locale files live at `front/src/locales/{es,en}.json`
and the configuration is `front/src/i18n.ts`. The user can switch the
active language from **Menu → Idioma** in the side menu; the choice is
persisted in `configDb` and rehydrated before the first paint, so a
reload lands on the user's preferred language. The financial glossary
popover and the income-statement section labels follow the active
locale as well.

**System locale fallback** (first install / no user override yet): the
app calls `detectSystemLocale()` in `front/src/i18n.ts` on the very
first launch, which reads `navigator.language` and returns `es` if
the browser/device reports any `es-*` locale, `en` otherwise
(F-Droid reviewer's policy: Spanish native speakers keep Spanish,
everyone else gets English). The detected value is then persisted in
`configDb` the same way an explicit user choice is, so subsequent
launches use the persisted value and `navigator.language` is no
longer consulted unless the user clears the override. There is no
env var to disable this detection — the fallback is part of the
product behaviour, not a deploy switch.

To add a third locale (e.g. Portuguese):

1. Create `front/src/locales/pt.json` with the same key tree as
   `es.json` (English fallback covers any missing key via
   `fallbackLocale` in `i18n.ts`).
2. Register the locale in `front/src/i18n.ts`: add the import at the
   top, add the entry to the `messages` object, and (if you want a
   non-Spanish default) update `detectSystemLocale()` and the
   `defaultLocale` / `fallbackLocale` options of `createI18n` so the
   first-launch heuristic and the persistence path still work.
3. Add the `Idioma` / `Português` entry in `MainMenu.vue` so the user
   can pick it from the side menu.
4. Regenerate `en.json` / `pt.json` translations with `lingo.dev run`
   (see `front/i18n.json` and the `LINGO_API_KEY` env var) so the
   per-locale strings stay in sync.

The default locale (currently Spanish) is set by `defaultLocale` in
`front/src/i18n.ts`. For an English-first audience, change it to `'en'`
and rebuild — no env var is read for this on purpose so the choice is
explicit in the source.

---

## 5. Apache Configuration

### .htaccess (SPA fallback)

Make sure `.htaccess` in `public_html/` contains:

```apache
RewriteEngine On
RewriteCond %{REQUEST_FILENAME} !-f
RewriteCond %{REQUEST_FILENAME} !-d
RewriteRule . /index.html [L]
```

**Note:** In shared hosting, configure subdomains (`app.yourdomain.com`, `api.yourdomain.com`) through your hosting panel. The provider sets up the corresponding VirtualHost automatically.

---

## 6. SSL

Enable HTTPS through your hosting control panel
(most providers offer free Let's Encrypt certificates)
or configure your SSL certificate manually.

After enabling SSL, update `.env` files to use `https://`.

---

## 7. Cron

OneSpend uses Laravel's scheduler for scheduled tasks. The schedule is
defined in `back/routes/console.php`:

- Data cleanup: daily 3:00 AM
- Sync monitor: every 10 minutes

Add this line in your hosting cron panel:

<!-- markdownlint-disable MD013 -->
```bash
* * * * * cd /home/user/onespend/back && php artisan schedule:run >> /dev/null 2>&1
```
<!-- markdownlint-enable MD013 -->

> Without cron the app still works. You only lose
> auto-cleanup and sync monitoring. Async merges
> execute synchronously via `QUEUE_CONNECTION=sync`.

---

## 8. Deployment Checklist

- [ ] Backend files uploaded to hosting
- [ ] Frontend built and uploaded to public directory
- [ ] Database created and migrations executed
- [ ] Environment variables configured for production
- [ ] SSO server set up and credentials obtained
- [ ] SSO URLs updated to production
- [ ] SSL/HTTPS enabled
- [ ] Cron configured for `schedule:run`
- [ ] `QUEUE_CONNECTION=sync` configured
- [ ] Rewrite rules working (SPA + API)
- [ ] Authentication flow tested
- [ ] Application logs verified

---

## 9. GitHub Actions

See `.github/workflows/ci.yml` in the project root.
Pipeline triggers automatically on tags matching
`vX.Y.Z`, `vX.Y.Z-alpha.N`, `vX.Y.Z-beta.N`, `vX.Y.Z-rc.N`, or `vX.Y.Z-dryrun.N`.

### Required secrets and variables

`SSH_PRIVATE_KEY` and `SSH_KNOWN_HOSTS` are repository **secrets**
(Settings > Secrets and variables > Actions); the rest are repository
**variables** (Settings > Secrets and variables > Actions > Variables).

<!-- markdownlint-disable MD013 -->
| Variable              | Description              | Example                        |
| --------------------- | ------------------------ | ------------------------------ |
| `SSH_PRIVATE_KEY`     | Server SSH private key (secret) | `[ssh_private_key]`     |
| `SSH_KNOWN_HOSTS`     | Known hosts entry for the server (secret) | `[known_hosts]`    |
| `SSH_HOST`            | Server host              | `yourdomain.com`               |
| `SSH_PORT`            | SSH port                 | `[ssh_port]`                   |
| `SSH_USER`            | SSH user                 | `your-user`                    |
| `DEPLOY_PATH_BACKEND` | Backend path on server   | `/home/user/onespend/back`     |
| `DEPLOY_PATH_FRONTEND`| Frontend path on server  | `/home/user/public_html`       |
| `VITE_API_URL`        | Frontend API URL (consumed directly by Vite build) | `https://api.yourdomain.com`   |
| `VITE_SSO_URL`        | SSO API URL (consumed directly by Vite build) | `https://auth.yourdomain.com/api` |
| `VITE_SSO_FRONTEND_URL` | SSO UI URL (consumed directly by Vite build) | `https://auth.yourdomain.com` |
| `VITE_SSO_CLIENT_ID`  | SSO client id (consumed directly by Vite build) | `onespend-app` |

> `VITE_API_URL` is a placeholder shown on **Ajustes → Conexiones** in
> the app. The user can override it from the in-app menu at any time
> without a rebuild. See [Frontend Deployment](#4-frontend-deployment).
<!-- markdownlint-enable MD013 -->

### Trigger

```bash
git tag -a v1.0.0 -m "Release 1.0.0"
git push origin v1.0.0
```

### Validation deploys (dryrun)

Use `dryrun` tags to validate CI/CD changes end to end (lint, test, build, deploy)
without publishing a release.

```bash
git tag -a v0.0.0-dryrun.1 -m "dryrun: validate CI changes against server"
git push origin v0.0.0-dryrun.1
```

Watch the workflow run in GitHub (Actions). When it finishes successfully,
remove the tag:

```bash
git tag -d v0.0.0-dryrun.1
git push origin :refs/tags/v0.0.0-dryrun.1
```

All other tags are ignored by the pipeline.

### SSH key preflight

Before anything is built, the `ssh_preflight` job checks that the deploy key
is actually authorized on the server: the secret is not empty, it is a valid
private key, and the host accepts it. A missing or unauthorized key fails in
seconds with a message that says what to do, instead of failing at the end of
the deploy.

To authorize it, add the **public** key of `SSH_PRIVATE_KEY` to the hosting
panel (SSH keys of the deploy user) and make sure `SSH_KNOWN_HOSTS` holds the
matching host key entry.

The check lives in `.github/scripts/ssh-preflight.sh` and it tells apart the
three ways it can fail, because each one needs a different fix:

| Message | What it means | What to do |
| --- | --- | --- |
| `the deploy key secret is empty` | `SSH_PRIVATE_KEY` is not set | Set the secret |
| `the deploy key secret does not hold a valid private key` | The secret is not a valid private key | Replace the secret with the real key |
| `the deploy key is not authorized on ...` | The server rejected the key (`Permission denied (publickey)`) | Add the public key in the hosting panel (SSH Keys) |
| `the host key of ... does not match the known_hosts entry` | The server host key changed | Update `SSH_KNOWN_HOSTS` |
| `the deploy host ... did not answer after 3 attempts` | The server did not answer (network or host down) | Retry the release; the check already retries three times on its own |

The script is covered by `.github/scripts/ssh-preflight.test.sh`, which runs on
every workflow run, pull requests and releases, in the `workflow_scripts` job: it replaces `ssh` with a stub
that reproduces each failure and asserts the message, the retry count and the
exit code.

### Post-deploy smoke check

After the deploy, the `post_deploy_smoke` job checks that what was published
actually answers. It asserts only the services the deployment declared: a
service with no URL is reported as skipped instead of failing the release.

| Service | Check | When it is skipped |
| --- | --- | --- |
| SSO | `GET {VITE_SSO_URL}/settings/public` (read-only route) | `VITE_SSO_URL` is empty |
| Backend | `GET {VITE_API_URL}/up` (health route) | `VITE_API_URL` is empty |
| Web | `GET {VITE_APP_URL}/` (public root) | `VITE_APP_URL` is empty |

The backend health route lives **outside** the `/api` prefix: a base URL that
ends with `/api` has that suffix removed before the `/up` path is appended.
With `VITE_API_URL=https://api.example.com/api` the real request is
`https://api.example.com/up`.

The SSO is probed on a read-only route: the check never writes data on the
server. The published bundle is inspected too, to confirm that it carries the
URL of the SSO it was built for.

The probes do not accept any transport: only the scheme the deployment
declared (a plain `http` URL may be upgraded to `https`, never downgraded),
with a TLS 1.2 floor and up to three redirects. Every candidate is retried on
its own: a `404` is a configuration error and is probed once, even when
another candidate of the same service has to be retried. The text that comes
from outside — the stderr of the probe or of `tar` — is sanitized before it
enters a `::error::` annotation, so it cannot become another workflow
command. The members of the bundle are listed before it is extracted: a
member with an absolute path or with `..` is refused.

A service that does not answer stops the promotion: both publication jobs
depend on the smoke check — `android_release`, which publishes the release,
and `android_play_publish`, which uploads the AAB to the Play open testing
track — so a failed check keeps either publication from happening. Only
`android_play_publish` reads the result of the check in its own condition:
it accepts the two results that do not block it, `success` (the check ran
and the declared services answered) and `skipped` (the check did not run:
the tag is not a release on main, so there was no deployment to verify), and
it never accepts `failure`. `android_release` does not read the result: it
declares the check in `needs`, so it publishes only when the check succeeded,
and a check that was skipped or that failed leaves the release unpublished.
The check does **not** roll back:
undoing the deploy stays a manual decision, through the `rollback_backend`
and `rollback_frontend` jobs.

The check also sees how the deploy jobs ended. When a deployment failed, the
services that answer are the ones of the previous release, so the check
stops instead of certifying a release that never landed. A deploy job that
did not run stops the check for the same reason: the release was not
deployed, and the services that answer are the ones of the previous
release. The exception is a deployment that published no declared service:
the services are optional, so a release that declares none of them has
nothing of that deployment to certify, and the check reports it as skipped
instead of failing the release. A deployment that did publish a declared
service always has to have run.

The check lives in `.github/scripts/post-deploy-smoke.sh` and it is covered by
`.github/scripts/post-deploy-smoke.test.sh` (51 cases), which runs on every
workflow run, pull requests and releases, in the `workflow_scripts` job.

The web probe needs a repository variable: `VITE_APP_URL` holds the public URL
of the deployed web (`https://onespend.dowar.xyz`). While it is empty the web
is reported as skipped, like the other services; when it is set, a published
frontend that does not answer stops the promotion too.

### Google Play Store publishing (open testing)

The `android_play_publish` job publishes the Android App Bundle to **Google
Play**, in the **open testing** track. It is a separate job from the server
deploy: it builds its own AAB (the bundle must be signed in the runner, so it
cannot reuse the frontend artifact) and it uploads with `fastlane supply`.

**When it runs**

<!-- markdownlint-disable MD013 -->
| Tag | Result |
| --- | --- |
| `vX.Y.Z` (exact) | Runs. `release_gate` marks it as `stable_release` and the job uploads to Play. |
| `vX.Y.Z-alpha.N`, `vX.Y.Z-beta.N`, `vX.Y.Z-rc.N`, `vX.Y.Z-dryrun.N` | Does not run. Prereleases go to F-Droid only; Play accepts one release per version. |
| Any branch or pull request | Does not run. |
<!-- markdownlint-enable MD013 -->

The job uses `environment: production`, whose protection requires a review by
`towardev`. **Nobody publishes without approving that review first** — the
approval is the human gate, and it happens before the upload, not after.

**Scope of a release tag**

A stable tag drives three jobs: `backend_deploy`, `frontend_deploy` and
`android_play_publish`. The two server/web deploys only run when the tagged
commit is already integrated into the default branch: `release_gate` asks the
GitHub API whether the tagged commit is contained in `main` and publishes the
answer as its `on_main` output, and both deploy jobs require it.

That gate is what makes a Play-only test possible. A tag cut from a feature
branch publishes the Android bundle to the open testing track and leaves the
server and the web untouched. A tag cut from `main` deploys everything, as
before.

> A Play-only tag still consumes a `versionCode`: Play never releases it, so
> the next build of that line has to use a higher one.

That protection is a repository setting, not something the workflow file can
enforce: if the `production` environment has no required reviewer, a release
tag would upload to Play unattended. Check it with:

```bash
gh api repos/dowardev/oneSpend/environments/production \
  --jq '.protection_rules'
```

The rule has to be a "Required reviewers" rule with `towardev` in it.

**What it does, in order**

1. Checks out the tag (with the full history and the tags), installs JDK 21,
   Node 26, pnpm 11, the Android SDK (platform 36, build-tools 35.0.0) and
   Fastlane.
2. Builds the web assets with `pnpm run build:native`. This requires the
   variable `SSO_CLIENT_ID_NATIVE`: the native client id is **not** the web
   one, and the build fails fast if it is missing instead of silently shipping
   the web client id.
3. Syncs Capacitor and restores the upload keystore from the environment secret `PLAY_KEYSTORE_BASE64` into the runner's temporary directory, outside the repository.
   repository. The keystore is restored **after** the build scripts run, so
   no build script can read it, and it is deleted right after the signing.
4. Runs `./gradlew bundleRelease` with the signing material, then deletes it.
5. Runs the Play preflight (see below).
6. Re-validates the credential that fastlane is about to consume and uploads
   the AAB with `fastlane supply --track beta --release_status completed`.
   Only the bundle is uploaded: the store listing metadata and the release
   notes are left alone (see below).
7. If the `versionCode` of the tag is already published in Play, the upload
   is **skipped**: the preflight reports it, the release notes are not
   uploaded and the upload step does not run. The job still ends green, so a
   re-run of a tag whose release is already in Play does not break the
   pipeline. The rest of the release (the server, the web, the GitHub
   release) is not affected: only the Play upload is skipped.

Fastlane is installed before the build on purpose: if Ruby or the gem cannot
be installed, the job fails in the first minutes instead of spending the
whole build compiling a bundle that could not be uploaded.

**Track mapping** (Fastlane Supply / Play API names)

| Supply track | Play Console track |
| --- | --- |
| `production` | Production |
| `beta` | Open testing |
| `alpha` | Closed testing |
| `internal` | Internal testing |

The job hardcodes `beta`. Supply's default is `production`, so the track is
always explicit.

**Promotion to production is manual.** The job only touches open testing. The
promotion to production is done by hand in Play Console, and it is reviewed
like any other release decision. There is no automated path to production.

**Required secrets** (the Play ones are **environment** secrets of
`production`, the CI ones are repository secrets)

<!-- markdownlint-disable MD013 -->
| Secret | Scope | What it is |
| --- | --- | --- |
| `PLAY_SERVICE_ACCOUNT_JSON` | environment `production` | The JSON key of a Google Cloud service account with access to Play Console. Passed to `fastlane supply` through the environment, never as a command-line argument, so it does not end up in the process list. |
| `PLAY_KEYSTORE_BASE64` | environment `production` | The upload keystore, base64-encoded (`base64 -w0 <keystore>`). Only the job that publishes can read it: a repository secret is readable by any job of any ref, including the jobs that run on a pull request. |
| `PLAY_KEYSTORE_PASSWORD` | environment `production` | The password of that keystore. |
| `CI_KEYSTORE_BASE64` | repository | A throwaway keystore to sign the bundle that CI builds in a pull request. It is **not** the upload key: Play would reject it. |
| `CI_KEYSTORE_PASSWORD` | repository | The password of that throwaway keystore. |
<!-- markdownlint-enable MD013 -->

**Required variables** (Settings > Secrets and variables > Actions > Variables)

<!-- markdownlint-disable MD013 -->
| Variable | What it is |
| --- | --- |
| `SSO_CLIENT_ID_NATIVE` | The SSO client id registered for the custom-scheme redirect `com.dowardev.onespend://auth/callback`. |
| `PLAY_KEY_ALIAS` | The alias inside the upload keystore. |
| `PLAY_CI_KEY_ALIAS` | The alias inside the throwaway CI keystore. |
| `PLAY_CI_KEY_SHA1` | Expected SHA-1 fingerprint of the CI signing certificate. The preflight of the pull request job compares it against the signer of the AAB it builds. |
| `PLAY_CI_KEY_SHA256` | Expected SHA-256 fingerprint of the CI signing certificate (optional, same check). |
| `PLAY_UPLOAD_KEY_SHA1` | Expected SHA-1 fingerprint of the upload certificate. The preflight compares it against the signer of the built AAB. |
| `PLAY_UPLOAD_KEY_SHA256` | Expected SHA-256 fingerprint of the upload certificate (optional, same check). |
| `PLAY_MIN_VERSION_CODE` | The last `versionCode` already published. The build must be strictly greater; Play rejects anything lower. It is one of the three sources of that floor (see the preflight). |
| `PLAY_EXPECTED_CLIENT_EMAIL` | The `client_email` of the service account that is allowed to publish. The preflight refuses to continue if the credential belongs to another account. |
| `PLAY_PACKAGE_NAME` | Optional. The Play app id (default `com.dowardev.onespend`). It is the app whose tracks are read to know the published state, and the app the built bundle has to belong to. |
<!-- markdownlint-enable MD013 -->

**App signing key vs upload key** — these are two different keys and mixing
them is the most common failure:

- The **app signing key** is the key that signs the APK the user installs. If
  Play App Signing is enabled, Google holds this key and re-signs every
  upload.
- The **upload key** is the key that signs the AAB you upload. Play checks it
  against the upload certificate registered in Play Console, and rejects the
  upload otherwise (`Your Android App Bundle is signed with the wrong key`).
- The **CI signing key** is a throwaway key that signs the bundle that CI
  builds in a pull request. It is not registered in Play: Play would reject
  it. The pull request job runs the pull request's own code, so the upload
  key must not be reachable from there.

The keystore used by this job is the **upload key**; the pull request job uses the CI key instead. The SHA-1 in
`PLAY_UPLOAD_KEY_SHA1` must be the fingerprint of the upload certificate shown
in Play Console > Setup > App signing. If it does not match, the upload fails
and the fix is to reset the upload key in Play Console and store the new
keystore in `PLAY_KEYSTORE_BASE64`.

**The Play preflight**

`.github/scripts/play-publish-preflight.sh` runs before the upload and refuses
to touch the Play API when anything is off:

| Check | Fails when |
| --- | --- |
| Tag | The ref is not an exact `vX.Y.Z`, or the version in `front/package.json` does not match the tag. |
| `versionCode` | It is not an integer, or it is not strictly greater than the published floor. |
| Published floor | The `versionCode` is not strictly greater than the floor (see below). |
| Bundle | The AAB is missing, empty, or not a signed AAB. |
| Bundle and package agree | The manifest inside the AAB declares a different `versionCode` / version / package than `front/package.json`, or it does not declare the package or the version at all: what would be uploaded is not what was reviewed, and a field that cannot be read is not a field that matches. |
| Signature | The signer of the AAB does not match `PLAY_UPLOAD_KEY_SHA1` / `PLAY_UPLOAD_KEY_SHA256`. |
| Credentials | `PLAY_SERVICE_ACCOUNT_JSON` is missing, is not valid JSON, has no `client_email` / `private_key`, belongs to an account other than `PLAY_EXPECTED_CLIENT_EMAIL`, or carries a private key that is not usable. |
| Authentication | The credential cannot authenticate against Google: the account is disabled, the key is not the one of that account, or it has no access to the app. |
| Published state | The live state of Play already holds a `versionCode` greater than or equal to the one being published: the upload is skipped, not failed. |
| Ambient credentials | Only in the `strict` policy: `GOOGLE_APPLICATION_CREDENTIALS` is set, or there is an Application Default Credentials file in the runner. |

**The published floor comes from three sources, and the live one wins.**
`PLAY_MIN_VERSION_CODE` is the manual one. The second is the release history
of the repository, read from the tags (`front/package.json` at each older
release tag, with the same fallback formula the Gradle build uses:
`major*100000 + minor*100 + patch`). Only the **stable** tags (`vX.Y.Z`)
count in that history: a prerelease (`alpha`, `beta`, `rc`, `dryrun`) is a
release for F-Droid, but it never reaches Google Play, so its `versionCode`
is not part of what Play published and cannot block a valid one. The third
is the **live state of Play**:
the preflight authenticates against the API, reads the tracks of the app and
takes the greatest live `versionCode`. The effective floor is the greatest of
the three, so neither a variable that was left behind after a release nor a
tag that was re-run lets a repeated `versionCode` through. The current
release is excluded from the *history* (it has not been published yet), but
not from the *live state*: if that `versionCode` is already live, the
publication is skipped instead of being refused.

**The credential is authenticated, not just parsed.**
`.github/scripts/play-verify-credential.py` signs a JWT with the private key
of the service account, exchanges it for an access token at the Google token
endpoint, and reads the tracks of the app with that token. That proves the
three things a JSON parse cannot: that the account is enabled, that the key
still belongs to it, and that it has access to the app. It runs **before the
native build** (`Verify the Play credential`), so a bad credential fails in
seconds instead of after a complete build, and it runs again right before the
upload over the exact variable fastlane consumes. The same call returns the
live `versionCode` used as the published floor.

**The bundle is the artifact that gets checked.** The manifest of an AAB is a
protobuf binary, not XML, so the preflight decodes its fields to read the
`versionCode`, the version and the package that the bundle really carries,
and compares them with `front/package.json` and with `PLAY_PACKAGE_NAME`. A
manifest that does not declare the package or the version fails: a field that
cannot be read is not a field that matches. The build that is uploaded has to
be the build that was reviewed.

**Ambient credentials are reported, not fatal, by default.** Supply receives
an explicit credential (`SUPPLY_JSON_KEY_DATA`), and in Supply's code that
credential has precedence over Application Default Credentials: the ambient
ones are not used. The default policy (`PLAY_AMBIENT_CREDENTIALS=warn`)
reports them so they are visible, and the upload step additionally empties
`GOOGLE_APPLICATION_CREDENTIALS` and isolates `HOME` so no second identity
can answer for the publication. `strict` restores the blocking behaviour for
anyone who wants it; `off` skips the check. Any other value is a
configuration error.

**What the preflight cannot prove.** It authenticates the credential and
reads the app with it, so it knows that the account is enabled and can see
the app. It still cannot prove that the account may *upload* (that is the
Release manager permission, checked by Play at upload time), nor that the
upload key is the one registered in Play Console: that is answered by the
setup in Play Console. The `key` scope compares the stored keystore with
the expected fingerprint (`PLAY_UPLOAD_KEY_SHA1`), which is a copy of what
Play Console shows: it proves that the stored keystore did not change, not
that Play still holds that same certificate.

The script is environment-driven (`PLAY_TAG`, `PLAY_PACKAGE_JSON`,
`PLAY_PACKAGE_JSON_REL`, `PLAY_REPO_ROOT`, `PLAY_MIN_VERSION_CODE`,
`PLAY_AAB_PATH`, `PLAY_EXPECTED_CERT_SHA1`, `PLAY_EXPECTED_CERT_SHA256`,
`PLAY_SERVICE_ACCOUNT_JSON`, `PLAY_EXPECTED_CLIENT_EMAIL`, `PLAY_KEYTOOL`,
`PLAY_OPENSSL`, `PLAY_PREFLIGHT_SCOPE`, `PLAY_AMBIENT_CREDENTIALS`,
`PLAY_VERIFY_WITH_PLAY`, `PLAY_PACKAGE_NAME`, `PLAY_TOKEN_URL`,
`PLAY_PLAY_API_URL`, `PLAY_NETWORK_TIMEOUT`, `PLAY_KEYSTORE_PATH`,
`PLAY_KEYSTORE_PASSWORD`, `PLAY_KEY_ALIAS`), so the
same script runs locally and in CI. It is covered by
`.github/scripts/play-publish-preflight.test.sh`, which runs in the
`workflow_scripts` job on every workflow run. In CI a failure also comes out
as a `::error::` annotation, so it is visible in the run summary and not only
in the log of the step.

`PLAY_VERIFY_WITH_PLAY` decides whether the credential is authenticated
against the API: `required` (the default, and what CI sets) or `off`, which
skips it and is only useful to run the preflight locally without network.

**The preflight has four scopes.** The same script proves different things
depending on what the caller needs:

| Scope | What it checks | What it does not check |
| --- | --- | --- |
| `full` (default) | Everything: tag, version, `versionCode` floor, bundle, signer, credential and live state of Play. | — |
| `credentials` | Only the credential: it authenticates against the live API and reads the tracks of the app. | The bundle: it does not exist yet when the credential is checked. |
| `bundle` | Only the artifact: tag, version, manifest of the bundle and its signer. | The credential: a pull request does not have it and does not need it. |
| `key` | Only the signing key: the certificate of an alias of a keystore, compared with the one Play expects. | Everything else: it contacts nothing and needs no credential. |

`bundle` and `key` do not authenticate against the Play API. A caller that
asks for that verification with one of them gets an error instead of a
silently skipped check: `the bundle scope does not authenticate against the
Play API: set PLAY_VERIFY_WITH_PLAY=off`.

**The manual validation job (`android_play_validate`).** It runs only by
manual dispatch (`play_validate: true`), it asks for the `production`
approval like the job that publishes, and it checks two things:

1. the Play credential, against the live API (`credentials` scope);
2. the upload key, against the certificate Play expects (`key` scope): the
   keystore is restored outside the worktree, the certificate of its alias
   is compared with `PLAY_UPLOAD_KEY_SHA1` / `PLAY_UPLOAD_KEY_SHA256`, and
   the keystore is deleted again.

It does **not** upload a bundle to Play, and that is not a detail of the
implementation: `fastlane supply --validate_only` is not a local check. In
fastlane 2.243.0 the AAB is uploaded **before** the validation, into an edit
that is validated and never committed. The bundle that this pipeline builds
is signed with the **CI key**, and Play only accepts the registered upload
key, so that upload could only fail with `The Android App Bundle was signed
with the wrong key`. The check that Play accepts the artifact stays in the
job that publishes (`android_play_publish`), which builds the bundle with
the upload key and uploads it.

The password of the keystore is read from the environment by `keytool`
(`-storepass:env`), so it never appears in the command line.

The grammar of the release tags lives in one file,
`.github/scripts/release-tag.sh`, which the `release_gate` job and the
preflight both read: if each one carried its own copy of the pattern, the
gate could select a release that the preflight then rejects, and the failure
would land on the upload instead of on the gate.

**The credential that publishes is the credential that was checked.** The
preflight runs once over the bundle, and the upload step runs it again over
the exact variable fastlane consumes (`SUPPLY_JSON_KEY_DATA`) before the
upload. If that variable were empty or held another account, the job would
stop before touching the Play API, instead of letting Supply fall back to
ambient credentials.

**The signing material never enters the worktree.** The upload keystore is
restored into the runner's temporary directory, used to sign the bundle, and
deleted before the preflight and the upload. The cleanup runs even when the
job fails. The keystore is restored **after** the native build and the
Capacitor sync, so no build script can read it while it exists on disk. The
signing variables (`KEYSTORE_FILE`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`) exist
only in the build step. The job also refuses to build if
`front/android/keystore.properties` exists: that local file takes precedence
over the environment variables, so its presence would make the signature
non-deterministic.

`python3` is a hard requirement of the preflight: it is what reads
`front/package.json` as JSON, what reads the service account JSON, what
deduces the published floor from the release history and what reads the
manifest of the bundle. Without it the preflight says so, instead of failing
later with a confusing error.

**Bootstrap: the first upload**

The human gate and the first upload are two different things, and the first
upload is not done by hand in Play Console: the app already exists there.
What is done by hand is the setup, once:

1. **Upload key.** Play Console > the app > Setup > App signing shows the
   upload certificate. Its SHA-1 must be the `PLAY_UPLOAD_KEY_SHA1` variable.
   If the local release keystore is not the registered upload key, reset the
   upload key in Play Console and store the new one in
   `PLAY_KEYSTORE_BASE64`.
2. **Service account.** Create a service account in Google Cloud, grant it
   the `androidpublisher` role, invite it in Play Console > Users and
   permissions with the "Release manager" role, then store its JSON key in
   the `PLAY_SERVICE_ACCOUNT_JSON` secret and its `client_email` in the
   `PLAY_EXPECTED_CLIENT_EMAIL` variable.
3. **Testers.** Open testing only reaches the accounts listed in Play Console
   > Testing > Open testing > Tester list.

After that, the first publication runs like any other: tag `vX.Y.Z`, approve
the `production` environment review, and watch the run.

**Retries and ambiguous outcomes**

Play commits a release with an edit token: if the runner loses the response
after Play already committed, CI reports a failed release while the release
is in fact live in open testing. The procedure is:

1. Check Play Console > Testing > Open testing before retrying. If the
   `versionCode` of the tag is already there, the release **was** committed:
   do not retry it.
2. A retry of the same tag is rejected by Play anyway, because the
   `versionCode` is already used. The fix-forward is a new release with a
   higher `versionCode`. `PLAY_MIN_VERSION_CODE` has to be advanced to the
   `versionCode` that was published; even if it is left behind, the release
   history of the repository already carries that `versionCode` and the
   preflight refuses the repeated one.
3. If the release was **not** committed, the same tag can be re-run once the
   transient cause is gone. Nothing else in the job is stateful.

**F-Droid is unaffected.** This job does not change `fdroid/` in any way: the
F-Droid recipe, its version block and its `AllowedAPKSigningKeys` stay as they
are.

**The store listing metadata is NOT uploaded by this job** (yet), but the
release notes are. The shared metadata under
`front/android/app/fastlane/metadata/android/` uses the locales `en-US` and
`es`, and Google Play only accepts `es-ES`, `es-419` and `es-US` for a
listing. Uploading that directory as-is makes the whole Play edit fail, and it
would also overwrite the listing that is already published. The upload
therefore sends the bundle only (`--skip_upload_metadata`,
`--skip_upload_images`, `--skip_upload_screenshots`).

The release notes travel with the binary, inside the same Play edit. The upload
path only writes the notes of the release it creates: it cannot attach notes to
a release that is already published. The step
`Prepare the release notes for Play` builds a metadata path of its own with
`.github/scripts/play-release-notes.sh`: only the changelog of the
versionCode being published, in the locales Play accepts (`en-US` and
`es-ES`). The historical changelogs are left out on purpose: their
versionCodes are already consumed and re-sending them fails the edit. A
version without a changelog for its versionCode fails the job before the
upload, instead of publishing a release without notes.

**What this does not fix.** `0.83.0` (versionCode `8300`) was published with
`--skip_upload_changelogs`, so the pipeline left it without release notes. The
API path can write the notes of a release that is already published, which is
a different operation from the upload:
`edits.tracks.update` on the track that holds the release, with the release
itself (its `name`, its `versionCodes`, its `status`) and its `releaseNotes`.
`versionCodes` and `status` belong to the release, not to the track. The notes
of `0.83.0` were set that way on 2026-12-20 (`beta`, `es-ES` and `en-US`) and
verified with a fresh edit, so no binary had to be uploaded again. Keeping the
notes in the pipeline is still the right thing: there they travel with the
binary in the same edit, so a publication never depends on a second, separate
operation.

---

### The GitHub release with the signed APK (`android_release`)

The `android_release` job publishes the GitHub release of the tag with the
signed APK as the asset `onespend-X.Y.Z.apk`, the name the F-Droid recipe
expects.

| | |
| --- | --- |
| Runs when | The tag is an exact `vX.Y.Z` **and** the tagged commit is already in `main` (`release_gate.outputs.on_main`). A tag of a branch that only reaches Play does not publish a release of the monorepo. |
| Approval | `environment: production`, the same human review as the publication to Play. |
| Token | The token of the workflow with `permissions: contents: write` for this job. The workflow declares `contents: read` at the top level, and the releases API rejects a token that can only read with 403 "Resource not accessible by integration", after the native build and the signature are already spent. |
| Signing | The **upload key** of the `production` environment, never the CI key: F-Droid checks the fingerprint of the signer of the binary it downloads. |

What it does, in order:

1. Builds the native app with `pnpm run build:native` and syncs Capacitor,
   exactly like the Play job.
2. Restores the upload keystore from the environment secret into the
   runner's temporary directory, outside the worktree, and refuses to build
   if `front/android/keystore.properties` exists.
3. Runs `./gradlew assembleRelease` and deletes the signing material, even
   when the build fails.
4. Verifies the SHA-256 fingerprint of the signer of the produced APK
   against `PLAY_UPLOAD_KEY_SHA256` with `apksigner`. The check happens
   **before** the release exists: F-Droid refuses a binary whose signer is
   not the one of the recipe, and a published release that carries it is
   worse than no release at all.
5. Takes the body of the release from the entry of the changelog of the
   monorepo for that version (`.github/scripts/github-release-notes.sh`).
6. Publishes the release with `gh release`, uploading the APK as
   `onespend-X.Y.Z.apk`. If the release already exists, the published asset
   is kept and the body is refreshed instead of failing: replacing the
   asset removes it first, and a failed upload would leave the release
   without the binary that the F-Droid recipe downloads. A release that
   belongs to another commit is not touched at all.

The body of the release is generated, not written by hand: the entry of the
changelog is the single source of truth, so the release and the changelog
cannot tell different stories.

## 10. The release of the monorepo

**One release of the monorepo, one entry in the changelog.** A version is
released when the web app, the backend, the Android app on Play, the signed
APK on the GitHub release and the F-Droid build of that version are all
published. The changelog entry describes that release, so it is written when
the whole set is out, and not when a single channel is updated.

The order is not arbitrary: each step needs the previous one.

| # | Step | Gate | Produces |
| --- | --- | --- | --- |
| 1 | The release commit is integrated into `main` | Human review of the pull request | A commit in `main` |
| 2 | The tag `vX.Y.Z` is pushed on that commit | The tag is the trigger | `release_gate` marks it `stable_release` and `on_main` |
| 3 | `backend_deploy` and `frontend_deploy` | `on_main` is true | The server and the web are deployed |
| 4 | `android_play_publish` | Approval of the `production` environment | The AAB in the open testing track |
| 5 | `android_release` | Approval of the `production` environment | The GitHub release with the signed APK |
| 6 | The merge request to `fdroid/fdroiddata` | The upstream metadata | The build in the F-Droid index |
| 7 | Promotion to production | Manual, in Play Console | The app in the production track of Play |

Steps 3, 4 and 5 run from the same tag, so they are one release and one
changelog entry. A tag cut from a branch that is not integrated into `main`
only reaches Play (step 4): that is a **partial** release, it does not get a
changelog entry of its own, and it consumes a `versionCode`.

**The GitHub release is not a convenience.** The F-Droid recipe resolves the
binary of the build from it (`releases/download/v%v/onespend-%v.apk`), so
without the release there is no APK for F-Droid to check, and F-Droid would
publish a build signed with its own key, which breaks the update
compatibility with the other channels.

**The promotion to production is manual.** The pipeline only reaches the
open testing track. Moving a version to production happens in Play Console,
and that decision is reviewed like any other release decision.

## 11. Domain Summary

| Service                 | Development (default)     | Production                  |
| ----------------------- | ------------------------- | --------------------------- |
| Frontend                | `http://localhost:8102`   | `https://app.yourdomain.com` |
| Backend API             | `http://localhost:8000`   | `https://api.yourdomain.com` |
| SSO Server (API)        | `http://localhost:8001`   | `https://sso.yourdomain.com` |
| SSO Frontend (UI login) | `http://localhost:8101`   | `https://sso.yourdomain.com` |

> In development the SSO runs as two separate processes: a Laravel API on
> `8001` and a Vue/Vite frontend on `8101`. In production a reverse proxy
> typically serves both under the same domain, so `VITE_SSO_URL` ends with
> `/api` (the API) while `VITE_SSO_FRONTEND_URL` points to the bare domain
> (the login UI). Confusing the two produces a `404` on `/auth/login`.

---

## 12. Setup Script (`setup.sh`)

The repo ships `setup.sh`, a deploy/bootstrap helper that walks through
backend + frontend configuration step by step. It is optional — every step it
performs can also be done manually as described in sections 3 and 4 — but it
removes a lot of friction on a fresh machine or after a DB reset.

### Usage

```bash
./setup.sh [OPTIONS]
```

<!-- markdownlint-disable MD013 -->
| Option               | Effect                                                                |
| -------------------- | --------------------------------------------------------------------- |
| `--dev`              | Use `.env.development.example` (default: `.env.production.example`)   |
| `--non-interactive`  | Do not prompt; read `ONESPEND_*` env vars instead                      |
| `--no-backup`        | Skip `.env` backups                                                   |
| `--skip-front-build` | Skip the frontend `pnpm run build` step                               |
| `--advanced`         | Re-prompt all frontend vars (see "Frontend vars: default vs advanced")|
| `--help`             | Show help and exit                                                    |
<!-- markdownlint-enable MD013 -->

### What the script does

1. Verify prerequisites (PHP, Composer, Node, pnpm, MariaDB client)
2. `composer install` in `back/`
3. Configure `back/.env` (DB, mail, SSO, `APP_URL`, `FRONTEND_URL`)
4. Generate `APP_KEY` (injects the line if missing)
5. Configure SSO credentials (`SSO_URL`, `SSO_CLIENT_ID`, `SSO_CLIENT_SECRET`).
   The client in the SSO must have a secret and allow the `client_credentials` grant: the role resolution of the backend runs over that service channel, so the backend needs `SSO_CLIENT_SECRET` to resolve the roles of a user.
   Set `SSO_CLIENT_ID` explicitly: a deployment that leaves it unset used to run as the SSO client `1`, and the default of `back/config/sso.php` is now the OneSpend client (`onespend-app`). Both variables have to name the same registration of the SSO, the one that owns the secret and allows `client_credentials`.
   A missing client id or secret is reported at boot (critical, once per hour) and the requests that resolve SSO users answer `503`.
6. Run migrations (with optional DB reset + re-seed via `migrate:fresh --seed`)
7. Configure `front/.env.development` or `front/.env.production`
8. Build the frontend (`pnpm run build`), unless `--skip-front-build` or shared hosting
9. Healthcheck (DB connection, writable storage, APP_KEY set, routes cached, etc.)

### Frontend vars: default vs `--advanced`

Three frontend vars hold **the same value** as a backend var, just with the
`VITE_` prefix that Vite requires to expose them to the browser:

<!-- markdownlint-disable MD013 -->
| Frontend var           | Copied from backend     | Same value as                |
| --------------------- | ----------------------- | ---------------------------- |
| `VITE_API_URL`        | `back/.env:APP_URL`     | `http://localhost:8002`      |
| `VITE_SSO_URL`        | `back/.env:SSO_URL`     | `http://localhost:8001/api` |
| `VITE_SSO_CLIENT_ID`  | `back/.env:SSO_CLIENT_ID` | `onespend-app`             |
<!-- markdownlint-enable MD013 -->

By default the script copies these three silently from `back/.env` and only
prompts for `VITE_SSO_FRONTEND_URL`, which is **frontend-only** (the backend
never calls the SSO login UI, so there is no `SSO_FRONTEND_URL` counterpart
to copy from).

```text
[..]  Copying shared vars from back/.env:
[..]    VITE_API_URL       = http://localhost:8002
[..]    VITE_SSO_URL       = http://localhost:8001/api
[..]    VITE_SSO_CLIENT_ID = onespend-app
VITE_SSO_FRONTEND_URL (SSO UI login, e.g. http://localhost:8101) [http://localhost:8101]:
```

Use `--advanced` if backend and frontend legitimately need different values
(e.g. the backend runs on `https://api.prod.com` but the Vite client should
point to a CDN or a different proxy):

```bash
./setup.sh --dev --advanced
```

In `--advanced` mode the script re-prompts all four frontend vars, each with
the value from `back/.env` as the default.

### `VITE_API_URL` is overridable in-app

The `VITE_API_URL` chosen at setup time is **not** hard-wired into the
client. It only seeds the placeholder on the **Ajustes → Conexiones**
screen, where the user can paste any other URL and use it for sync.
This means:

- A user can switch from your public server to a self-hosted one
  without reinstalling the app.
- You do not need to rebuild the APK / web bundle for backend
  migrations; ship the build once and let users retarget.
- An empty `VITE_API_URL` is valid: the placeholder is empty, and the
  user must type a URL before sync is enabled.

### `VITE_SSO_FRONTEND_URL` scheme validation

The script rejects an empty `VITE_SSO_FRONTEND_URL` and auto-prepends
`http://` if the entered value lacks a scheme. This guards against the
`Uncaught (in promise) TypeError: URL constructor: /auth/login is not a valid
URL` runtime crash, which happens when `new URL(path, base)` in the SSO client
gets a base without `http://`/`https://` and produces a path-only URL.

### Non-interactive mode

`--non-interactive` skips all prompts and requires these env vars instead:

<!-- markdownlint-disable MD013 -->
| Variable                       | Maps to                     |
| ------------------------------ | --------------------------- |
| `ONESPEND_DB_HOST`             | `DB_HOST`                   |
| `ONESPEND_DB_PORT`             | `DB_PORT`                   |
| `ONESPEND_DB_DATABASE`         | `DB_DATABASE`               |
| `ONESPEND_DB_USERNAME`         | `DB_USERNAME`               |
| `ONESPEND_DB_PASSWORD`          | `DB_PASSWORD`               |
| `ONESPEND_APP_URL`             | `APP_URL`                   |
| `ONESPEND_FRONTEND_URL`        | `FRONTEND_URL`              |
| `ONESPEND_SSO_URL`             | `SSO_URL`                   |
| `ONESPEND_SSO_CLIENT_ID`       | `SSO_CLIENT_ID`             |
| `ONESPEND_SSO_CLIENT_SECRET`   | `SSO_CLIENT_SECRET`         |
| `ONESPEND_VITE_SSO_FRONTEND_URL` | `VITE_SSO_FRONTEND_URL`   |
<!-- markdownlint-enable MD013 -->

Example (the client secret is a placeholder: take its value from the SSO client
of `onespend-app` and never commit a real one — a secret that reaches the git
history has to be rotated in the SSO):

```bash
ONESPEND_DB_HOST=127.0.0.1 \
ONESPEND_DB_PORT=3306 \
ONESPEND_DB_DATABASE=onespend \
ONESPEND_DB_USERNAME=root \
ONESPEND_DB_PASSWORD=toor \
ONESPEND_APP_URL=http://localhost:8002 \
ONESPEND_FRONTEND_URL=http://localhost:8102 \
ONESPEND_SSO_URL=http://localhost:8001/api \
ONESPEND_SSO_CLIENT_ID=onespend-app \
ONESPEND_SSO_CLIENT_SECRET=[your_client_secret] \
ONESPEND_VITE_SSO_FRONTEND_URL=http://localhost:8101 \
./setup.sh --dev --non-interactive --skip-front-build
```

