#!/bin/bash
# Build dependencies (must be installed on build machine):
#   apt install dpkg-dev curl gnupg
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION=$(git -C "$REPO_ROOT" describe --tags --always 2>/dev/null \
    | sed 's/^v//' \
    | sed 's/-\([0-9]*\)-g/+\1+g/')
: "${VERSION:?could not determine the version from git}"
echo "Building grfics-wazuh-repo version: $VERSION"

# The version Docker pins; see wazuh/Dockerfile for why it must not drift
WAZUH_VERSION=$(grep -oE 'wazuh-manager=[0-9.]+-[0-9]+' "$REPO_ROOT/wazuh/Dockerfile" \
    | head -1 | cut -d= -f2)
: "${WAZUH_VERSION:?no wazuh-manager version pinned in wazuh/Dockerfile}"

PKG_NAME="grfics-wazuh-repo_${VERSION}_all"
DIST="$SCRIPT_DIR/dist"
STAGING="$DIST/staging/$PKG_NAME"

rm -rf "${SCRIPT_DIR:?}/dist/staging/${PKG_NAME:?}"
mkdir -p "$STAGING/usr/share/keyrings" "$STAGING/etc/apt/sources.list.d" \
         "$STAGING/etc/apt/preferences.d"
cp -r "$SCRIPT_DIR/wazuh-repo/DEBIAN" "$STAGING/DEBIAN"
sed -i "s/^Version:.*/Version: $VERSION/" "$STAGING/DEBIAN/control"

curl -fsS https://packages.wazuh.com/key/GPG-KEY-WAZUH \
    | gpg --dearmor > "$STAGING/usr/share/keyrings/grfics-wazuh.gpg"
echo "deb [signed-by=/usr/share/keyrings/grfics-wazuh.gpg] https://packages.wazuh.com/4.x/apt/ stable main" \
    > "$STAGING/etc/apt/sources.list.d/grfics-wazuh.list"
cat > "$STAGING/etc/apt/preferences.d/grfics-wazuh" <<PIN
Package: wazuh-indexer wazuh-manager wazuh-dashboard wazuh-agent
Pin: version $WAZUH_VERSION
Pin-Priority: 1001
PIN

dpkg-deb --build --root-owner-group "$STAGING" "$DIST/${PKG_NAME}.deb"
echo "Package built: $DIST/${PKG_NAME}.deb"
