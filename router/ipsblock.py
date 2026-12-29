#!/usr/bin/env python3
"""
ipsblock.py — "block offenders" for the IDS, like pfSense's legacy mode.

Run as a daemon, it follows Suricata's alert log and blocks the source
address of matching alerts for a configured time. Suricata only sees copies
of packets, so whatever triggered the alert has already been forwarded; the
block stops what comes next, including connections that are already open.

app.py imports this module for the IDS page (settings, blocked hosts,
unblock). Both processes change blocks only through the functions here,
under one lock.

Blocks live in their own iptables chain, CHAIN, which build_iptables_rules()
in app.py jumps to first in FORWARD. That way applying firewall rules
doesn't clear blocks, and blocking doesn't touch the admin's rules. Only
forwarded traffic is blocked, never access to the router itself, so a bad
rule can't lock the admin out of the web UI.
"""
import contextlib
import fcntl
import ipaddress
import json
import os
import re
import subprocess
import time

CONFIG_PATH = "/etc/firewall/config.json"
ALERTS_FILE = "/var/log/suricata/alerts.json"   # alerts only, unlike eve.json
STATE_FILE = "/run/grfics/ips-blocks.json"
LOCK_FILE = "/run/grfics/ips-blocks.lock"
CHAIN = "IDSBLOCK"
DROP_CHAIN = "IDSDROP"
POLL_INTERVAL = 1   # seconds
MAX_BLOCKS = 500    # spoofed sources must not grow the chain without limit

DEFAULT_CONFIG = {
    "enabled": False,
    # Block on alerts of this priority or more urgent (1 is the most urgent).
    # 0 = ignore priority and only use "sids".
    "max_priority": 1,
    # Signature IDs that block whatever their priority.
    "sids": [],
    # Seconds; 0 = until an admin unblocks the host.
    "duration": 3600,
    # Never blocked. Address or CIDR, with an optional "# comment".
    "passlist": [
        "192.168.95.2  # PLC",
        "192.168.95.5  # EWS",
        "192.168.95.45  # Simulation",
        "192.168.90.107  # HMI",
        "192.168.90.20  # Wazuh",
    ],
}


def normalize_config(raw):
    """Fill in defaults, and replace any value of the wrong type."""
    raw = raw if isinstance(raw, dict) else {}
    config = {}
    for key, default in DEFAULT_CONFIG.items():
        value = raw.get(key, default)
        if type(value) is not type(default):
            value = default
        config[key] = list(value) if isinstance(value, list) else value
    return config


def parse_passlist(lines):
    """Return (networks, invalid_lines). Blank and comment-only lines are skipped."""
    networks, invalid = [], []
    for line in lines:
        addr = str(line).split("#", 1)[0].strip()
        if not addr:
            continue
        try:
            networks.append(ipaddress.IPv4Network(addr, strict=False))
        except ValueError:
            invalid.append(str(line).strip())
    return networks, invalid


def is_passlisted(ip, networks):
    addr = ipaddress.IPv4Address(ip)
    return any(addr in net for net in networks)


def offender(event, config):
    """Return the address an alert should block, or None. Ignores the pass list."""
    alert = event.get("alert") if isinstance(event, dict) else None
    if not isinstance(alert, dict):
        return None
    priority = alert.get("severity")
    by_priority = isinstance(priority, int) and priority <= config["max_priority"]
    if not by_priority and alert.get("signature_id") not in config["sids"]:
        return None
    try:
        addr = ipaddress.IPv4Address(event.get("src_ip"))
    except ValueError:
        return None   # IPv6: the router only forwards IPv4
    if (addr.is_multicast or addr.is_unspecified or addr.is_loopback
            or addr == ipaddress.IPv4Address("255.255.255.255")):
        return None
    return str(addr)


def local_addresses():
    out = subprocess.run(["ip", "-o", "-4", "addr"],
                         capture_output=True, text=True, check=True).stdout
    return set(re.findall(r"\binet (\d+\.\d+\.\d+\.\d+)", out))


# --- block state ---

