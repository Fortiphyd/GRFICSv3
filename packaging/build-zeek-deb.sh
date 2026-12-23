#!/bin/bash
# Build dependencies (must be installed on build machine):
#   apt install dpkg-dev      plus a working Docker
#
# Copies Zeek and its Modbus parser out of a fresh build of zeek/Dockerfile.
# That image is Debian 13, newer than the deb's Ubuntu 22.04 target, so the
# system libraries Zeek links to come along, and a wrapper starts it with
# them. The target's own libraries are never touched or used.
#
# Set IMAGE=<name> to package an existing image instead of building one.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION=$(git -C "$REPO_ROOT" describe --tags --always 2>/dev/null \
    | sed 's/^v//' \
    | sed 's/-\([0-9]*\)-g/+\1+g/')
: "${VERSION:?could not determine the version from git}"
echo "Building grfics-zeek version: $VERSION"

PKG_NAME="grfics-zeek_${VERSION}_amd64"
DIST="$SCRIPT_DIR/dist"
STAGING="$DIST/staging/$PKG_NAME"

if [ -z "${IMAGE:-}" ]; then
    IMAGE=grfics-deb-build/zeek
    docker build -t "$IMAGE" "$REPO_ROOT/zeek"
fi

rm -rf "${SCRIPT_DIR:?}/dist/staging/${PKG_NAME:?}"
mkdir -p "$STAGING/usr/local/zeek/syslib" "$STAGING/usr/local/zeek/logs" \
         "$STAGING/usr/lib/grfics" "$STAGING/lib/systemd/system" "$STAGING/etc/default"

# --- Zeek and its scripts; headers, tests and zkg's clones aren't needed ---
docker run --rm --entrypoint bash "$IMAGE" -c \
    'cd /usr/local/zeek && tar -c bin/zeek bin/zeek-cut share/zeek lib/*.so*' \
    | tar -x -C "$STAGING/usr/local/zeek"

# --- System libraries (dereferenced), including the loader itself ---
docker run --rm -i --entrypoint bash "$IMAGE" -s <<'IN' | tar -x -C "$STAGING/usr/local/zeek/syslib"
set -euo pipefail
mkdir /tmp/syslib
{ ldd /usr/local/zeek/bin/zeek; ldd /usr/local/zeek/bin/zeek-cut; } \
    | grep -oE '/[^ ]+\.so[^ ]*' | grep -v '^/usr/local/zeek/' | sort -u \
    | xargs cp -L -t /tmp/syslib
tar -C /tmp/syslib -c .
IN

for f in zeek zeek-cut; do
    mv "$STAGING/usr/local/zeek/bin/$f" "$STAGING/usr/local/zeek/bin/$f.bin"
    cat > "$STAGING/usr/local/zeek/bin/$f" <<WRAP
#!/bin/sh
# Passing the library path to the loader, rather than through the
# environment, keeps it away from the programs Zeek itself starts.
Z=/usr/local/zeek
exec "\$Z/syslib/ld-linux-x86-64.so.2" --library-path "\$Z/lib:\$Z/syslib" "\$Z/bin/$f.bin" "\$@"
WRAP
    chmod 755 "$STAGING/usr/local/zeek/bin/$f"
done

for f in share/zeek/site/packages/icsnpp-modbus/__load__.zeek \
         share/zeek/site/local.zeek syslib/ld-linux-x86-64.so.2 lib/libbroker.so.4; do
    if [ ! -e "$STAGING/usr/local/zeek/$f" ]; then
        echo "ERROR: /usr/local/zeek/$f missing from $IMAGE" >&2
        exit 1
    fi
done

cp "$REPO_ROOT/zeek/local.zeek" "$STAGING/usr/local/zeek/share/zeek/site/local.zeek"

# A missing library only shows up at run time, so run it on the target release
docker run --rm -v "$STAGING/usr/local/zeek:/usr/local/zeek:ro" ubuntu:22.04 \
    sh -c '/usr/local/zeek/bin/zeek --version && /usr/local/zeek/bin/zeek --parse-only local'

# --- DEBIAN control files ---
cp -r "$SCRIPT_DIR/zeek/DEBIAN" "$STAGING/DEBIAN"
sed -i "s/^Version:.*/Version: $VERSION/" "$STAGING/DEBIAN/control"
chmod 755 "$STAGING/DEBIAN/postinst" "$STAGING/DEBIAN/prerm"

# --- Scripts shared with Docker, units, mirror setup ---
cp "$REPO_ROOT/zeek/zeek-start.sh" "$REPO_ROOT/zeek/zeek-prune-logs.sh" \
   "$SCRIPT_DIR/zeek/usr/lib/grfics/"*.sh "$STAGING/usr/lib/grfics/"
chmod 755 "$STAGING/usr/lib/grfics/"*.sh
cp "$SCRIPT_DIR/zeek/etc/default/grfics-zeek" "$STAGING/etc/default/"
cp "$SCRIPT_DIR/zeek/systemd/"*.service "$STAGING/lib/systemd/system/"

# --- Build ---
dpkg-deb -Zzstd -z9 --build --root-owner-group "$STAGING" "$DIST/${PKG_NAME}.deb"

echo ""
echo "Package built: $DIST/${PKG_NAME}.deb"
dpkg-deb -I "$DIST/${PKG_NAME}.deb"
