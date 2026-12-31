#!/bin/sh
# Sulla UNO Q: aggiorna tunnel-rtu.sh e installa rtu-tunnel-vivo.
# Non tocca /etc/default/rtu-tunnel ne' i servizi della RTU (rtu-quadro, rtu-iec104).
#   sudo sh installa-tunnel-vivo.sh
set -e
QUI=$(cd "$(dirname "$0")" && pwd)
mkdir -p /opt/rtu
[ ! -f /opt/rtu/tunnel-rtu.sh ] || cp /opt/rtu/tunnel-rtu.sh /opt/rtu/tunnel-rtu.sh.prima
cp "$QUI/tunnel-rtu.sh" "$QUI/tunnel-vivo.sh" /opt/rtu/
cp "$QUI/rtu-tunnel-vivo.service" /etc/systemd/system/
systemctl daemon-reload
systemctl enable rtu-tunnel rtu-tunnel-vivo
systemctl restart rtu-tunnel
systemctl restart rtu-tunnel-vivo
sleep 12
ip -br link show vx-lab
systemctl --no-pager --lines=5 status rtu-tunnel-vivo
