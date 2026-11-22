#!/bin/bash
# Writes the Sparkle appcast for one release.
# Usage: scripts/make-appcast.sh <short version> <build number> <zip url> '<sign_update output>' <out.xml>
# The sign_update output is the enclosure attributes it prints:
#   sparkle:edSignature="..." length="..."
set -euo pipefail
SHORT="$1" BUILD="$2" URL="$3" SIGNATURE="$4" OUT="$5"

[[ "$BUILD" =~ ^[0-9]+$ ]] || { echo "build number must be an integer: $BUILD" >&2; exit 1; }
[[ "$SIGNATURE" == *'sparkle:edSignature="'*'"'* && "$SIGNATURE" == *'length="'*'"'* ]] || {
    echo "unexpected sign_update output: $SIGNATURE" >&2; exit 1; }

RELEASE_PAGE="https://github.com/qdequele/range-ta-chambre/releases/tag/v${SHORT}"
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

cat > "$OUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Range ta chambre</title>
    <link>https://github.com/qdequele/range-ta-chambre</link>
    <item>
      <title>Version ${SHORT}</title>
      <pubDate>${PUB_DATE}</pubDate>
      <link>${RELEASE_PAGE}</link>
      <sparkle:version>${BUILD}</sparkle:version>
      <sparkle:shortVersionString>${SHORT}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="${URL}" ${SIGNATURE} type="application/octet-stream"/>
    </item>
  </channel>
</rss>
XML
xmllint --noout "$OUT"
echo "Wrote $OUT"
