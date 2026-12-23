#!/usr/bin/env python3
"""VM version of the noise floor's benign ARP churn.

arp_churn.py (shared with Docker) decides when a visiting device joins and
leaves the DMZ, and creates it as a container. Here the device is a macvlan
interface with its own random MAC, in its own network namespace, on this
machine's DMZ network card. The namespace lasts as long as the "sleep"
process holding it, so stopping this service also removes the device.
"""
import os
import signal
import subprocess
import sys

sys.path.insert(0, "/opt/grfics/noise_floor")
import arp_churn

DMZ_SUBNET = "192.168.90.0/24"
IFACE = "grfics-visitor"

# The dashboard, over the admin network
arp_churn.DASHBOARD_URL = "http://simulation/data/index.php"

last_message = None


def log(msg):
    # The dashboard is polled every 2 seconds; don't repeat the same failure
    global last_message
    if msg != last_message:
        print(f"[visiting-device] {msg}", flush=True)
    last_message = msg


def run(*cmd):
    return subprocess.run(cmd, check=True, capture_output=True, text=True).stdout


def spawn_device():
    addr = run("ip", "-o", "-4", "addr", "show", "to", DMZ_SUBNET).split()
    if not addr:
        raise RuntimeError(f"no interface in {DMZ_SUBNET}")
    parent = addr[1]
    # Random and locally administered. Left to the kernel, udev would replace
    # it with a persistent one, the same on every visit.
    mac = ":".join(f"{b:02x}" for b in b"\x02" + os.urandom(5))

    holder = subprocess.Popen(["unshare", "--net", "sleep", "infinity"])
    inside = ["nsenter", "-t", str(holder.pid), "-n"]
    try:
        run("ip", "link", "add", "link", parent, "name", IFACE, "address", mac,
            "type", "macvlan", "mode", "bridge")
        # "unshare" may not have created the namespace yet
        run("sh", "-c", f"until [ $(readlink /proc/{holder.pid}/ns/net) != "
                        "$(readlink /proc/self/ns/net) ]; do sleep 0.1; done")
        run("ip", "link", "set", IFACE, "netns", str(holder.pid))
        run(*inside, "ip", "link", "set", IFACE, "addrgenmode", "none")
        run(*inside, "ip", "addr", "add", f"{arp_churn.CHURN_IP}/24", "dev", IFACE)
        run(*inside, "ip", "link", "set", IFACE, "up")
    except Exception as exc:
        remove_device(holder)
        raise RuntimeError(getattr(exc, "stderr", None) or exc)
    # Forces a real ARP exchange with the router; no reply is not an error
    subprocess.run([*inside, "ping", "-c", "2", "-W", "1", arp_churn.CHURN_GATEWAY],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    log(f"{mac} joined the DMZ as {arp_churn.CHURN_IP}")
    return holder


def remove_device(holder):
    holder.kill()
    holder.wait()
    # Only still here if it never reached its namespace
    subprocess.run(["ip", "link", "del", IFACE], stderr=subprocess.DEVNULL)


arp_churn.log = log
arp_churn.spawn_device = spawn_device
arp_churn.remove_device = remove_device
arp_churn.list_stray_devices = lambda: []

signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
arp_churn.main()
