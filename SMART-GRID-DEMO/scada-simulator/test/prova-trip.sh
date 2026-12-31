#!/bin/sh
# prova-trip.sh — scatto GOOSE che apre i quadri, in una rete simulata (namespace di Linux) con i programmi veri:
# tpt-daemon.py, trip_quadro.py, rtu_quadro.py, scada_server.py. La "scheda" sta dietro al tunnel VXLAN e al bridge
# br-uno, come con unoq.sh. Non tocca il lab: gira in un container suo, che alla fine sparisce.
#
#   docker run --rm --privileged -e http_proxy="$LAB_HTTP_PROXY" -v "$PWD:/p:ro" --entrypoint sh \
#       ghcr.io/srl-labs/network-multitool:latest /p/SMART-GRID-DEMO/scada-simulator/test/prova-trip.sh
#
# Rete: rtu1 —eth1 (GOOSE)— rtu2;  scada — acc (router) — rtu1:eth2 [br-uno] vx-uno ~~~ vx-lab scheda (.20)
#                                                       \— rtu2:eth2 (.10)
set -u
export PYTHONDONTWRITEBYTECODE=1
P=/p/SMART-GRID-DEMO Q=/p/unoq/quadro FALLITE=0
command -v python3 >/dev/null || { sed -i s/https:/http:/g /etc/apk/repositories; apk add --no-cache python3 >/dev/null || exit 1; }
for n in scada acc rtu1 rtu2 scheda; do ip netns add $n; ip -n $n link set lo up; done
cavo() { ip link add "$2" netns "$1" type veth peer name "$4" netns "$3"; ip -n "$1" link set "$2" up; ip -n "$3" link set "$4" up; }
cavo rtu1 eth1 rtu2 eth1; cavo scada eth1 acc s; cavo acc r1 rtu1 eth2; cavo acc r2 rtu2 eth2; cavo rtu1 eth0 scheda wlan0
ip netns exec acc sysctl -qw net.ipv4.ip_forward=1
ip -n rtu1 addr add 192.168.100.3/24 dev eth1; ip -n rtu2 addr add 192.168.100.4/24 dev eth1
ip -n scada addr add 192.168.200.1/29 dev eth1; ip -n acc addr add 192.168.200.2/29 dev s
ip -n acc addr add 192.168.200.21/29 dev r1; ip -n acc addr add 192.168.200.9/29 dev r2
ip -n rtu2 addr add 192.168.200.10/29 dev eth2; ip -n rtu2 route add 192.168.200.0/29 via 192.168.200.9
# tunnel verso la scheda: gli stessi comandi di unoq.sh (RTU1) e tunnel-rtu.sh (scheda)
ip -n rtu1 addr add 10.0.0.1/24 dev eth0; ip -n scheda addr add 10.0.0.2/24 dev wlan0
ip -n rtu1 link set eth2 address 00:c1:ab:00:11:99
ip -n rtu1 link add vx-uno type vxlan id 50 remote 10.0.0.2 dstport 14790 dev eth0
ip -n rtu1 link add br-uno type bridge; ip -n rtu1 link set eth2 master br-uno; ip -n rtu1 link set vx-uno master br-uno
ip -n rtu1 link set vx-uno up; ip -n rtu1 link set br-uno up; ip -n rtu1 addr add 192.168.200.22/29 dev br-uno
ip -n scheda link add vx-lab address 00:c1:ab:00:11:03 type vxlan id 50 remote 10.0.0.1 dstport 14790 dev wlan0
ip -n scheda link set vx-lab mtu 1400 up; ip -n scheda addr add 192.168.200.20/29 dev vx-lab; ip -n scheda route add 192.168.200.0/29 via 192.168.200.21

in_ns() { n=$1 l=$2; shift 2; ip netns exec $n "$@" >/tmp/$l.log 2>&1 & }
in_ns scheda quadro1 python3 $Q/scada/rtu_quadro.py --config $Q/deploy/rtu1.json --senza-bridge --stato /tmp/quadro1.json
in_ns rtu2 quadro2 env RTU_BIND=192.168.200.10 python3 $Q/scada/rtu_quadro.py --config $Q/deploy/rtu2.json --senza-bridge --stato /tmp/quadro2.json
in_ns rtu1 tpt1 python3 $P/scripts/tpt-daemon.py --local 192.168.100.3 --peer 192.168.100.4 --auto-start
in_ns rtu2 tpt2 python3 $P/scripts/tpt-daemon.py --local 192.168.100.4 --peer 192.168.100.3 --auto-start
in_ns rtu1 trip1 python3 $P/scada-simulator/trip_quadro.py 192.168.200.20
in_ns rtu2 trip2 python3 $P/scada-simulator/trip_quadro.py 192.168.200.10
in_ns scada scada python3 $P/scada-simulator/scada_server.py --no-failover-script

