#!/bin/bash
# ScadaLTS tries the PLC once at startup and, if that times out, never polls
# it again until Tomcat restarts. Separate machines boot in any order, so if
# the HMI came up first, wait for the PLC and restart Tomcat once.
PLC=192.168.95.2

connected() { [ -n "$(ss -Htn state established dst "$PLC:502")" ]; }

until curl -sf http://localhost:8080/ &> /dev/null; do
  sleep 5
done
sleep 15
if connected; then
  echo "[*] HMI is connected to the PLC."
  exit 0
fi

echo "[*] HMI is not connected to the PLC, waiting for $PLC:502..."
until timeout 3 bash -c "</dev/tcp/$PLC/502" 2> /dev/null; do
  sleep 10
done

if ! connected; then
  echo "[*] PLC is up. Restarting Tomcat so ScadaLTS connects..."
  systemctl restart grfics-tomcat.service
fi
