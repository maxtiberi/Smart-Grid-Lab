#!/bin/sh
# prova-rete.sh — SCADA con due RTU in una rete simulata (namespace di Linux): sessioni, comandi, RTU2 spenta,
# caduta della linea primaria e ritorno. Non tocca il lab: gira in un container suo, che alla fine sparisce.
# Dal devcontainer, nella cartella del progetto (serve il proxy solo se il lab lo usa per installare python3):
#
#   docker run --rm --privileged -e http_proxy="$LAB_HTTP_PROXY" -v "$PWD:/p:ro" --entrypoint sh \
#       ghcr.io/srl-labs/network-multitool:latest /p/SMART-GRID-DEMO/scada-simulator/test/prova-rete.sh
#
# Rete: scada(eth1,eth2) — dc1 / dc2 (stesso 192.168.200.2) — core — rtu1 (.20) e rtu2 (.10)
set -u
export PYTHONDONTWRITEBYTECODE=1
P=/p/SMART-GRID-DEMO/scada-simulator Q=/p/unoq/quadro FALLITE=0
command -v python3 >/dev/null || { sed -i s/https:/http:/g /etc/apk/repositories; apk add --no-cache python3 >/dev/null || exit 1; }
for n in scada dc1 dc2 core rtu1 rtu2; do ip netns add $n; ip -n $n link set lo up; done
cavo() { ip link add "$2" netns "$1" type veth peer name "$4" netns "$3"; ip -n "$1" link set "$2" up; ip -n "$3" link set "$4" up; }
cavo scada eth1 dc1 s; cavo scada eth2 dc2 s; cavo dc1 c core d1; cavo dc2 c core d2; cavo core r1 rtu1 eth2; cavo core r2 rtu2 eth2
for n in dc1 dc2 core; do ip netns exec $n sysctl -qw net.ipv4.ip_forward=1 net.ipv4.conf.all.rp_filter=0 net.ipv4.conf.default.rp_filter=0; done
ip -n scada addr add 192.168.200.1/29 dev eth1
ip -n dc1 addr add 192.168.200.2/29 dev s; ip -n dc2 addr add 192.168.200.2/29 dev s
ip -n dc1 addr add 10.1.0.1/30 dev c; ip -n core addr add 10.1.0.2/30 dev d1; ip -n dc1 route add 192.168.200.8/29 via 10.1.0.2; ip -n dc1 route add 192.168.200.16/29 via 10.1.0.2
ip -n dc2 addr add 10.2.0.1/30 dev c; ip -n core addr add 10.2.0.2/30 dev d2; ip -n dc2 route add 192.168.200.8/29 via 10.2.0.2; ip -n dc2 route add 192.168.200.16/29 via 10.2.0.2
ip -n core addr add 192.168.200.21/29 dev r1; ip -n core addr add 192.168.200.9/29 dev r2
ip -n core route add 192.168.200.0/29 via 10.1.0.1 metric 10      # come nel lab: si preferisce dc1
ip -n core route add 192.168.200.0/29 via 10.2.0.1 metric 20
ip -n rtu1 addr add 192.168.200.20/29 dev eth2; ip -n rtu1 route add 192.168.200.0/29 via 192.168.200.21
ip -n rtu2 addr add 192.168.200.10/29 dev eth2; ip -n rtu2 route add 192.168.200.0/29 via 192.168.200.9

avvia_rtu() { ip netns exec rtu$1 python3 $Q/scada/rtu_quadro.py --config $Q/deploy/rtu$1.json --senza-bridge --stato /tmp/quadro$1.json >/tmp/rtu$1.log 2>&1 & eval "PID$1=$!"; }
avvia_rtu 1; avvia_rtu 2
SCADA_T0=2 SCADA_T1=3 SCADA_T3=4 ip netns exec scada python3 $P/scada_server.py --retry-delay 1 >/tmp/scada.log 2>&1 &
RIGA=0
segna() { RIGA=$(wc -l </tmp/scada.log); }
attendi() {   # attendi <descrizione> <testo> [secondi]: il testo deve comparire nel log dopo l'ultimo «segna»
    i=0; while [ $i -lt $((${3:-10} * 5)) ]; do
        tail -n +$((RIGA + 1)) /tmp/scada.log | grep -qF -- "$2" && { echo "✓ $1"; return 0; }; sleep 0.2; i=$((i + 1)); done
    echo "✗ $1 (manca: $2)"; tail -8 /tmp/scada.log | sed 's/^/    /'; FALLITE=$((FALLITE + 1)); }
comando() { ip netns exec scada python3 $Q/scada/comando_quadro.py "$@" >/dev/null || { echo "✗ comando $*"; FALLITE=$((FALLITE + 1)); }; }

attendi "sessione con RTU1" "[RTU1] STARTDT_CON received"
attendi "sessione con RTU2" "[RTU2] STARTDT_CON received"
segna; comando 192.168.200.10 chiudi
attendi "RTU2 chiusa: lo SCADA vede il quadro" "[RTU2] <- RTU I send="
attendi "RTU2 in tensione, circa 132 kV" "ioa=1001 breaker=closed"
grep -q 'breaker=closed' /tmp/scada.log && ! grep -q '\[RTU1\].*breaker=closed' /tmp/scada.log && echo "✓ il comando alla RTU2 non tocca la RTU1" || { echo "✗ comando arrivato alla RTU1"; FALLITE=$((FALLITE + 1)); }
segna; kill $PID2
attendi "RTU2 spenta: la linea non si sposta" "RTU1 is working on eth1" 20
tail -n +$((RIGA + 1)) /tmp/scada.log | grep -q '\[RTU1\] session on' && { echo "✗ RTU1 disturbata"; FALLITE=$((FALLITE + 1)); } || echo "✓ RTU1 non se ne accorge"
segna; avvia_rtu 2
attendi "RTU2 riaccesa: sessione e quadro ancora chiuso" "[RTU2] STARTDT_CON received" 15
attendi "stato conservato" "breaker=closed"
segna; ip -n scada link set eth1 down; ip -n core route del 192.168.200.0/29 via 10.1.0.1 metric 10    # dc1 ritira la rotta
attendi "linea primaria giù: si passa a eth2" "failing over to backup eth2" 30
attendi "RTU1 da eth2" "[RTU1] TCP up on eth2" 20
attendi "RTU2 da eth2" "[RTU2] TCP up on eth2" 20
segna; comando 192.168.200.10 apri
attendi "comando alla RTU2 sulla riserva" "[RTU2] <- RTU I send="
attendi "RTU2 sezionata" "breaker=open"
segna; ip -n scada link set eth1 up; ip -n core route add 192.168.200.0/29 via 10.1.0.1 metric 10; ip -n scada link set eth2 down
attendi "riserva giù: si torna a eth1" "returning to primary eth1" 40
attendi "RTU1 di nuovo da eth1" "[RTU1] TCP up on eth1" 20
attendi "RTU2 di nuovo da eth1" "[RTU2] TCP up on eth1" 20
echo; [ $FALLITE -eq 0 ] && echo "Tutto riuscito" || echo "Fallite: $FALLITE"
exit $FALLITE
