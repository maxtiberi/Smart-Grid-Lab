#!/bin/bash
# scatto.sh — scatto (trip) della teleprotezione GOOSE che apre i quadri, e richiusura. Dal Terminale del Mac:
#
#   bash unoq/quadro/scatto.sh             scatto dato alla RTU2: via GOOSE arriva alla RTU1 e apre i due quadri
#   bash unoq/quadro/scatto.sh --rtu1      lo stesso, ma lo scatto parte dalla RTU1
#   bash unoq/quadro/scatto.sh richiudi    toglie lo scatto e richiude i due quadri con un comando dello SCADA
#   bash unoq/quadro/scatto.sh stato       protezione e quadri, senza cambiare niente
#   bash unoq/quadro/scatto.sh attiva      collega protezione e quadri su un lab GIA' ACCESO, senza riavviare niente
#                                          (dal prossimo avvio del lab non serve)
#
# Per la demo: prima «richiudi» (quadri in tensione, LED rossi), poi lo scatto, poi di nuovo «richiudi».
set -uo pipefail
QUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCADA_SIM="$QUI/../../SMART-GRID-DEMO/scada-simulator"
# la cartella principale del progetto, anche se lo script e' in un worktree: e' quella del devcontainer
PROGETTO="$(cd "$QUI" && cd "$(git rev-parse --git-common-dir 2>/dev/null || echo ../../.git)/.." && pwd)"
uso() { echo "uso: $0 [scatta] [--rtu1] | richiudi | stato | attiva"; exit 2; }
AZIONE=scatta DA=RTU2
for a in "$@"; do case "$a" in
    scatta|richiudi|stato|attiva) AZIONE="$a" ;;
    --rtu1) DA=RTU1 ;;
    *) uso ;;
esac; done
[ "$DA" = RTU2 ] || [ "$AZIONE" = scatta ] || uso

DEV="$(docker ps -q --filter "label=devcontainer.local_folder=$PROGETTO" 2>/dev/null | head -1)"
[ -n "$DEV" ] || { echo "✗ devcontainer spento: aprilo in VS Code e avvia il lab"; exit 1; }
nel()  { docker exec -i "$DEV" docker exec -i "$@"; }                         # nel <container> <comando...>
api()  { nel "$1" curl -s -m 5 --noproxy '*' "${@:3}" "http://127.0.0.1:8850/$2"; }
trip() { api "$1" status | grep -q '"trip_asserted": true'; }                 # vero se la protezione e' scattata
ip_di() { [ "$1" = RTU1 ] && echo 192.168.200.20 || echo 192.168.200.10; }
quadro() { nel SCADA python3 - "$(ip_di "$1")" "$2" < "$QUI/scada/comando_quadro.py" 2>&1; }   # dallo SCADA
collegato() { nel "$1" pgrep -f '[t]rip_quadro.py' >/dev/null 2>&1; }

mostra() {   # mostra <RTU>
    local s q; s="$(api "$1" status)"
    case "$s" in *'"trip_asserted": true'*) s="SCATTATA" ;; *'"trip_asserted": false'*) s="a riposo" ;; *) s="NON RISPONDE" ;; esac
    q="$(quadro "$1" stato | sed -n 's/.*stato quadro[^:]*: \(.*\) \[.*/\1/p' | tail -1)"
    printf '  %s  protezione %-12s  quadro %s\n' "$1" "$s" "${q:-NON RISPONDE}"
}

attiva() {   # il programma viene copiato nel container: funziona anche se la cartella montata e' di prima
    local r esito=0
    if nel RTU1 ip link show br-uno >/dev/null 2>&1; then
        nel RTU1 ip addr replace 192.168.200.22/29 dev br-uno || { echo "✗ RTU1: indirizzo verso la scheda non assegnato"; exit 1; }
    fi
    for r in RTU1 RTU2; do
        if [ "$r" = RTU1 ] && ! nel RTU1 ip link show br-uno >/dev/null 2>&1; then
            echo "  RTU1 e' in modalita' virtuale: non ha un quadro da aprire"; continue
        fi
        nel "$r" pkill -f '[t]rip_quadro.py' 2>/dev/null
        nel "$r" sh -c 'cat > /tmp/trip_quadro.py' < "$SCADA_SIM/trip_quadro.py"
        nel "$r" sh -c "nohup python3 /tmp/trip_quadro.py $(ip_di $r) >/tmp/trip-quadro.log 2>&1 </dev/null &"
        sleep 1
        if collegato "$r"; then echo "✓ $r: uno scatto GOOSE apre il quadro $(ip_di $r)"
        else echo "✗ $r: trip_quadro.py non e' partito"; nel "$r" tail -3 /tmp/trip-quadro.log; esito=1; fi
    done
    return $esito
}

scatta() {
    local r
    for r in RTU1 RTU2; do
        collegato $r || echo "! $r: scatto non collegato al quadro (bash $0 attiva)"
    done
    if trip RTU1 || trip RTU2; then echo "✗ la protezione e' gia' scattata: prima  bash $0 richiudi"; exit 1; fi
    api "$DA" trip -X POST >/dev/null || { echo "✗ la protezione di $DA non risponde"; exit 1; }
    echo "⚡ scatto dato alla $DA"
    sleep 2
    mostra RTU1; mostra RTU2
}

richiudi() {
    local r i esito=0
    # I due clear insieme: se una RTU e' ancora scattata il suo GOOSE fa riscattare l'altra. Si controlla e, se serve, si ripete.
    for i in 1 2 3 4 5; do
        api RTU1 clear -X POST >/dev/null & api RTU2 clear -X POST >/dev/null & wait
        sleep 1.5
        trip RTU1 || trip RTU2 || break
        [ "$i" -lt 5 ] || { echo "✗ la protezione resta scattata: quadri non richiusi"; exit 1; }
    done
    echo "✓ protezione a riposo"
    for r in RTU1 RTU2; do
        if quadro $r chiudi >/dev/null; then echo "✓ $r: quadro richiuso dallo SCADA"
        else echo "✗ $r: il quadro non ha confermato la chiusura"; esito=1; fi
    done
    mostra RTU1; mostra RTU2
    return $esito
}

case "$AZIONE" in
    attiva) attiva ;;
    scatta) scatta ;;
    richiudi) richiudi ;;
    stato) for r in RTU1 RTU2; do collegato $r || echo "! $r: scatto non collegato al quadro"; done; mostra RTU1; mostra RTU2 ;;
esac
