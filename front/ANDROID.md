<!--
SPDX-FileCopyrightText: 2026 DowarDev

SPDX-License-Identifier: AGPL-3.0-only
-->

Android usage and build instructions

This document explains how to run the Android app on a device and how to create
production builds (APK and AAB) from the terminal. Android Studio is **not
required** for any of these steps — Gradle and Capacitor do all the work.

Prerequisites
- JDK 21 (required by Gradle 8.14.3 / AGP 8.13; newer JDKs are not supported)
  - Linux: `export JAVA_HOME=/usr/lib/jvm/java-21-openjdk` (or your install path)
  - The project pins the version via `front/mise.toml` (`java = "21"`)
- Android SDK with platform 36 and build-tools
  - Set `ANDROID_HOME` (example: `$HOME/Android/Sdk`)
- Node.js + pnpm for the web build and Capacitor sync

Environment variables
- `JAVA_HOME` must point to a JDK 21 installation.
- `ANDROID_HOME` must point to the Android SDK root.
- `CAPACITOR_LIVE_RELOAD_URL` (optional, dev only) — overrides the `server.url`
  in `capacitor.config.ts` so the app loads from your dev server instead of the
  bundled web assets. Example: `http://192.168.1.10:8100`.
- `SSO_CLIENT_ID_NATIVE` (in `front/.env.production`) — the SSO client registered
  for the app's custom-scheme redirect (e.g. `com.dowardev.onespend://auth/callback`).
  `pnpm run build:native` reads it and ships it as the app's client id. It must be
  a DIFFERENT client from the web one: the SSO validates `redirect_url` by exact
  match and a client stores a single value, so the web client cannot authorise the
  app. Without it the build warns and falls back to `VITE_SSO_CLIENT_ID`, and
  sign-in then fails on the device with a redirect_uri mismatch.
