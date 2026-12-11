#!/usr/bin/env bash
# Writes a one-item Sparkle appcast for the given release.
#   usage: scripts/make-appcast.sh <version> <build> <zip-path> <ed-signature> <download-url> > appcast.xml
set -euo pipefail
version="$1"; build="$2"; zip="$3"; signature="$4"; url="$5"
length=$(stat -f%z "$zip" 2>/dev/null || stat -c%s "$zip")
date=$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")
cat <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>boid</title>
    <item>
      <title>boid ${version}</title>
      <pubDate>${date}</pubDate>
      <sparkle:version>${build}</sparkle:version>
      <sparkle:shortVersionString>${version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="${url}" length="${length}" type="application/octet-stream" sparkle:edSignature="${signature}"/>
    </item>
  </channel>
</rss>
XML
