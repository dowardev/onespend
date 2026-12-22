#!/usr/bin/env bash
#
# The body of the GitHub release is the entry of the changelog of the
# monorepo: one release, one entry, and the entry describes what the whole
# monorepo deploy did.
#
# The entry of the changelog nests its sections under the version heading;
# the body of the release shows them one level up, the same way the body of
# the previous releases does.
#
# Usage: github-release-notes.sh <version> [changelog]
#
# The version is the one of the package (0.83.0), not the one of the tag
# (v0.83.0).

set -euo pipefail

version="${1:-}"
changelog="${2:-CHANGELOG.md}"

if [ -z "$version" ]; then
  echo "::error::the version is empty: there is no release to describe" >&2
  exit 1
fi

if [ ! -f "$changelog" ]; then
  echo "::error::the changelog '$changelog' was not found" >&2
  exit 1
fi

# The changelog is read as markdown: a regular expression over the text
# would have to know how the headings are written.
if ! python3 - "$version" "$changelog" <<'PY'
import re
import sys

version, path = sys.argv[1], sys.argv[2]

with open(path, encoding="utf-8") as handle:
    lines = handle.read().splitlines()

heading = re.compile(r"^## \[v%s\](\s|$)" % re.escape(version))

start = None
for index, line in enumerate(lines):
    if heading.match(line):
        start = index + 1
        break

if start is None:
    sys.stderr.write("the changelog has no entry for the version %s\n" % version)
    sys.exit(1)

# The entry ends where the next version starts.
end = len(lines)
for index in range(start, len(lines)):
    if lines[index].startswith("## ["):
        end = index
        break

body = []
for line in lines[start:end]:
    if line.startswith("#### "):
        body.append("### " + line[5:])
    elif line.startswith("### "):
        body.append("## " + line[4:])
    else:
        body.append(line)

notes = "\n".join(body).strip("\n")
if not notes:
    sys.stderr.write("the entry of the version %s is empty\n" % version)
    sys.exit(1)

print(notes)
PY
then
  echo "::error::the notes of the version $version could not be read from '$changelog'" >&2
  exit 1
fi
