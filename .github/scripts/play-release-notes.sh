#!/usr/bin/env bash
# Prepares the release notes that Google Play accepts, for one versionCode.
#
# Two facts about Play drive this script:
#
# 1. The listing locales the repository uses are `en-US` and `es`, and Play
#    only accepts `es-ES`, `es-419` and `es-US`. Uploading the shared
#    directory as-is makes the whole Play edit fail.
# 2. A release only keeps the notes that arrive with its binary. A note added
#    to an already published release is discarded, so the notes have to
#    travel inside the same Play edit as the upload.
#
# So the upload receives a metadata path of its own: the changelog of the
# published versionCode, in the locales Play accepts, and nothing else. The
# historical changelogs are left out on purpose: their versionCodes are
# already consumed and re-sending them fails the edit.
#
# The script owns the directory it writes: it creates a fresh one under the
# temporary root and prints its path. It never removes a path it did not
# create, so a wrong argument can not destroy the source notes.
#
# Every locale Play needs has to be there. A partial set would publish the
# release with partial release notes, so it fails instead.
#
# Usage: play-release-notes.sh <versionCode> [sourceDir]
#
#   sourceDir  defaults to front/android/app/fastlane/metadata/android
#
# Prints: the metadata path to hand to `fastlane supply --metadata_path`.

set -euo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
  echo "usage: $(basename "$0") <versionCode> [sourceDir]" >&2
  exit 2
fi

version_code="$1"
source_dir="${2:-front/android/app/fastlane/metadata/android}"

# The locales the release notes have to cover.
required_play_locales="en-US es-ES"

if ! printf '%s' "$version_code" | grep -qE '^[0-9]+$'; then
  echo "::error::the versionCode is not an integer (got '$version_code')" >&2
  exit 1
fi

if [ ! -d "$source_dir" ]; then
  echo "::error::the metadata source directory does not exist: $source_dir" >&2
  exit 1
fi

# `es` is the locale the repository uses; Play does not accept it.
play_locale_for() {
  case "$1" in
    es) printf 'es-ES' ;;
    *) printf '%s' "$1" ;;
  esac
}

destination_dir="$(mktemp -d "${TMPDIR:-/tmp}/play-notes-XXXXXX")"

prepared=""
for source_locale_dir in "$source_dir"/*/; do
  [ -d "$source_locale_dir" ] || continue
  source_locale="$(basename "$source_locale_dir")"
  target_locale="$(play_locale_for "$source_locale")"
  case " $required_play_locales " in
    *" $target_locale "*) ;;
    *) continue ;;
  esac
  source_file="$source_locale_dir/changelogs/$version_code.txt"
  if [ ! -f "$source_file" ]; then
    continue
  fi
  mkdir -p "$destination_dir/$target_locale/changelogs"
  cp "$source_file" "$destination_dir/$target_locale/changelogs/$version_code.txt"
  prepared="$prepared $target_locale"
done

missing=""
for locale in $required_play_locales; do
  case " $prepared " in
    *" $locale "*) ;;
    *) missing="$missing $locale" ;;
  esac
done

if [ -n "$missing" ]; then
  echo "::error::the release notes for versionCode $version_code are missing for the locales:$missing" >&2
  exit 1
fi

echo "$destination_dir"
