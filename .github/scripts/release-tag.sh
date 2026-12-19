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

# Los patrones llevan capturadas las partes de la version: el preflight
# deduce el piso publicado del historial de releases y necesita los numeros,
# no solo un si/no. Los grupos capturados no cambian el resultado de grep.
#
# release_version_pattern es la unica definicion de que es una release: el
# preflight la lee de este archivo en vez de copiar el patron, para que las
# dos copias no se separen nunca.
release_version_pattern='^v([0-9]+)\.([0-9]+)\.([0-9]+)(-(alpha|beta|rc|dryrun)\.[0-9]+)?$'
stable_version_pattern='^v([0-9]+)\.([0-9]+)\.([0-9]+)$'

tag="${2:-}"

case "${1:-}" in
  release)
    printf '%s' "$tag" | grep -Eq "$release_version_pattern"
    ;;
  stable)
    printf '%s' "$tag" | grep -Eq "$stable_version_pattern"
    ;;
  *)
    echo "usage: release-tag.sh release|stable <tag>" >&2
    exit 2
    ;;
esac
