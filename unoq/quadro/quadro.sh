#!/bin/bash
# quadro.sh — apre e chiude la linea elettrica (quadro simulato) di una RTU. Dal Terminale del Mac:
#
#   bash unoq/quadro/quadro.sh stato          legge lo stato
#   bash unoq/quadro/quadro.sh chiudi         linea IN TENSIONE  (LED 0-5 rossi)
#   bash unoq/quadro/quadro.sh apri           linea SEZIONATA    (LED 0-5 verdi)
#
#   --lab   il comando parte dal container SCADA e attraversa la rete del lab (192.168.200.20);
#           senza, va diretto alla scheda via Wi-Fi (192.168.1.86, si cambia con UNOQ_IP)
#   --rtu2  comanda la RTU2 (container, 192.168.200.10) invece della RTU1; passa sempre dal lab
#   --sbo   select-before-operate: prima seleziona, poi esegue
set -uo pipefail
QUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROGETTO="$(cd "$QUI/../.." && pwd)"
CLIENTE="$QUI/scada/comando_quadro.py"
AZIONE="" LAB=no RTU=192.168.200.20 EXTRA=()
for a in "$@"; do case "$a" in
    stato|apri|chiudi) AZIONE="$a" ;;
    --lab) LAB=si ;;
    --rtu2) LAB=si RTU=192.168.200.10 ;;
    --sbo) EXTRA+=(--sbo) ;;
    *) echo "uso: $0 stato|apri|chiudi [--lab] [--rtu2] [--sbo]"; exit 2 ;;
esac; done
[ -n "$AZIONE" ] || { echo "uso: $0 stato|apri|chiudi [--lab] [--rtu2] [--sbo]"; exit 2; }

if [ "$LAB" = no ]; then
    python3 "$CLIENTE" "${UNOQ_IP:-192.168.1.86}" "$AZIONE" ${EXTRA[@]+"${EXTRA[@]}"}
else
    DEV="$(docker ps -q --filter "label=devcontainer.local_folder=$PROGETTO" 2>/dev/null | head -1)"
    [ -n "$DEV" ] || { echo "✗ devcontainer spento: aprilo in VS Code e avvia il lab"; exit 1; }
    docker exec -i "$DEV" docker exec -i SCADA python3 - $RTU "$AZIONE" ${EXTRA[@]+"${EXTRA[@]}"} < "$CLIENTE"
fi
