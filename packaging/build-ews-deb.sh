#!/bin/bash
# Build dependencies (must be installed on build machine):
#   apt install dpkg-dev      plus a working Docker
#
# The workstation image is Ubuntu 22.04, the same as the deb's target, so the
# OpenPLC Editor, noVNC, Python 3.9 and Firefox are copied straight out of a
# fresh build of workstation/Dockerfile. That keeps the deb identical to the
# Docker version, and means the target needs nothing beyond Ubuntu's own
# repositories. (postinst cannot fetch them itself: apt holds the dpkg lock.)
#
# Set IMAGE=<name> to package an existing image instead of building one.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION=$(git -C "$REPO_ROOT" describe --tags --always 2>/dev/null \
    | sed 's/^v//' \
    | sed 's/-\([0-9]*\)-g/+\1+g/')
: "${VERSION:?could not determine the version from git}"
echo "Building grfics-ews version: $VERSION"

PKG_NAME="grfics-ews_${VERSION}_amd64"
DIST="$SCRIPT_DIR/dist"
STAGING="$DIST/staging/$PKG_NAME"

if [ -z "${IMAGE:-}" ]; then
    IMAGE=grfics-deb-build/ews
    docker build -t "$IMAGE" "$REPO_ROOT/workstation"
fi

# --- Set up staging directory ---
rm -rf "${SCRIPT_DIR:?}/dist/staging/${PKG_NAME:?}"
mkdir -p "$STAGING"

# --- Files from the image ---
# dpkg -L lists directories too; keep only files and symlinks so tar doesn't
# recurse into all of /usr. The engineer's home becomes a template that
# postinst copies without overwriting the student's own changes.
docker run --rm -i --entrypoint bash "$IMAGE" -s <<'IN' \
    | tar -x -C "$STAGING" --transform 's,^home/engineer,opt/grfics/ews/home,S'
set -euo pipefail
{
    dpkg -L firefox python3.9 python3.9-minimal python3.9-venv python3.9-distutils \
            python3.9-lib2to3 python3.9-dev libpython3.9 libpython3.9-minimal \
            libpython3.9-stdlib libpython3.9-dev \
        | grep -vE '^/usr/share/(doc|lintian|apport)/|^/etc/apport/' \
        | sort -u \
        | while read -r f; do
              if [ -L "$f" ] || [ -f "$f" ]; then echo "$f"; fi
          done
    echo /opt/OpenPLC_Editor
    echo /opt/noVNC
    echo /opt/noise_floor
    echo /home/engineer
} | tar -c --exclude=.git --exclude=.gnupg --exclude=.DS_Store -T -
IN

for f in opt/OpenPLC_Editor/editor/arduino/bin/iec2c \
         opt/OpenPLC_Editor/.venv/bin/python \
         opt/noVNC/utils/novnc_proxy opt/noVNC/utils/websockify/run \
         opt/noise_floor/ews_nudge.py usr/bin/python3.9 usr/lib/firefox/firefox \
         opt/grfics/ews/home/Desktop/chemical/plc.xml; do
    if [ ! -e "$STAGING/$f" ] && [ ! -L "$STAGING/$f" ]; then
        echo "ERROR: /$f missing from $IMAGE" >&2
        exit 1
    fi
done

# Point Firefox at the profile holding the PLC bookmark; without this it makes
# a new, empty one. 4F96D1932A9F858E is its hash of /usr/lib/firefox.
cp -r "$SCRIPT_DIR/ews/home/." "$STAGING/opt/grfics/ews/home/"

# --- DEBIAN control files ---
cp -r "$SCRIPT_DIR/ews/DEBIAN" "$STAGING/DEBIAN"
sed -i "s/^Version:.*/Version: $VERSION/" "$STAGING/DEBIAN/control"
chmod 755 "$STAGING/DEBIAN/postinst" "$STAGING/DEBIAN/prerm"

# --- Dedicated supervisord config ---
mkdir -p "$STAGING/etc/grfics"
cp "$SCRIPT_DIR/ews/etc/grfics/ews-supervisord.conf" \
   "$STAGING/etc/grfics/ews-supervisord.conf"

# --- Systemd units ---
mkdir -p "$STAGING/lib/systemd/system"
cp "$SCRIPT_DIR/ews/systemd/"*.service "$STAGING/lib/systemd/system/"

# --- Init script ---
mkdir -p "$STAGING/usr/lib/grfics"
cp "$SCRIPT_DIR/ews/usr/lib/grfics/ews-init.sh" "$STAGING/usr/lib/grfics/"
chmod 755 "$STAGING/usr/lib/grfics/ews-init.sh"

# --- Build ---
dpkg-deb -Zzstd -z9 --build --root-owner-group "$STAGING" "$DIST/${PKG_NAME}.deb"

echo ""
echo "Package built: $DIST/${PKG_NAME}.deb"
dpkg-deb -I "$DIST/${PKG_NAME}.deb"
