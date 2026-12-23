# F-Droid distribution

This directory documents how OneSpend is published on
[F-Droid](https://f-droid.org) and how that differs from other stores.

Status: the app is in the index since v0.79.0, and 0.81.0 (versionCode 8100)
is the published version. The 0.81.0 build block was merged upstream in
[fdroiddata](https://gitlab.com/fdroid/fdroiddata) `master` — commit `c883782`
("bot: Update OneSpend to 8100"), the squash of merge request
[`!56840`](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/56840), which
F-Droid's `checkupdates` bot opened on its own when the `v0.81.0` tag was
published and a maintainer merged. The 0.79.0 and 0.80.0 build blocks are
unchanged upstream. The 0.82.0 build block (versionCode 8200) is submitted by
hand, in merge request
[`!60925`](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/60925),
because the release notes at the `v0.82.0` tag are over the 500 characters the
metadata spec allows and only the trimmed ones live in a later commit.

### Repository migration: GitLab → GitHub

The project lives in **GitHub** (`https://github.com/dowardev/onespend`), and
CI/CD moved to GitHub Actions. The F-Droid recipe still declared the old
GitLab repository, which stopped receiving tags after `v0.81.0` — that is why
the `checkupdates` bot never saw `v0.82.0`.

Merge request
[`!60896`](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/60896)
updated `Repo`, `Binaries`, `SourceCode` and `IssueTracker` to the GitHub
URLs. It deliberately added **no build block**, so `checkupdates` can add
0.82.0 (versionCode 8200) now that the new `Repo` is merged and the bot can
see the `v0.82.0` tag.

Upstream `master` now points at the GitHub repository. The 0.82.0 build block
is added by merge request
[`!60925`](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/60925)
instead of waiting for the bot: the bot
pins the tag commit, and the release notes at that commit are over the
metadata limit, so the published notes would be cut mid-sentence. A version
that already has a build block is not proposed again by the bot, so the two
merge requests do not collide — but if the bot's one lands first, a hand-made
block for the same versionCode fails the schema validation with
`non-unique elements`.

### The 0.82.0 release APK

The signed APK for 0.82.0 is published as a GitHub release asset named
`onespend-0.82.0.apk`, which is what the `Binaries` URL resolves:

```
https://github.com/dowardev/onespend/releases/download/v%v/onespend-%v.apk
```

Verified locally before publishing: the signer SHA-256 is
`c6d2961a958ea23a36925ea818e0605b28c9f8e60f84f0432c7e68ee595fccce`, the
same one `AllowedAPKSigningKeys` declares, only the v2 signature scheme is
used with no extra signing block, and the bundle carries the public endpoints
(`onespend-back.dowar.xyz`, `auth.dowar.xyz`), the native client
(`onespend-android`), the `OneSpend` app name and the service worker files.

> `gh release create <tag> <file>#<label>` only sets the display title: the
> stored file keeps its original name, and the `Binaries` URL 404s. Upload the
> file under its final name instead (`gh release upload <tag> <file>`).

## How F-Droid publishing works

F-Droid does not accept uploaded APKs to publish. Instead:

1. A build recipe (metadata YAML) is submitted as a merge request to
   [fdroiddata](https://gitlab.com/fdroid/fdroiddata).
2. F-Droid's buildserver compiles the APK from the source commit declared in
   the recipe, in a clean environment.
3. Whether the published APK keeps our signature depends on the reproducible
   build check described below.

### Consequences

- No proprietary dependencies or trackers are allowed in the build.
- Updates come from new Git tags on the upstream repository; the
  `checkupdates` bot opens a merge request with the new build block and a
  maintainer merges it, so no merge request from us is needed.
- F-Droid is a separate distribution channel. It only becomes update-compatible
  with AppGallery / Google Play when the reproducible build check passes and
  F-Droid publishes our own signed APK.

## Reproducible build

The recipe declares both `Binaries` (our published APK) and
`AllowedAPKSigningKeys` (our release key fingerprint):

```yaml
Binaries: https://github.com/dowardev/onespend/releases/download/v%v/onespend-%v.apk
AllowedAPKSigningKeys: c6d2961a958ea23a36925ea818e0605b28c9f8e60f84f0432c7e68ee595fccce
```

`%v` is substituted with the version name by F-Droid.

- If F-Droid's build matches the APK we published, F-Droid distributes **our**
  signed APK — same key as the other channels, so users can switch between them.
- If it does not match, F-Droid investigates. Our APK is never distributed
  without that check, because `AllowedAPKSigningKeys` restricts which signature
  may be accepted.

Because of this, **every release must also publish its signed APK**, with a file
name that the `Binaries` URL pattern resolves (see the release checklist below).
The APK is built with JDK 21, matching the F-Droid buildserver toolchain.

## Build verification (proprietary-dependency check)

Verified for LBDS-198:

- Capacitor plugins: `@capacitor/app`, `@capacitor/haptics`,
  `@capacitor/keyboard`, `@capacitor/status-bar` — all official, open source.
- Gradle dependencies: only AndroidX libraries and Capacitor core; no Google
  Play Services, no Firebase, no Crashlytics, no advertising ID. The leftover
  `com.google.gms:google-services` classpath was removed from
  `front/android/build.gradle` — it was never applied (no `google-services.json`
  in the repo) and only pulled a Google component unnecessarily.
- Web bundle: built locally and copied into the Android project at build time by
  `npx cap sync android` (the `dist/` output is not committed); no remote code
  injection configured.

## Build steps

The F-Droid build mirrors the validated local release build, with the public
backend/SSO endpoints injected as exported variables (there is no
`.env.production` file on the build server, and `build:native` reads
`process.env` first for exactly this reason):

```bash
cd front
export VITE_API_URL=<public api url>
export VITE_SSO_URL=<public sso api url>
export VITE_SSO_FRONTEND_URL=<public sso frontend url>
export SSO_CLIENT_ID_NATIVE=<public native client id>
pnpm install
pnpm run build:native
npx cap sync android
cd android
./gradlew assembleRelease
```

> `pnpm run build` (plain web build) is NOT enough for the native app: it
> would bake the WEB SSO client id and native sign-in would fail with a
> `redirect_uri` mismatch. Always use `build:native` (see `front/ANDROID.md`).

## Recipe file

`fdroid/com.dowardev.onespend.yml` in this repo mirrors
`metadata/com.dowardev.onespend.yml` in
[fdroiddata](https://gitlab.com/fdroid/fdroiddata) `master`. The upstream copy
is the source of truth; update this mirror whenever the upstream metadata
changes.

If a merge request ever has to be opened by hand, branch from the current
upstream `master`, not from the fork's own `master`: a branch cut from an older
fork state makes the merge request show the whole metadata file as newly added
instead of the real diff, and it can silently drop the build configuration of
an already published version.

Current build block:

| Field | Value |
| ----- | ----- |
| `versionName` | `0.83.0` (`"version"` in `front/package.json`) |
| `versionCode` | `8300` (`"versionCode"` in `front/package.json`) |
| `commit` | `61b66382be7eec55d7390642b9bda36b8de949db` — full SHA, never a tag |

The mirror in this repo carries a 0.83.0 (versionCode 8300) block, pinned to
`61b66382be7eec55d7390642b9bda36b8de949db`, the commit of the `v0.83.0` tag
in `main`. Its `8300.txt` release notes are 349 characters in the `es` locale
and 328 in `en-US`, under the 500 the metadata spec allows, so the notes of
this version need no trimming.

**The pin moved with the tag, twice.** The block was first pinned to
`32f2a682e394ca4bea002d9905101fcfa7337297`, the commit of the first
`v0.83.0` tag, which lived on a side branch. A commit that only exists on a
side branch becomes unreachable once the branch is deleted: the build server
clones the pinned revision, so the build fails if it cannot reach it. The
release landed on `main` as `82fd3c7`, the tag was moved to that commit and
the pin was moved with it. The release job then failed on a missing
`contents: write` permission, the fix landed on `main` as `61b6638`, the tag
was moved again and the pin followed it once more. The tag, the pin and the
release commit are now the same reachable revision.

Upstream, the `checkupdates` bot opened `fdroid/fdroiddata!63384` against the
first pin, and the maintainer applied the re-pin to `61b6638` by hand after
the bot could not react to the moved tag on its own.

The mirror in this repo carries a 0.82.0 (versionCode 8200) block,
pinned to `1dcd55738ca5aa340de0b47fa511e2b2a8cf3915`, the commit that holds
the release notes trimmed to the 500 characters the metadata spec allows. That
commit is reachable from `main`, which matters: the build server clones the
pinned revision, and a commit that only exists on a side branch becomes
unreachable once the branch is deleted. The same block is the one submitted
upstream, so the published build carries the trimmed notes.

The `v0.82.0` tag points at a different commit
(`361e8131526dde17d1d0117a5697f1471d236912`), whose `8200.txt` is 1102
characters. `fdroidserver` truncates a changelog silently at the limit instead
of failing, so the longer file would not have broken the build, but the
visible notes would have been cut mid-sentence. The pinned commit has the same
application code as the tag, so both produce the same APK.

The recipe pins the **full commit hash** on purpose: a tag can be moved, a hash
cannot, and the buildserver needs an immutable revision.

## Autoupdate

Autoupdate is enabled and reads both values from `front/package.json`:

```yaml
AutoUpdateMode: Version
UpdateCheckMode: Tags ^v[\d.]+$
UpdateCheckData: front/package.json|"versionCode":\s*(\d+)|.|"version":\s*"([\d.]+)"
```

`UpdateCheckData` is required because `checkupdates` cannot evaluate the semver
formula in `build.gradle`: it only extracts values with regexes. That is why
`versionCode` is stored explicitly in `front/package.json` instead of being
derived. `build.gradle` still falls back to the formula
(`major * 100000 + minor * 100 + patch`) when the field is absent.

The tag pattern excludes `-rc` tags, which would otherwise collide on
versionCode.

## Release checklist (every release)

1. Bump **both** `"version"` and `"versionCode"` in `front/package.json`. They
   must stay consistent with each other:
   ```
   versionCode = major * 100000 + minor * 100 + patch
   0.76.4 → (0*100000)+(76*100)+4 = 7604
   1.0.0  → (1*100000)+(0*100)+0  = 100000
   ```
2. Add `changelogs/<versionCode>.txt` in both `en-US` and `es` (max 500 chars).
3. Add the release entry to the root `CHANGELOG.md`.
4. Commit, then tag and push — clean semver, no `-rc` suffix:
   ```bash
   git tag vX.Y.Z
   git push origin main vX.Y.Z
   ```
5. Build the signed release APK (see Build steps) and publish it as a GitHub
   release asset named `onespend-X.Y.Z.apk`, so the `Binaries` URL resolves:
   ```bash
   gh release create vX.Y.Z --repo dowardev/onespend \
     "/path/to/app-release.apk#onespend-X.Y.Z.apk"
   ```
   Verify the download works before moving on. Without this asset F-Droid
   still builds the version, but it cannot run the reproducible build check
   against our APK and signs with its own key, which breaks update
   compatibility with the other channels.
6. F-Droid's `checkupdates` bot reacts to the tag: it opens a merge request
   with the new build block ("bot: Update OneSpend to `<versionCode>`"), a
   maintainer merges it, and `master` ends up with the new block plus the
   `CurrentVersion` / `CurrentVersionCode` bump. **We do not open a merge
   request**: the bot races us, and a hand-made one that is cut from a master
   that already carries the new block ends up with a duplicate build block,
   which fails the schema validation with `non-unique elements`. If the bot
   ever does not pick the version up, open the merge request by hand, but
   branch from the current upstream `master` (not from a fork's own `master`,
   which lags behind) so the diff shows only the new build block, and pin the
   **full commit hash** instead of the tag.
   The exception is a version whose release notes at the tag commit are over
   the 500 characters the metadata spec allows and whose trimmed notes live
   in a later commit: the bot would pin the tag and the notes would be cut
   mid-sentence. Then open the merge request by hand first, pinned to the
   commit that carries the trimmed notes — the bot does not propose a version
   that already has a build block.
7. Wait for the buildserver. It compiles the recipe, runs the reproducible
   build check against our signed APK and only then publishes the version to
   the index. This takes **3 to 4 days** in practice: 0.79.0 took 4 days and
   0.80.0 took 3 days between the metadata commit and the APK appearing.
   Verify with:
   ```bash
   curl -sI https://f-droid.org/repo/com.dowardev.onespend_<versionCode>.apk | head -1
   ```
   A `404` means "not published yet", not "failed". The package page
   (https://f-droid.org/packages/com.dowardev.onespend/) shows the published
   version as *suggested* once the build lands.
8. Mirror the new metadata block into `fdroid/com.dowardev.onespend.yml` in
   this repo, so the mirror keeps matching the upstream metadata.

## Store metadata

Store metadata lives in the standard Triple-T / Fastlane layout, one directory
per locale, with the icon inside each locale:

```
front/android/app/fastlane/metadata/android/
├── en-US/
│   ├── title.txt, short_description.txt, full_description.txt
│   ├── changelogs/<versionCode>.txt
│   └── images/icon.png, images/phoneScreenshots/*.png
└── es/   (same)
```

- `short_description.txt` must stay under 80 characters and have no trailing dot.
- `full_description.txt` must not duplicate a name or summary line.
- The old layout with an `<applicationId>/` level in between is not detected.

## Signing model comparison

| Channel     | Signed with        | Update-compatible |
| ----------- | ------------------ | ----------------- |
| AppGallery  | Release keystore   | Yes               |
| Google Play | Release keystore   | Yes               |
| F-Droid     | Release keystore   | Yes, when the reproducible build check passes |

The Downloads page entry lives in
`front/src/views/info/DownloadsPage.vue` and is enabled (badge + download
link) since the app is live in the F-Droid index. The button opens the
package page (`https://f-droid.org/packages/com.dowardev.onespend/`), not a
versioned APK URL: the package page always serves the latest published build,
so the link never breaks while the buildserver is still compiling a new
version.

## What you never do

- Never open a merge request to `fdroiddata` for a version you already
  tagged: the `checkupdates` bot opens one on its own, and a duplicate block
  fails the schema validation. A merge request that only corrects the
  repository URLs (`Repo`, `Binaries`, `SourceCode`, `IssueTracker`) is the
  exception, because the bot cannot react to a tag it cannot see. So is a
  version whose trimmed release notes live in a commit after the tag: the
  block is then opened by hand, pinned to that commit, before the bot
  proposes its own.
- Never move a tag that a recipe already pins — submit a new version instead.
  The one exception is a tag that moved before the buildserver ever built
  it, when the pin moves with it to the same reachable revision: that is
  what happened with `v0.83.0`, whose block was pinned to a side branch
  commit and was re-pinned twice, to the commits of `main` that the tag was
  moved to, before the buildserver ever built it. A tag that F-Droid already
  built from must not move.
- Never commit a keystore or its passwords.
- Never enable the Downloads page F-Droid entry before the app is live in the
  F-Droid index, and never point it at a versioned APK URL: the package page
  is the only stable link.
- Never edit the version in `build.gradle`; `front/package.json` is the single
  source of truth for both `versionName` and `versionCode`.

## Where the pieces live

| Piece | Path |
| ----- | ---- |
| This guide | `fdroid/README.md` |
| Recipe (mirror of the submission) | `fdroid/com.dowardev.onespend.yml` |
| Store metadata | `front/android/app/fastlane/metadata/android/{en-US,es}/` |
| Downloads page entry | `front/src/views/info/DownloadsPage.vue` |
| Version source of truth | `front/package.json` (`version` + `versionCode`) |
