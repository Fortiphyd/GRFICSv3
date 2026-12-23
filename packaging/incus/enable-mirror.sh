#!/bin/bash
# Copies all ICS and DMZ traffic to the Zeek container. For labs whose incus
# networks use Open vSwitch (bridge.driver=openvswitch). Run on the incus host:
#
#   sudo ./enable-mirror.sh [zeek container] [ICS network] [DMZ network]
#
# The container first needs two otherwise unconnected interfaces:
#   incus config device add zeek mirror-ics nic nictype=p2p name=eth2 host_name=zeek-ics
#   incus config device add zeek mirror-dmz nic nictype=p2p name=eth3 host_name=zeek-dmz
#
# The fixed host names let Open vSwitch pick the interfaces up again after the
# container restarts. Safe to run again if the traffic ever stops arriving.
set -euo pipefail

ZEEK=${1:-zeek}
ICS_NET=${2:-grfics-ics}
DMZ_NET=${3:-grfics-dmz}

if [ "$(id -u)" -ne 0 ]; then
    echo "enable-mirror.sh must be run as root (sudo ./enable-mirror.sh)" >&2
    exit 1
fi

mirror() {
    local bridge=$1 device=$2 port old
    port=$(incus config get "$ZEEK" "volatile.$device.host_name" </dev/null)
    if [ -z "$port" ] || ! ip link show "$port" >/dev/null 2>&1; then
        echo "$ZEEK has no running '$device' interface; see the top of this script" >&2
        exit 1
    fi
    # Drop the previous mirror and the port it used, which is gone if the
    # container restarted
    old=$(ovs-vsctl --bare --columns=name find port external_ids:grfics-mirror="$bridge")
    ovs-vsctl clear bridge "$bridge" mirrors
    for p in $old; do ovs-vsctl --if-exists del-port "$bridge" "$p"; done

    ovs-vsctl add-port "$bridge" "$port" \
        -- set port "$port" external_ids:grfics-mirror="$bridge" \
        -- --id=@out get port "$port" \
        -- --id=@m create mirror name="grfics-$bridge" select-all=true output-port=@out \
        -- set bridge "$bridge" mirrors=@m >/dev/null
    ip link set "$port" up
    echo "Mirroring $bridge to $ZEEK ($port)"
}

mirror "$ICS_NET" mirror-ics
mirror "$DMZ_NET" mirror-dmz
