#!/bin/bash
# Build dependencies (must be installed on build machine):
#   apt install dpkg-dev      plus a working Docker
#
# The Caldera tree (built magma UI, atomic-red-team, Modbus plugin) is copied
# out of a fresh build of caldera/Dockerfile, so the deb carries the same
# version as Docker. That image is Debian with Python 3.11, so its Python
# packages can't run on the deb's Ubuntu 22.04 target; the same versions are
# installed into a virtualenv built on 22.04 instead.
#
# Set IMAGE=<name> to package an existing image instead of building one.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION=$(git -C "$REPO_ROOT" describe --tags --always 2>/dev/null \
    | sed 's/^v//' \
    | sed 's/-\([0-9]*\)-g/+\1+g/')
: "${VERSION:?could not determine the version from git}"
echo "Building grfics-caldera version: $VERSION"

PKG_NAME="grfics-caldera_${VERSION}_amd64"
DIST="$SCRIPT_DIR/dist"
STAGING="$DIST/staging/$PKG_NAME"

if [ -z "${IMAGE:-}" ]; then
    IMAGE=grfics-deb-build/caldera
    docker build -t "$IMAGE" "$REPO_ROOT/caldera"
fi

# --- Set up staging directory ---
rm -rf "${SCRIPT_DIR:?}/dist/staging/${PKG_NAME:?}"
mkdir -p "$STAGING/usr/src/caldera" "$STAGING/opt/grfics/caldera/go"

# --- Caldera tree and Go module cache from the image ---
# caldera-ot is the leftover clone the Modbus plugin was moved out of. The Go
# modules let Caldera compile its agents without internet access.
docker run --rm --entrypoint tar "$IMAGE" \
    -C /usr/src/app -c --exclude=./caldera-ot --exclude=.git \
    --exclude=__pycache__ . | tar -x -C "$STAGING/usr/src/caldera"
docker run --rm --entrypoint tar "$IMAGE" \
    -C /root/go -c --mode=u+w . | tar -x -C "$STAGING/opt/grfics/caldera/go"

for f in server.py conf/local.yml plugins/magma/dist/index.html \
         plugins/modbus/hook.py plugins/modbus/payloads/modbus_cli \
         plugins/atomic/data/atomic-red-team/atomics; do
    if [ ! -e "$STAGING/usr/src/caldera/$f" ]; then
        echo "ERROR: $f missing from $IMAGE" >&2
        exit 1
    fi
done

# Caldera and its users change these. Ship only the defaults; postinst puts
# them in place without overwriting edited ones.
DEFAULTS="$STAGING/usr/share/grfics/caldera"
mkdir -p "$DEFAULTS"
for f in local agents payloads; do
    mv "$STAGING/usr/src/caldera/conf/$f.yml" "$DEFAULTS/$f.yml"
done

# --- Python virtualenv, built at its final path on the target release ---
# Pin every package to the image's version, except the few whose release
# doesn't support 22.04's Python 3.10; pip picks the newest that does.
docker run --rm -i --entrypoint python3 "$IMAGE" - \
    > "$DIST/caldera-constraints.txt" <<'PY'
import sys
from importlib.metadata import distributions
from packaging.specifiers import SpecifierSet

for d in distributions(path=[p for p in sys.path if "/usr/local/" in p]):
    name = d.metadata["Name"]
    if SpecifierSet(d.metadata["Requires-Python"] or "").contains("3.10.12"):
        print(f"{name}=={d.version}")
    else:
        print(f"not pinning {name} {d.version}: needs a newer Python",
              file=sys.stderr)
PY
docker run --rm \
    -v "$DIST/caldera-constraints.txt:/constraints.txt:ro" \
    -v "$REPO_ROOT/caldera:/src:ro" \
    ubuntu:22.04 bash -c '
        set -e
        exec 3>&1 1>&2
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        apt-get install -y -qq --no-install-recommends \
            python3-venv python3-dev gcc g++ zlib1g-dev >/dev/null
        python3 -m venv /opt/grfics/caldera/venv
        /opt/grfics/caldera/venv/bin/pip install --no-cache-dir \
            -c /constraints.txt \
            -r /src/requirements.txt -r /src/plugins/emu/requirements.txt
        tar -C / -c opt/grfics/caldera/venv >&3
    ' | tar -x -C "$STAGING"

# --- DEBIAN control files ---
cp -r "$SCRIPT_DIR/caldera/DEBIAN" "$STAGING/DEBIAN"
sed -i "s/^Version:.*/Version: $VERSION/" "$STAGING/DEBIAN/control"
chmod 755 "$STAGING/DEBIAN/postinst" "$STAGING/DEBIAN/prerm" "$STAGING/DEBIAN/postrm"

# --- Systemd units ---
mkdir -p "$STAGING/lib/systemd/system"
cp "$SCRIPT_DIR/caldera/systemd/"*.service "$STAGING/lib/systemd/system/"

# --- Init script ---
mkdir -p "$STAGING/usr/lib/grfics"
cp "$SCRIPT_DIR/caldera/usr/lib/grfics/caldera-init.sh" "$STAGING/usr/lib/grfics/"
chmod 755 "$STAGING/usr/lib/grfics/caldera-init.sh"

# --- Build ---
dpkg-deb -Zzstd -z9 --build --root-owner-group "$STAGING" "$DIST/${PKG_NAME}.deb"

echo ""
echo "Package built: $DIST/${PKG_NAME}.deb"
dpkg-deb -I "$DIST/${PKG_NAME}.deb"
