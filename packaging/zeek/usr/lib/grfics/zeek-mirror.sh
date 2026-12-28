#!/bin/bash
# Combine the capture interfaces into "mirror0", the single interface that
# zeek-start.sh waits for. In Docker, zeek/enable-mirror.sh creates it.
set -euo pipefail

[ -r /etc/default/grfics-zeek ] && . /etc/default/grfics-zeek

find_capture_ifaces() {
    local path dev
    for path in /sys/class/net/*; do
        dev=${path##*/}
        [ "$dev" != mirror0 ] && [ "$(cat "$path/type")" = 1 ] || continue
        # Skip bridges, bonds and other software devices (veth is what
        # containers get for a network card)
        [ -e "$path/device" ] || ip -d link show "$dev" | grep -qw veth || continue
        [ -z "$(ip -4 -o addr show dev "$dev")" ] && echo "$dev"
    done
    return 0
}

IFACES=${CAPTURE_IFACES:-$(find_capture_ifaces)}
if [ -z "$IFACES" ]; then
    echo "No capture interface: every Ethernet interface has an IPv4 address." >&2
    echo "Add one that receives mirrored traffic, or set CAPTURE_IFACES in" >&2
    echo "/etc/default/grfics-zeek, then: systemctl restart grfics-zeek-mirror" >&2
    exit 1
fi

ip link show mirror0 >/dev/null 2>&1 || ip link add mirror0 type dummy
# Without this, the kernel's own IPv6 announcements show up in Zeek's logs
ip link set mirror0 addrgenmode none
ip link set mirror0 mtu 9000 up

for dev in $IFACES; do
    ip link set "$dev" up promisc on
    tc qdisc del dev "$dev" clsact 2>/dev/null || true
    tc qdisc add dev "$dev" clsact
    # Same selection as zeek/enable-mirror.sh: traffic to either lab subnet
    for subnet in 192.168.90.0/24 192.168.95.0/24; do
        tc filter add dev "$dev" ingress protocol ip flower dst_ip "$subnet" \
            action mirred egress mirror dev mirror0
    done
    echo "Capturing from $dev"
done
