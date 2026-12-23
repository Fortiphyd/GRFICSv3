#!/usr/bin/env python3
"""Point the Wazuh agent at the lab's manager and at this machine's logs.

Same names and log sources as the Dockerfiles. Safe to run again: the GRFICS
settings live in a marked block that is replaced each time.
"""
import re
import socket
import subprocess
import sys

CONF = "/var/ossec/etc/ossec.conf"
INTERNAL = "/var/ossec/etc/local_internal_options.conf"
MANAGER = "192.168.90.20"
BEGIN, END = "<!-- GRFICS begin -->", "<!-- GRFICS end -->"


def logs(fmt, *paths):
    return "".join(
        f"  <localfile>\n    <log_format>{fmt}</log_format>\n"
        f"    <location>{p}</location>\n  </localfile>\n" for p in paths)


# package -> (agent name, settings)
ROLES = {
    "grfics-router": ("router",
        logs("json", "/var/log/suricata/alerts.json", "/var/log/arpmon/events.json")
        + logs("syslog", "/var/log/dnsmasq/dnsmasq.log")),
    "grfics-hmi": ("scadalts",
        logs("syslog", "/usr/local/tomcat/logs/catalina.out",
             "/usr/local/tomcat/logs/localhost_access_log*.txt",
             "/var/log/mysql/error.log")),
    # Realtime integrity monitoring of the PLC project; see
    # workstation/Dockerfile.
    "grfics-ews": ("EWS",
        '  <syscheck>\n    <directories realtime="yes" report_changes="yes" '
        'restrict=".st$|.xml$">/home/engineer/Desktop</directories>\n  </syscheck>\n'),
    "grfics-zeek": ("zeek",
        logs("json", *(f"/usr/local/zeek/logs/{n}.log" for n in
             ("notice", "modbus_detailed", "http", "grfics_modbus_write")))),
}


def installed(pkg):
    r = subprocess.run(["dpkg-query", "-W", "-f", "${db:Status-Abbrev}", pkg],
                       capture_output=True, text=True)
    return r.stdout[1:2] in ("i", "U", "F")


name, extra = socket.gethostname(), ""
for pkg, role in ROLES.items():
    if installed(pkg):
        name, extra = role
        break
else:
    print("grfics-wazuh-agent: no router, HMI, EWS or Zeek package found here; "
          "reporting only the system's default logs", file=sys.stderr)

with open(CONF) as f:
    txt = f.read()

txt = re.sub(rf"\n*{BEGIN}.*?{END}\n*", "\n", txt, flags=re.S)
txt = re.sub(r"<address>[^<]*</address>", f"<address>{MANAGER}</address>", txt, count=1)
txt = re.sub(r"\s*<enrollment>.*?</enrollment>", "", txt, flags=re.S)
txt = txt.replace("</client>",
    "  <enrollment>\n      <enabled>yes</enabled>\n"
    f"      <agent_name>{name}</agent_name>\n    </enrollment>\n  </client>", 1)
if extra:
    txt = txt.rstrip("\n") + f"\n\n{BEGIN}\n<ossec_config>\n{extra}</ossec_config>\n{END}\n"

with open(CONF, "w") as f:
    f.write(txt)
# Zeek logs far more than the rest; see zeek/Dockerfile for both values
if name == "zeek":
    with open(INTERNAL) as f:
        opts = [l for l in f if not l.startswith(
            ("logcollector.queue_size=", "logcollector.vcheck_files="))]
    with open(INTERNAL, "w") as f:
        f.writelines(opts)
        f.write("logcollector.queue_size=16384\nlogcollector.vcheck_files=5\n")

print(f"grfics-wazuh-agent: configured as '{name}', manager {MANAGER}")
