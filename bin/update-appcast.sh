#!/usr/bin/env bash
# Adds the <item> for the just-released version as the last item of appcast.xml.
#
# Usage:   ./bin/update-appcast.sh <version> <sign_update-output>
# Example: ./bin/update-appcast.sh 0.2.0 'sparkle:edSignature="..." length="12345"'
#
# The second argument is the verbatim stdout of Sparkle's `sign_update` tool
# (a single line: `sparkle:edSignature="..." length="..."`). The enclosure URL
# is derived from the version and points at the copy the release workflow
# publishes to GitHub Pages (the repo itself may be private).
#
# Safe to run again for the same version (a rerun of a failed release): the
# version's existing item is replaced, so the new build's signature wins and
# the feed never lists one version twice. It refuses a version older than the
# newest one in the feed. Each Pages deploy replaces the whole site, so
# republishing an old release would take down the newer zip the feed offers.

set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "Usage: $0 <version> <sign_update-output>" >&2
    exit 1
fi

VERSION="$1"
SIG_LINE="$2"
PAGES_BASE="https://forefront-ignite.github.io/tidsmaskinen"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APPCAST="$ROOT/appcast.xml"

if [[ ! -f "$APPCAST" ]]; then
    echo "Error: $APPCAST not found" >&2
    exit 1
fi

PUB_DATE=$(LC_TIME=C TZ=UTC date "+%a, %d %b %Y %H:%M:%S +0000")
ENCLOSURE_URL="$PAGES_BASE/releases/v$VERSION/Tidsmaskinen.zip"

NEW_ITEM=$(cat <<EOF
        <item>
            <title>Version $VERSION</title>
            <sparkle:version>$VERSION</sparkle:version>
            <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
            <pubDate>$PUB_DATE</pubDate>
            <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
            <enclosure url="$ENCLOSURE_URL" $SIG_LINE type="application/octet-stream" />
        </item>
EOF
)

APPCAST_PATH="$APPCAST" NEW_ITEM="$NEW_ITEM" VERSION="$VERSION" python3 - <<'PY'
import os, re, sys

path = os.environ['APPCAST_PATH']
item = os.environ['NEW_ITEM']
version = os.environ['VERSION']

with open(path, 'r', encoding='utf-8') as f:
    content = f.read()

def key(v):
    return tuple(int(p) for p in re.findall(r'\d+', v))

listed = re.findall(r'<sparkle:version>([^<]+)</sparkle:version>', content)
newer = [v for v in listed if key(v) > key(version)]
if newer:
    sys.exit(f"appcast.xml already offers {max(newer, key=key)}, newer than {version}: "
             "republishing would replace the newer zip on Pages. Cut a new tag instead.")

# Drop this version's earlier item (a rerun), staying inside one <item>.
content = re.sub(
    r'[ \t]*<item>(?:(?!</item>).)*?<sparkle:version>' + re.escape(version)
    + r'</sparkle:version>.*?</item>[ \t]*\n?',
    '', content, flags=re.S)

# Insert just before </channel> so items follow the channel metadata.
# Sparkle picks the highest <sparkle:version> regardless of order.
m = re.search(r'[ \t]*</channel>', content)
if not m:
    sys.exit("appcast.xml: could not locate closing </channel> tag")
content = content[:m.start()] + item.rstrip() + "\n" + content[m.start():]

with open(path, 'w', encoding='utf-8') as f:
    f.write(content)
PY

echo "Wrote the item for v$VERSION to appcast.xml"
