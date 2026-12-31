#!/bin/sh
# Tiene vivo il tunnel della UNO Q verso il lab (servizio rtu-tunnel-vivo).
# Ogni 10 s manda un ping al router ACCESS1-1: i due ponti UDP imparano dove
# rispondere solo da un pacchetto della scheda, e la RTU da sola non trasmette.
# Inoltre rimette il MAC di vx-lab se il sistema lo cambia e, se MAC_GATEWAY e'
# vecchio (cambia a ogni deploy del lab), prova a imparare quello nuovo via ARP.
set -u
[ -f /etc/default/rtu-tunnel ] && . /etc/default/rtu-tunnel
GATEWAY_LAB=${GATEWAY_LAB:-192.168.200.21}
MAC_LAB=${MAC_LAB:-00:c1:ab:00:11:03}
MAC_GATEWAY=${MAC_GATEWAY:-}
PAUSA=${PAUSA_VIVO:-10}

ping_router() { ping -c 1 -W 3 -I vx-lab "$GATEWAY_LAB" >/dev/null 2>&1; }
arp_statico() { [ -z "$MAC_GATEWAY" ] || ip neigh replace "$GATEWAY_LAB" lladdr "$MAC_GATEWAY" dev vx-lab nud permanent; }

stato=""
dico() { [ "$stato" = "$1" ] || { stato="$1"; echo "$1"; }; }

while true; do
    if ! ip link show vx-lab >/dev/null 2>&1; then
        dico "vx-lab assente: aspetto rtu-tunnel"
    else
        if ! ip link show vx-lab | grep -qi "link/ether $MAC_LAB "; then
            echo "MAC di vx-lab cambiato: lo rimetto a $MAC_LAB"
            ip link set vx-lab address "$MAC_LAB"
            arp_statico
        fi
        if ping_router; then
            dico "router $GATEWAY_LAB raggiungibile"
        else
            # MAC del router forse vecchio: si riprova con l'ARP normale
            ip neigh del "$GATEWAY_LAB" dev vx-lab 2>/dev/null
            if ping_router; then
                dico "router raggiungibile con il MAC imparato via ARP"
            else
                arp_statico
                dico "router $GATEWAY_LAB non risponde: lab spento o ponti fermi, continuo a provare"
            fi
        fi
    fi
    sleep "$PAUSA"
done