@contextlib.contextmanager
def _lock():
    os.makedirs(os.path.dirname(LOCK_FILE), exist_ok=True)
    fd = os.open(LOCK_FILE, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def load_blocks():
    """Return {ip: {since, expires (None = never), sid, signature}}."""
    try:
        with open(STATE_FILE) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _save_blocks(blocks):
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(blocks, f, indent=2)
    os.replace(tmp, STATE_FILE)


def build_chain(blocks):
    """iptables-restore input that replaces both chains in one step."""
    lines = [
        "*filter",
        f":{CHAIN} - [0:0]",
        f":{DROP_CHAIN} - [0:0]",
        f"-A {DROP_CHAIN} -m limit --limit 5/second -j NFLOG --nflog-group 1 "
        "--nflog-prefix \"FW IPS BLOCK: \"",
        f"-A {DROP_CHAIN} -j DROP",
    ]
    for ip in blocks:
        lines.append(f"-A {CHAIN} -s {ip} -j {DROP_CHAIN}")
        lines.append(f"-A {CHAIN} -d {ip} -j {DROP_CHAIN}")
    lines.append("COMMIT")
    return "\n".join(lines) + "\n"


def _load_chain(blocks):
    proc = subprocess.run(["iptables-restore", "-n"], input=build_chain(blocks),
                          capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"iptables-restore failed: {proc.stderr.strip()}")


def ensure_chain():
    """Create the chain if missing, so FORWARD can jump to it. Keeps its rules."""
    subprocess.run(["iptables", "-N", CHAIN], check=False, capture_output=True)


def update(config, events=(), remove=(), force=False):
    """Apply the config, new alerts and manual unblocks; return the blocks.

    Drops blocks that expired, are pass-listed now, or are left over from
    when blocking was enabled. The live chain is changed before the state
    file, so the file never lists a block that isn't in force.
    """
    with _lock():
        now = time.time()
        old = load_blocks()
        blocks = {}
        if config["enabled"]:
            networks, _ = parse_passlist(config["passlist"])
            blocks = {
                ip: b for ip, b in old.items()
                if ip not in remove
                and (b["expires"] is None or b["expires"] > now)
                and not is_passlisted(ip, networks)
            }
            local = None
            for event in events:
                ip = offender(event, config)
                if not ip or is_passlisted(ip, networks):
                    continue
                if local is None:
                    local = local_addresses()
                if ip in local:
                    continue
                if ip not in blocks and len(blocks) >= MAX_BLOCKS:
                    print(f"[ipsblock] block limit reached, not blocking {ip}", flush=True)
                    continue
                # A new alert from a blocked host restarts its timer.
                blocks[ip] = {
                    "since": blocks[ip]["since"] if ip in blocks else now,
                    "expires": now + config["duration"] if config["duration"] else None,
                    "sid": event["alert"].get("signature_id"),
                    "signature": event["alert"].get("signature", ""),
                }
        if force or blocks.keys() != old.keys():
            _load_chain(blocks)
        if blocks != old:
            _save_blocks(blocks)
    for ip in blocks.keys() - old.keys():
        print(f"[ipsblock] blocked {ip}: {blocks[ip]['signature']} "
              f"(sid {blocks[ip]['sid']})", flush=True)
    for ip in old.keys() - blocks.keys():
        print(f"[ipsblock] unblocked {ip}", flush=True)
    return blocks


# --- daemon ---

class AlertFollower:
    """Yields alerts appended to the log since the last read, like tail -F."""

    def __init__(self, path):
        self.path = path
        self.inode = None
        self.offset = 0
        try:
            # Alerts from before we started must not block anyone.
            st = os.stat(path)
            self.inode, self.offset = st.st_ino, st.st_size
        except FileNotFoundError:
            pass

    def read(self):
        try:
            f = open(self.path, "rb")
        except FileNotFoundError:
            return []
        with f:
            st = os.fstat(f.fileno())
            if st.st_ino != self.inode or st.st_size < self.offset:   # rotated or truncated
                self.inode, self.offset = st.st_ino, 0
            f.seek(self.offset)
            data = f.read()
        data = data[:data.rfind(b"\n") + 1]   # leave a half-written line for next time
        self.offset += len(data)
        events = []
        for line in data.splitlines():
            try:
                events.append(json.loads(line))
            except ValueError:
                continue
        return events


def read_config():
    with open(CONFIG_PATH) as f:
        return normalize_config(json.load(f).get("ips"))


def main():
    print("[ipsblock] starting", flush=True)
    follower = AlertFollower(ALERTS_FILE)
    config = normalize_config(None)
    synced = False   # the chain is empty after a restart; the state may not be
    while True:
        try:
            events = follower.read()
            try:
                config = read_config()
            except (OSError, ValueError):
                # Missing, or app.py is halfway through writing it: keep the
                # last good config. Before there is one, change nothing.
                if not synced:
                    time.sleep(POLL_INTERVAL)
                    continue
            update(config, events, force=not synced)
            synced = True
        except Exception as exc:
            print(f"[ipsblock] error: {exc}", flush=True)
        time.sleep(POLL_INTERVAL)


if __name__ == "__main__":
    main()
