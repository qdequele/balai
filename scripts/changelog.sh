#!/bin/bash
# Reads and stamps CHANGELOG.md for releases. Used by CI (.github/workflows/build.yml).
#
#   scripts/changelog.sh next              Version the "Unreleased" entries deserve, or nothing when there are none:
#                                          a minor bump with an Added, Changed, Removed or Deprecated section,
#                                          a patch bump otherwise (only Fixed or Security).
#   scripts/changelog.sh stamp <version>   Move the "Unreleased" entries under "## [<version>] - <today>".
#   scripts/changelog.sh notes <version>   Print the entries of that version.
set -euo pipefail

FILE="${CHANGELOG:-$(cd "$(dirname "$0")/.." && pwd)/CHANGELOG.md}"

# Text between a "## [name]" heading and the next heading or the link list.
section() {
  awk -v name="$1" '
    index($0, "## [" name "]") == 1 { on = 1; next }
    on && /^## \[/ { exit }
    on && /^\[[^]]+\]: / { exit }
    on { print }' "$FILE"
}

case "${1:-}" in
  next)
    unreleased="$(section Unreleased)"
    grep -q '^[-*] ' <<<"$unreleased" || exit 0
    last="$(sed -n 's/^## \[\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)\].*/\1/p' "$FILE" | head -1)"
    IFS=. read -r major minor patch <<<"${last:-0.0.0}"
    if grep -Eq '^### (Added|Changed|Removed|Deprecated)' <<<"$unreleased"; then
      echo "$major.$((minor + 1)).0"
    else
      echo "$major.$minor.$((patch + 1))"
    fi
    ;;
  stamp)
    version="${2:?usage: changelog.sh stamp <version>}"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "not a version: $version" >&2; exit 2; }
    grep -q '^## \[Unreleased\]' "$FILE" || { echo "no \"## [Unreleased]\" heading in $FILE" >&2; exit 1; }
    if grep -q "^## \[$version\]" "$FILE"; then echo "$version is already in $FILE" >&2; exit 1; fi
    awk -v heading="## [$version] - $(date -u +%Y-%m-%d)" '
      { print }
      /^## \[Unreleased\]/ && !done { print ""; print heading; done = 1 }' "$FILE" > "$FILE.tmp"
    mv "$FILE.tmp" "$FILE"
    ;;
  notes)
    section "${2:?usage: changelog.sh notes <version>}"
    ;;
  *)
    sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
    ;;
esac
