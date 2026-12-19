#!/usr/bin/env bash
# Gramática de las tags de release, en un solo lugar.
#
# El gate del workflow (release_gate) y el preflight de Play tienen que
# coincidir en qué es una release: si las dos copias del patrón se separan,
# el workflow puede seleccionar una release que el preflight después rechaza
# (o al revés), y el fallo aparece en el upload y no en el gate.
#
# Uso:
#   bash .github/scripts/release-tag.sh release <tag>   -> 0 si es una release
#   bash .github/scripts/release-tag.sh stable <tag>    -> 0 si es una release estable
#
# "release" acepta las prereleases (vX.Y.Z-rc.1): se publican a F-Droid.
# "stable" solo acepta las exactas vX.Y.Z: son las que llegan a Google Play,
# porque Play publica una version por release.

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
