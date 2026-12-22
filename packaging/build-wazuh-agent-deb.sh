#!/bin/bash
# Build dependencies (must be installed on build machine):
#   apt install dpkg-dev
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION=$(git -C "$REPO_ROOT" describe --tags --always 2>/dev/null \
    | sed 's/^v//' \
    | sed 's/-\([0-9]*\)-g/+\1+g/')
: "${VERSION:?could not determine the version from git}"
echo "Building grfics-wazuh-agent version: $VERSION"

# Agent and manager versions must match; see router/Dockerfile
WAZUH_VERSION=$(grep -oE 'wazuh-manager=[0-9.]+-[0-9]+' "$REPO_ROOT/wazuh/Dockerfile" \
    | head -1 | cut -d= -f2)
: "${WAZUH_VERSION:?no wazuh-manager version pinned in wazuh/Dockerfile}"

PKG_NAME="grfics-wazuh-agent_${VERSION}_all"
DIST="$SCRIPT_DIR/dist"
STAGING="$DIST/staging/$PKG_NAME"

rm -rf "${SCRIPT_DIR:?}/dist/staging/${PKG_NAME:?}"
mkdir -p "$STAGING/usr/lib/grfics"
cp -r "$SCRIPT_DIR/wazuh-agent/DEBIAN" "$STAGING/DEBIAN"
sed -i -e "s/^Version:.*/Version: $VERSION/" \
       -e "s/wazuh-agent (= [^)]*)/wazuh-agent (= $WAZUH_VERSION)/" \
    "$STAGING/DEBIAN/control"
chmod 755 "$STAGING/DEBIAN/postinst" "$STAGING/DEBIAN/prerm"
cp "$SCRIPT_DIR/wazuh-agent/usr/lib/grfics/wazuh-agent-configure.py" "$STAGING/usr/lib/grfics/"
chmod 755 "$STAGING/usr/lib/grfics/wazuh-agent-configure.py"

dpkg-deb --build --root-owner-group "$STAGING" "$DIST/${PKG_NAME}.deb"
echo "Package built: $DIST/${PKG_NAME}.deb"