RIGA=0
segna() { RIGA=$(wc -l </tmp/scada.log); }
esito() { if [ "$2" = 0 ]; then echo "✓ $1"; else echo "✗ $1"; FALLITE=$((FALLITE + 1)); fi; }
attendi() {   # attendi <descrizione> <espressione> [secondi]: nel log dello SCADA dopo l'ultimo «segna»
    i=0; while [ $i -lt $((${3:-10} * 5)) ]; do
        tail -n +$((RIGA + 1)) /tmp/scada.log | grep -qE -- "$2" && { esito "$1" 0; return; }; sleep 0.2; i=$((i + 1)); done
    esito "$1 (manca: $2)" 1; tail -5 /tmp/scada.log /tmp/trip1.log /tmp/trip2.log | sed 's/^/    /'; }
api() { ip netns exec $1 curl -s -m 5 "$3" "$4" "http://127.0.0.1:8850/$2"; }
comando() { ip netns exec scada python3 $Q/scada/comando_quadro.py "$@" >/dev/null || esito "comando $*" 1; }
azzera() { api rtu1 clear -X POST >/dev/null & A=$!; api rtu2 clear -X POST >/dev/null; wait $A; sleep 1.5; }

attendi "SCADA collegato alla scheda (RTU1)" "\[RTU1\] STARTDT_CON"
attendi "SCADA collegato alla RTU2" "\[RTU2\] STARTDT_CON"
for da in rtu2 rtu1; do
    segna; comando 192.168.200.20 chiudi; comando 192.168.200.10 chiudi
    attendi "quadro della scheda in tensione" "\[RTU1\].*breaker=closed"; attendi "quadro della RTU2 in tensione" "\[RTU2\].*breaker=closed"
    segna; api $da trip -X POST >/dev/null
    attendi "scatto dato a $da: lo SCADA vede aperto il quadro della scheda" "\[RTU1\].*breaker=open"
    attendi "scatto dato a $da: lo SCADA vede aperto il quadro della RTU2" "\[RTU2\].*breaker=open"
    grep -q '"ultimo": ".* TRIP GOOSE"' /tmp/quadro1.json; esito "l'OLED scriverebbe TRIP GOOSE" $?
    azzera
    api rtu1 status -X GET | grep -q '"trip_asserted": false' && api rtu2 status -X GET | grep -q '"trip_asserted": false'; esito "scatto tolto su tutte e due" $?
    grep -q '"in_tensione": false' /tmp/quadro1.json; esito "tolto lo scatto, il quadro resta aperto" $?
done
segna; ip -n rtu1 link set eth1 down; comando 192.168.200.20 chiudi; comando 192.168.200.10 chiudi
attendi "scheda di nuovo in tensione" "\[RTU1\].*breaker=closed"; attendi "RTU2 di nuovo in tensione" "\[RTU2\].*breaker=closed"
segna; api rtu2 trip -X POST >/dev/null; attendi "canale GOOSE interrotto: si apre la RTU2" "\[RTU2\].*breaker=open"; sleep 2
grep -q '"in_tensione": true' /tmp/quadro1.json; esito "canale GOOSE interrotto: la scheda resta in tensione" $?
segna; ip -n rtu1 link set eth1 up; attendi "canale ripristinato: si apre anche la scheda" "\[RTU1\].*breaker=open"
[ "$(grep -c 'STARTDT_CON' /tmp/scada.log)" = 2 ]; esito "le sessioni dello SCADA non sono mai cadute" $?
grep -h "confermato" /tmp/trip1.log /tmp/trip2.log | sed 's/^/    /'
echo; [ $FALLITE -eq 0 ] && echo "Tutto riuscito" || echo "Fallite: $FALLITE"
exit $FALLITE