- `VITE_API_URL` (in `front/.env.production`) — the backend URL bundled into the
  APK. This value is **only** the placeholder shown on **Ajustes → Conexiones**
  (Settings → Conexiones, route `/settings/connections`). Sync is opt-in: the
  app does not make any HTTP request to the bundled URL until the user flips
  the **Sincronización** toggle on AND confirms the URL. A user can paste any
  other URL (their own server, a friend's self-hosted one) and the app will
  sync to that target instead. You do not need to rebuild the APK every time
  the backend moves.

Build the debug APK
- Build the web assets and sync them into the Android project:
  pnpm run build:native
  npx cap sync android
- Compile the debug APK:
  cd android && ./gradlew assembleDebug
- Output: android/app/build/outputs/apk/debug/app-debug.apk

Install on a device without Android Studio
- List connected devices:
  adb devices
- Install the APK directly (device serial from `adb devices`):
  adb -s <serial> install -r android/app/build/outputs/apk/debug/app-debug.apk
- Launch the app:
  adb -s <serial> shell am start -n com.dowardev.onespend/.MainActivity

Run on a device with live reload (development loop)
- `cap run` uses native-run under the hood, which needs `ANDROID_HOME`
  exported (the `android/local.properties` file is not enough for it).
- List available targets:
  npx cap run android --list
- Run with live reload (web changes hot-apply on the device):
  npx cap run android --target <id> --live-reload --forwardPorts 8100:8100
- The `--target` flag selects the device/emulator; there is no `--device` flag
  in Capacitor 8.

Production builds (signed)
- Generate a keystore once (keep it safe, it cannot be recovered):
  keytool -genkey -v -keystore onespend-release.keystore \
    -alias onespend -keyalg RSA -keysize 2048 -validity 10000
- Configure the signing in android/app/build.gradle, e.g.:

  android {
      signingConfigs {
          release {
              storeFile file('onespend-release.keystore')
              storePassword System.getenv("KEYSTORE_PASSWORD")
              keyAlias "onespend"
              keyPassword System.getenv("KEY_PASSWORD")
          }
      }
      buildTypes {
          release {
              signingConfig signingConfigs.release
              minifyEnabled false
              proguardFiles getDefaultProguardFile('proguard-android.txt'), 'proguard-rules.pro'
          }
      }
  }

  (Reading passwords from environment variables keeps them out of the repo.)
- Build the signed release APK:
  pnpm run build:native
  npx cap sync android
  cd android && ./gradlew assembleRelease
- Output: android/app/build/outputs/apk/release/app-release.apk

Build an Android App Bundle (AAB, required by Google Play)
- Same setup as the release APK, then:
  cd android && ./gradlew bundleRelease
- Output: android/app/build/outputs/bundle/release/app-release.aab

Publishing to Google Play from CI
- The workflow file `.github/workflows/ci.yml` has an `android_play_publish`
  job that builds this AAB and uploads it to the **open testing** track of
  Google Play with `fastlane supply --track beta`.
- It runs only on exact release tags (`vX.Y.Z`), never on prereleases
  (`-alpha`, `-beta`, `-rc`, `-dryrun`) and never from a pull request. The
  `production` environment requires a human review before the upload runs.
- Promotion to production stays manual: the job never touches the production
  track.
- The signing material comes from GitHub secrets, not from the repo:
  `PLAY_KEYSTORE_BASE64` (the keystore), `PLAY_KEYSTORE_PASSWORD` and the
  variables `PLAY_KEY_ALIAS`, `PLAY_UPLOAD_KEY_SHA1`, `PLAY_UPLOAD_KEY_SHA256`,
  `PLAY_MIN_VERSION_CODE` and `PLAY_EXPECTED_CLIENT_EMAIL` (the `client_email`
  of the service account allowed to publish). `PLAY_PACKAGE_NAME` is optional
  (default `com.dowardev.onespend`). `SSO_CLIENT_ID_NATIVE` is also a
  repository variable, because the native build must ship the native client id.
- The upload keystore is restored into the runner's temporary directory, never
  into the worktree, and it is deleted right after the bundle is signed, even
  if the job fails. It is restored after the native build and the Capacitor
  sync, so no build script can read it while it exists on disk. The job also
  refuses to build when `android/keystore.properties` exists, because that
  local file takes precedence over the signing environment variables.
- Fastlane is installed before the build: a broken Ruby setup fails in the
  first minutes instead of after a full compile.
- A preflight (`.github/scripts/play-publish-preflight.sh`) checks the tag, the
  `versionCode`, the bundle, its signer fingerprint and the service account
  credentials before the job touches the Play API. The credential that fastlane
  consumes (`SUPPLY_JSON_KEY_DATA`) is checked again right before the upload,
  and the upload step empties `GOOGLE_APPLICATION_CREDENTIALS` and isolates
  `HOME`, so the upload can never happen with an account other than the
  documented one.
- The preflight also compares the bundle with the package: it decodes the
  manifest of the AAB (a protobuf binary, not XML) and refuses to continue if
  the `versionCode` or the version of the bundle is not the one declared in
  `front/package.json`. What gets uploaded is what was reviewed.
- The published floor is the greatest of `PLAY_MIN_VERSION_CODE`, the
  `versionCode` of the older release tags of the repository and the **live**
  `versionCode` that Play already has for the app. The live one is read with
  the same credential that publishes, so a variable left behind after a
  release, or a tag that was re-run, does not let a repeated `versionCode`
  through.
- The credential is **authenticated**, not just parsed:
  `.github/scripts/play-verify-credential.py` signs a JWT with the private key
  of the service account, exchanges it for an access token and reads the
  tracks of the app with it. That proves the account is enabled, that the key
  still belongs to it and that it can see the app. It runs before the native
  build, so a bad credential fails in seconds instead of after a full
  compile, and again right before the upload. `PLAY_VERIFY_WITH_PLAY=off`
  skips it (only useful locally, without network).
- Ambient Google credentials are reported by default (`PLAY_AMBIENT_CREDENTIALS`
  is `warn`, `strict` or `off`), because the explicit credential has
  precedence over them in Supply. Any other value is a configuration error.
- The preflight needs `python3`: it is what reads `front/package.json` as JSON
  and what reads the service account JSON. The `versionCode` has to be a JSON
  integer, not a string: bash compares it with `-le`, and a nonnumeric operand
  would make the comparison fail silently and the check would be skipped.
- The grammar of the release tags lives in `.github/scripts/release-tag.sh`,
  which the gate of the workflow and the preflight both read.
- Retries: Play rejects a `versionCode` that is already published, so an
  upload that failed with an ambiguous outcome is not re-run blindly. Check
  Play Console first, and advance `PLAY_MIN_VERSION_CODE` to the published
  `versionCode` before the next release (the release history and the live
  state of Play cover it too).
- Full setup and troubleshooting: the "Google Play Store publishing" section of
  `DEPLOY.md` in the repository root.

Store listing metadata and release notes
- The metadata lives in `front/android/app/fastlane/metadata/android/` and is
  shared with the F-Droid channel:
  - `en-US/` and `es/` hold the store listing copy.
  - `changelogs/<versionCode>.txt` holds the release notes of that version.
    The file is named after the `versionCode` of that release (the one
    declared in `front/package.json`), so every release adds its own file
    with the number of its build; the number changes with every release and
    the older files stay as they are.
- The Play job does **not** upload that metadata yet. Google Play only
  accepts `es-ES`, `es-419` and `es-US` as listing locales, and the shared
  directory uses `es`, so uploading it as-is would fail the whole Play edit
  and would overwrite the published listing. The bundle is sent on its own;
  release notes are written by hand in Play Console until a Play-specific
  metadata directory with valid locales exists.
- The upload key registered in Play Console is not the same thing as the
  release key used for the F-Droid APK. Play checks the signer of the uploaded
  bundle against the upload certificate registered in Play Console, and
  rejects the upload with "Your Android App Bundle is signed with the wrong
  key" when they differ.

Notes
- An unsigned release build produces an APK/AAB that is neither installable
  nor publishable — signing is mandatory for distribution.
- Debug builds are signed automatically with the debug keystore.
- Google Play requires the AAB format; install the APK on devices directly.

Troubleshooting
- `ERR_SDK_NOT_FOUND` from native-run: export `ANDROID_HOME` before running
  `npx cap run android`.
- Gradle fails with a JDK version error: make sure `JAVA_HOME` points to
  JDK 21 (Java 26 from the system PATH is not supported by Gradle 8.14.3/AGP 8.13).
- The app keeps loading the bundled assets instead of your dev server: set
  `CAPACITOR_LIVE_RELOAD_URL` and re-run `npx cap sync android`.

This file was created to document how to run and build the Android application
for this project.