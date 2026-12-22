#!/bin/bash
# Everything the indexer needs before the dashboard and alerts can use it.
# Runs on every boot, after wazuh-indexer; see wazuh/entrypoint.sh.
set -e

FIRST_RUN_FLAG=/var/lib/wazuh-indexer/.initialized
API=https://localhost:9200
SHARE=/usr/share/grfics/wazuh

until curl -sk "$API" -u admin:admin --output /dev/null; do sleep 3; done

if [ ! -f "$FIRST_RUN_FLAG" ]; then
    echo "Initializing indexer security..."
    /usr/share/wazuh-indexer/bin/indexer-security-init.sh
    touch "$FIRST_RUN_FLAG"
fi

until curl -sk -X PUT "$API/_template/wazuh-alerts-4.x" -u admin:admin \
        -H "Content-Type: application/json" -d "@$SHARE/wazuh-template.json" \
        | grep -q '"acknowledged":true'; do
    echo "Template push not acknowledged yet, retrying..."
    sleep 3
done

# Already existing is fine
curl -sk -X PUT "$API/_plugins/_ism/policies/wazuh-alerts-retention" \
    -u admin:admin -H "Content-Type: application/json" \
    -d "@$SHARE/retention-policy.json" --output /dev/null

OSD_INDEX=.kibana python3 "$SHARE/osd-stale-index.py" \
    || echo "stale-index check failed, continuing"
