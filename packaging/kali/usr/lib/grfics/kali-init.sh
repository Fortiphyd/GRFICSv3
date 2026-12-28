#!/bin/bash
set -e

# Route to ICS/LAN through the router
ip route add 192.168.95.0/24 via 192.168.90.200 2>/dev/null || true
sysctl -q -p /etc/sysctl.d/60-grfics-kali.conf || true
