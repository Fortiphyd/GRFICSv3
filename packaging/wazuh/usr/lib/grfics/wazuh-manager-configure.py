#!/usr/bin/env python3
"""Apply the GRFICS settings to the manager's ossec.conf.

Same changes as wazuh/Dockerfile and wazuh/entrypoint.sh, which explain the
reasons. Safe to run again.
"""
import re

CONF = "/var/ossec/etc/ossec.conf"

with open(CONF) as f:
    txt = f.read()

for old, new in (
    ("https://0.0.0.0:9200", "https://localhost:9200"),
    ("/etc/filebeat/certs/root-ca.pem", "/etc/wazuh-indexer/certs/root-ca.pem"),
    ("/etc/filebeat/certs/filebeat.pem", "/etc/wazuh-indexer/certs/admin.pem"),
    ("/etc/filebeat/certs/filebeat-key.pem", "/etc/wazuh-indexer/certs/admin-key.pem"),
    ("<agents_disconnection_time>15m<", "<agents_disconnection_time>30s<"),
):
    txt = txt.replace(old, new)

# Let a rebuilt machine enroll again under the same name
txt = re.sub(r"\s*<force>.*?</force>", "", txt, flags=re.S)
txt = txt.replace("</auth>", """  <force>
      <enabled>yes</enabled>
      <key_mismatch>yes</key_mismatch>
      <disconnected_time enabled="yes">0s</disconnected_time>
      <after_registration_time>0s</after_registration_time>
    </force>
  </auth>""", 1)

# Syslog input
txt = re.sub(r"\s*<remote>\s*<connection>syslog</connection>.*?</remote>", "", txt, flags=re.S)
head, sep, _ = txt.rpartition("</ossec_config>")
if not sep:
    raise SystemExit(f"{CONF}: no </ossec_config> found")
txt = head.rstrip() + """

  <remote>
    <connection>syslog</connection>
    <port>514</port>
    <protocol>udp</protocol>
    <allowed-ips>0.0.0.0/0</allowed-ips>
  </remote>
</ossec_config>
"""

with open(CONF, "w") as f:
    f.write(txt)
