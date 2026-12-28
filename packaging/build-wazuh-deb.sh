#!/bin/bash
# Build dependencies (must be installed on build machine):
#   apt install dpkg-dev curl
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION=$(git -C "$REPO_ROOT" describe --tags --always 2>/dev/null \
    | sed 's/^v//' \
    | sed 's/-\([0-9]*\)-g/+\1+g/')
: "${VERSION:?could not determine the version from git}"
echo "Building grfics-wazuh version: $VERSION"

WAZUH_VERSION=$(grep -oE 'wazuh-manager=[0-9.]+-[0-9]+' "$REPO_ROOT/wazuh/Dockerfile" \
    | head -1 | cut -d= -f2)
: "${WAZUH_VERSION:?no wazuh-manager version pinned in wazuh/Dockerfile}"
RELEASE=${WAZUH_VERSION%-*}

PKG_NAME="grfics-wazuh_${VERSION}_all"
DIST="$SCRIPT_DIR/dist"
STAGING="$DIST/staging/$PKG_NAME"
SHARE="$STAGING/usr/share/grfics/wazuh"
ENTRYPOINT="$REPO_ROOT/wazuh/entrypoint.sh"

rm -rf "${SCRIPT_DIR:?}/dist/staging/${PKG_NAME:?}"
mkdir -p "$SHARE" "$STAGING/usr/lib/grfics" "$STAGING/lib/systemd/system"
cp -r "$SCRIPT_DIR/wazuh/DEBIAN" "$STAGING/DEBIAN"
sed -i -e "s/^Version:.*/Version: $VERSION/" \
       -e "s/(= [0-9.]*-[0-9]*)/(= $WAZUH_VERSION)/g" "$STAGING/DEBIAN/control"
chmod 755 "$STAGING/DEBIAN/postinst" "$STAGING/DEBIAN/prerm" "$STAGING/DEBIAN/postrm"

# --- Configuration, rules and decoders shared with Docker ---
cp "$REPO_ROOT"/wazuh/{config.yml,opensearch.yml,opensearch_dashboards.yml,local_rules.xml,local_decoder.xml} "$SHARE/"
cp "$REPO_ROOT/wazuh/alerts-indexer.py" "$STAGING/usr/lib/grfics/"

# The retention policy and stale-index check are embedded in entrypoint.sh;
# take them from there so there is only one copy to maintain.
python3 - "$ENTRYPOINT" "$SHARE" <<'PY'
import json, re, sys
src, share = open(sys.argv[1]).read(), sys.argv[2]
policy = re.search(r"_ism/policies/wazuh-alerts-retention.*?-d '(\{.*?\n\})'", src, re.S)
stale = re.search(r'OSD_INDEX:-\.kibana\}" python3 - <<\'PYEOF\'[^\n]*\n(.*?\n)PYEOF\n', src, re.S)
if not policy or not stale:
    sys.exit("ERROR: entrypoint.sh changed; update the extraction in build-wazuh-deb.sh")
json.loads(policy[1])
compile(stale[1], "osd-stale-index.py", "exec")
open(f"{share}/retention-policy.json", "w").write(policy[1] + "\n")
open(f"{share}/osd-stale-index.py", "w").write(stale[1])
PY

# --- Fetched here so the target doesn't have to ---
curl -fsS "https://packages.wazuh.com/${RELEASE%.*}/wazuh-certs-tool.sh" \
    -o "$SHARE/wazuh-certs-tool.sh"
curl -fsS "https://raw.githubusercontent.com/wazuh/wazuh/v$RELEASE/extensions/elasticsearch/7.x/wazuh-template.json" \
    -o "$SHARE/wazuh-template.json"

cp "$SCRIPT_DIR"/wazuh/usr/lib/grfics/* "$STAGING/usr/lib/grfics/"
chmod 755 "$STAGING"/usr/lib/grfics/*
cp -r "$SCRIPT_DIR"/wazuh/systemd/* "$STAGING/lib/systemd/system/"

dpkg-deb --build --root-owner-group "$STAGING" "$DIST/${PKG_NAME}.deb"
echo "Package built: $DIST/${PKG_NAME}.deb"
