#!/bin/bash
# ricollega-rtu.sh — ricollega la RTU fisica (UNO Q) al lab dopo un nuovo avvio.
# Da lanciare nel Terminale del MAC (non nel devcontainer), a lab acceso:
#
#   bash unoq/ricollega-rtu.sh              fa tutto (chiede la password della scheda)
#   bash unoq/ricollega-rtu.sh --controlla  solo verifica, non cambia niente
#
# 1. accende il ponte UDP del Mac, se e' spento
# 2. controlla tunnel e ponte nel devcontainer e legge il MAC attuale di ACCESS1-1
# 3. sulla UNO Q aggiorna MAC_GATEWAY e IP_MAC, riavvia rtu-tunnel e fa un ping
# 4. controlla che lo SCADA sia collegato
set -uo pipefail
QUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROGETTO="$(dirname "$QUI")"
UNOQ="${UNOQ:-arduino@192.168.1.86}"
IP_UNOQ="${UNOQ#*@}"
SG="$HOME/.smartgrid"
CONTROLLA=no
case "${1:-}" in
    "") ;;
    --controlla) CONTROLLA=si ;;
    *) echo "uso: $0 [--controlla]"; exit 2 ;;
esac

ok()   { echo "✓ $*"; }
info() { echo "  $*"; }
ko()   { echo "✗ $*" >&2; exit 1; }

[ "$(uname)" = Darwin ] || ko "va lanciato nel Terminale del Mac, non nel devcontainer"

ponte_mac() { ps axo command | grep '[p]onte_udp.py --ascolta 14789'; }
nel_dev()   { docker exec "$DEV" "$@"; }
ultima_misura() { nel_dev docker exec SCADA grep 'SCADA <- RTU I' /tmp/scada.log 2>/dev/null | tail -1; }
collegato() {   # $1 = secondi massimi: vero se arrivano misure NUOVE (una connessione aperta puo' essere morta)
    local prima i; prima="$(ultima_misura)"
    for i in $(seq "$1"); do sleep 1; [ "$(ultima_misura)" != "$prima" ] && return 0; done
    return 1
}

# ── devcontainer e lab ──
DEV="$(docker ps -q --filter "label=devcontainer.local_folder=$PROGETTO" 2>/dev/null | head -1)"
[ -n "$DEV" ] || ko "devcontainer spento: aprilo in VS Code e avvia il lab"
IP_DEV="$(docker inspect "$DEV" -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' | awk '{print $1}')"
[ -n "$IP_DEV" ] || ko "non trovo l'IP del devcontainer"
nel_dev docker ps --format '{{.Names}}' | grep -qx RTU1 || ko "RTU1 non e' acceso: avvia il lab con ./lab.sh nel devcontainer"
ok "devcontainer $IP_DEV, lab acceso"

# ── 1. ponte sul Mac ──
if ponte_mac >/dev/null; then
    ponte_mac | grep -qF -- "--verso $IP_DEV:14789" || ko "il ponte del Mac punta a un vecchio IP: chiudi la finestra \"Ponte RTU fisica\" e rilancia questo comando"
    ok "ponte del Mac acceso"
elif [ "$CONTROLLA" = si ]; then
    info "ponte del Mac spento (verrebbe acceso)"
else
    [ -f "$SG/ponte-rtu.command" ] || ko "manca $SG/ponte-rtu.command: lancia prima  sh unoq/installa-mac.sh $IP_DEV"
    echo "$IP_DEV" > "$SG/devcontainer"
    open -a Terminal "$SG/ponte-rtu.command"
    for _ in 1 2 3 4 5 6 7 8 9 10; do ponte_mac >/dev/null && break; sleep 1; done
    ponte_mac >/dev/null || ko "il ponte del Mac non e' partito: guarda la finestra \"Ponte RTU fisica\""
    ok "ponte del Mac avviato (lascia aperta la sua finestra)"
fi

