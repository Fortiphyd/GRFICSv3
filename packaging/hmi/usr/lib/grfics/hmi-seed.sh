#!/bin/bash
set -e

# Flyway migrations run while ScadaLTS starts and add columns the seed data
# depends on, so the seed can only be imported once Tomcat is serving.
echo "[*] Waiting for ScadaLTS to be ready..."
until curl -sf http://localhost:8080/ &> /dev/null; do
  sleep 5
done

VIEW_COUNT=$(mariadb -uscada -pscada scadalts -N -B -e "SELECT COUNT(*) FROM mangoViews;")
if [ "$VIEW_COUNT" -ne 0 ]; then
  echo "[*] Skipping project seed (views table already has entries)."
  exit 0
fi

echo "[*] Seeding project data..."
mariadb -uscada -pscada scadalts < /opt/grfics/hmi/seed_project_data.sql
echo "[*] Project import complete. Restarting Tomcat to load it..."
systemctl restart grfics-tomcat.service
