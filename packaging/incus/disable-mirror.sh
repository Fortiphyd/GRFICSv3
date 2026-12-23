#!/bin/bash
# Undoes enable-mirror.sh:  sudo ./disable-mirror.sh [ICS network] [DMZ network]
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "disable-mirror.sh must be run as root (sudo ./disable-mirror.sh)" >&2
    exit 1
fi

for bridge in "${1:-grfics-ics}" "${2:-grfics-dmz}"; do
    ovs-vsctl clear bridge "$bridge" mirrors
    for p in $(ovs-vsctl --bare --columns=name find port external_ids:grfics-mirror="$bridge"); do
        ovs-vsctl --if-exists del-port "$bridge" "$p"
    done
    echo "Stopped mirroring $bridge"
done
