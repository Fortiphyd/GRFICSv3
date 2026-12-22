#!/bin/bash
# Build dependencies (must be installed on build machine):
#   apt install dpkg-dev git python3-pip
#
# Unlike the other packages, this one targets Kali rolling, not Ubuntu: the
# attack tools come from Kali's own repositories through Depends. Only what
# Kali doesn't package is bundled: noVNC, and the pymodbus 3.9.2 that
# attacker/Dockerfile pins.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION=$(git -C "$REPO_ROOT" describe --tags --always 2>/dev/null \
    | sed 's/^v//' \
    | sed 's/-\([0-9]*\)-g/+\1+g/')
: "${VERSION:?could not determine the version from git}"
echo "Building grfics-kali version: $VERSION"

# Read the pin from the Dockerfile so the two can't drift apart
PYMODBUS=$(grep -oE 'pip install .*pymodbus==[0-9.]+' \
    "$REPO_ROOT/attacker/Dockerfile" | grep -oE 'pymodbus==[0-9.]+')
: "${PYMODBUS:?no pymodbus version pinned in attacker/Dockerfile}"

PKG_NAME="grfics-kali_${VERSION}_amd64"
DIST="$SCRIPT_DIR/dist"
STAGING="$DIST/staging/$PKG_NAME"

# --- Set up staging directory ---
rm -rf "${SCRIPT_DIR:?}/dist/staging/${PKG_NAME:?}"
mkdir -p "$STAGING/opt/grfics/kali" "$STAGING/usr/local/bin" \
         "$STAGING/usr/lib/grfics" "$STAGING/lib/systemd/system"

# --- DEBIAN control files ---
cp -r "$SCRIPT_DIR/kali/DEBIAN" "$STAGING/DEBIAN"
sed -i "s/^Version:.*/Version: $VERSION/" "$STAGING/DEBIAN/control"
chmod 755 "$STAGING"/DEBIAN/{preinst,postinst,prerm,postrm}

# --- noVNC, branded as in attacker/Dockerfile ---
git clone -q --depth 1 https://github.com/novnc/noVNC.git "$STAGING/opt/noVNC"
git clone -q --depth 1 https://github.com/novnc/websockify \
    "$STAGING/opt/noVNC/utils/websockify"
find "$STAGING/opt/noVNC" -name .git -prune -exec rm -rf {} +
cp "$REPO_ROOT/attacker/index.html" "$REPO_ROOT/attacker/sword.svg" \
   "$STAGING/opt/noVNC/"
sed -i -e '/<link rel="icon"/d' \
    -e 's|<title>[^<]*</title>|<title>Attacker Workstation</title>|' \
    -e 's|</head>|<link rel="icon" type="image/svg+xml" href="sword.svg"></head>|' \
    "$STAGING/opt/noVNC/vnc.html"

# --- Cyber-inject tooling ---
mkdir -p "$STAGING/opt/cyber_injects"
cp "$REPO_ROOT/attacker/cyber_injects/"*.py "$STAGING/opt/cyber_injects/"
printf '#!/bin/sh\nexec python3 /opt/cyber_injects/mystery_attack.py "$@"\n' \
    > "$STAGING/usr/local/bin/mystery-attack"
chmod 755 "$STAGING/usr/local/bin/mystery-attack"

# pymodbus is pure Python, so it can live outside any versioned directory and
# keep working when Kali moves to a new Python. The .pth makes it importable
# everywhere, as in Docker; the symlink makes the injects use this copy even
# if Kali's own, incompatible python3-pymodbus is installed.
pip3 install -q --no-deps --no-compile --target "$STAGING/opt/grfics/kali/python" "$PYMODBUS"
ln -s /opt/grfics/kali/python/pymodbus "$STAGING/opt/cyber_injects/pymodbus"
mkdir -p "$STAGING/usr/lib/python3/dist-packages"
echo /opt/grfics/kali/python \
    > "$STAGING/usr/lib/python3/dist-packages/grfics-kali.pth"

# --- Desktop settings for the kali user (postinst copies them) ---
HOME_TEMPLATE="$STAGING/opt/grfics/kali/home"
mkdir -p "$HOME_TEMPLATE/.config/autostart"
XFCONF="$HOME_TEMPLATE/.config/xfce4/xfconf/xfce-perchannel-xml"
mkdir -p "$XFCONF"
cp "$REPO_ROOT/attacker/default.xml" "$XFCONF/xfce4-panel.xml"
for f in xfce4-screensaver xfce4-power-manager light-locker; do
    printf '[Desktop Entry]\nType=Application\nName=%s\nHidden=true\n' "$f" \
        > "$HOME_TEMPLATE/.config/autostart/$f.desktop"
done

# Lock commands become no-ops: a locked screen is a dead end over noVNC
# (preinst diverts the real ones)
mkdir -p "$STAGING/usr/bin"
for f in xflock4 xfce4-screensaver-command; do
    printf '#!/bin/sh\nexit 0\n' > "$STAGING/usr/bin/$f"
    chmod 755 "$STAGING/usr/bin/$f"
done

# --- System configuration, units, init script ---
cp -r "$SCRIPT_DIR/kali/etc" "$STAGING/etc"
chmod 440 "$STAGING/etc/sudoers.d/grfics-kali"
cp "$SCRIPT_DIR/kali/systemd/"*.service "$STAGING/lib/systemd/system/"
cp "$SCRIPT_DIR/kali/usr/lib/grfics/kali-init.sh" "$STAGING/usr/lib/grfics/"
chmod 755 "$STAGING/usr/lib/grfics/kali-init.sh"

# --- Build ---
dpkg-deb --build --root-owner-group "$STAGING" "$DIST/${PKG_NAME}.deb"

echo ""
echo "Package built: $DIST/${PKG_NAME}.deb"
dpkg-deb -I "$DIST/${PKG_NAME}.deb"