# ── 2. tunnel nel devcontainer e MAC del router ──
nel_dev grep -qE '^[[:space:]]*RTU1_MODE[[:space:]]*=[[:space:]]*"?fisica' "/workspaces/$(basename "$PROGETTO")/.env" 2>/dev/null \
    || ko "RTU1 e' in modalita' virtuale: nel devcontainer lancia  ./lab.sh rtu fisica"
if nel_dev docker exec RTU1 ip link show vx-uno >/dev/null 2>&1 && nel_dev pgrep -f 'ponte_udp.py --ascolta 14789' >/dev/null; then
    ok "tunnel in RTU1 e ponte del devcontainer accesi"
else
    ko "tunnel o ponte del devcontainer spenti: nel devcontainer lancia  ./unoq/unoq.sh  e poi di nuovo questo comando"
fi
MAC=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
    MAC="$(nel_dev docker exec RTU1 bridge fdb show br br-uno 2>/dev/null | awk '/dev eth2/ && !/permanent/ {print $1; exit}')"
    [ -n "$MAC" ] && break; sleep 2
done
[[ "$MAC" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] || ko "MAC di ACCESS1-1 non visibile: i router stanno ancora partendo? Riprova fra un minuto"
ok "MAC attuale di ACCESS1-1: $MAC"

# ── 3. scheda ──
IP_MAC="$(ipconfig getifaddr "$(route -n get "$IP_UNOQ" 2>/dev/null | awk '/interface:/ {print $2}')" 2>/dev/null)"
[[ "$IP_MAC" =~ ^[0-9]+(\.[0-9]+){3}$ ]] || ko "non trovo l'IP del Mac sulla rete della scheda"
nc -z -G 5 "$IP_UNOQ" 22 >/dev/null 2>&1 || ko "la UNO Q ($IP_UNOQ) non risponde: e' accesa e in Wi-Fi?"
ok "UNO Q raggiungibile; IP del Mac: $IP_MAC"

if [ "$CONTROLLA" = si ]; then
    collegato 8 && ok "SCADA collegato alla RTU fisica, misure in arrivo" || info "SCADA non collegato alla RTU fisica"
    info "controllo finito, non ho cambiato niente"
    exit 0
fi

REMOTO="$(cat <<R
set -e
F=/etc/default/rtu-tunnel
metti() { if grep -q "^\$1=" \$F; then sed -i "s/^\$1=.*/\$1=\$2/" \$F; else echo "\$1=\$2" >> \$F; fi; }
metti MAC_GATEWAY $MAC
metti IP_MAC $IP_MAC
systemctl restart rtu-tunnel
sleep 2
. \$F
M=\${MAC_LAB:-00:c1:ab:00:11:03}
if ! ip link show vx-lab | grep -qi "\$M"; then
    echo "MAC di vx-lab cambiato dal sistema: lo rimetto a \$M"
    ip link set vx-lab address "\$M"
    ip neigh replace "\${GATEWAY_LAB:-192.168.200.21}" lladdr $MAC dev vx-lab nud permanent
fi
echo "tunnel riavviato, ping al router:"
ping -c 5 192.168.200.21
R
)"
echo "→ aggiorno la UNO Q: password dell'utente ${UNOQ%@*} (accesso SSH, poi sudo)"
ssh -t -o ConnectTimeout=10 "$UNOQ" "sudo sh -c '$REMOTO'" \
    || ko "aggiornamento della scheda o ping falliti: leggi il messaggio qui sopra"
ok "UNO Q aggiornata, il router risponde al ping"

# ── 4. SCADA ──
echo "→ aspetto lo SCADA (al massimo 40 s)"
collegato 40 && { ok "SCADA collegato alla RTU fisica, misure in arrivo"; exit 0; }
ko "il tunnel funziona ma lo SCADA non si collega: sulla scheda controlla  systemctl status rtu-quadro  (rtu-iec104 se usi la versione con gli IED)"
