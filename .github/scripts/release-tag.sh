#!/usr/bin/env bash
# Grammar of the release tags, in a single place.
#
# The workflow gate (release_gate) and the Play preflight have to agree on
# what a release is: if the two copies of the pattern drift apart, the
# workflow can select a release that the preflight then rejects (or the
# other way around), and the failure shows up in the upload and not in the
# gate.
#
# Usage:
#   bash .github/scripts/release-tag.sh release <tag>   -> 0 if it is a release
#   bash .github/scripts/release-tag.sh stable <tag>    -> 0 if it is a stable release
#
# "release" accepts the prereleases (vX.Y.Z-rc.1): they are published to
# F-Droid.
# "stable" only accepts the exact vX.Y.Z: those are the ones that reach
# Google Play, because Play publishes one version per release.

set -uo pipefail

release_tag_pattern='^v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc|dryrun)\.[0-9]+)?$'
stable_release_tag_pattern='^v[0-9]+\.[0-9]+\.[0-9]+$'

tag="${2:-}"

case "${1:-}" in
  release)
    printf '%s' "$tag" | grep -Eq "$release_tag_pattern"
    ;;
  stable)
    printf '%s' "$tag" | grep -Eq "$stable_release_tag_pattern"
    ;;
  *)
    echo "usage: release-tag.sh release|stable <tag>" >&2
    exit 2
    ;;
esac
