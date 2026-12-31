#!/bin/bash
# prova-rtu.sh — prova automatica di una RTU: apre e chiude la linea via Wi-Fi e attraverso il lab.
# Non interrompe il collegamento e alla fine rimette la linea com'era. Dal Terminale del Mac:
#
#   bash unoq/quadro/test/prova-rtu.sh             tutto (Wi-Fi e lab)
#   bash unoq/quadro/test/prova-rtu.sh --wifi      solo Wi-Fi, a lab spento
#   bash unoq/quadro/test/prova-rtu.sh --rtu2      la RTU2 (container), attraverso il lab
#   PAUSA=5 bash unoq/quadro/test/prova-rtu.sh     piu' tempo per guardare LED e OLED (predefinito 3 s)
set -uo pipefail
Q="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/quadro.sh"
PAUSA="${PAUSA:-3}"
VIE=("" --lab)
case "${1:-}" in "") ;; --wifi) VIE=("") ;; --rtu2) VIE=(--rtu2) ;; *) echo "uso: $0 [--wifi|--rtu2]"; exit 2 ;; esac
BUONE=0 FALLITE=0 ESITO=""

prova() {   # prova <descrizione> <testo atteso> <argomenti di quadro.sh>
    local nome="$1" atteso="$2" rc; shift 2
    ESITO="$(bash "$Q" "$@" 2>&1)"; rc=$?
    if [ $rc -eq 0 ] && grep -q "$atteso" <<<"$ESITO"; then echo "✓ $nome"; BUONE=$((BUONE+1)); return 0; fi
    echo "✗ $nome (atteso: $atteso)"; sed 's/^/    /' <<<"$ESITO" | tail -5; FALLITE=$((FALLITE+1)); return 1
}

if [ "${VIE[0]}" = --rtu2 ]; then
    prova "la RTU2 risponde attraverso il lab" "stato quadro" stato --rtu2 || { echo "La RTU2 non risponde: il lab e' acceso?"; exit 1; }
else
    prova "la RTU risponde via Wi-Fi" "stato quadro" stato || { echo "La scheda non risponde: e' accesa e in Wi-Fi?"; exit 1; }
fi
grep -q "IN TENSIONE" <<<"$ESITO" && INIZIALE=chiudi || INIZIALE=apri
trap 'bash "$Q" "$INIZIALE" ${VIE[0]:+"${VIE[0]}"} >/dev/null 2>&1' EXIT

for via in "${VIE[@]}"; do
    case "$via" in "") dove="Wi-Fi" ;; --rtu2) dove="RTU2" ;; *) dove="lab" ;; esac
    echo; echo "── comandi via $dove ──"
    prova "[$dove] CHIUDI: LED 0-5 rossi, OLED IN TENSIONE" "stato quadro.*IN TENSIONE" chiudi $via; sleep "$PAUSA"
    prova "[$dove] misura vicina a 132 kV" "misura tensione.*: 13[12]\.[0-9]* kV" stato $via
    prova "[$dove] APRI: LED 0-5 verdi, OLED SEZIONATO" "stato quadro.*SEZIONATO" apri $via; sleep "$PAUSA"
    prova "[$dove] misura vicina a 0 kV" "misura tensione.*: 0\.0[0-9]* kV" stato $via
    prova "[$dove] CHIUDI con selezione (SBO)" "(selezione) \[conferma\]" chiudi --sbo $via; sleep "$PAUSA"
    prova "[$dove] APRI con selezione (SBO)" "(selezione) \[conferma\]" apri --sbo $via; sleep "$PAUSA"
done
echo
echo "Riuscite: $BUONE  Fallite: $FALLITE  (la linea torna com'era: $INIZIALE)"
[ "$FALLITE" -eq 0 ]
