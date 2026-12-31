# Prove della RTU fisica

Dal **Terminale del Mac**, nella cartella del progetto, con la scheda accesa, il lab avviato in modalità
fisica (`./lab.sh rtu stato`) e la finestra "Ponte RTU fisica" aperta.

La linea elettrica è il quadro simulato della scheda: nessun carico vero viene comandato.

## Comandi

| Azione | Via Wi‑Fi (diretto alla scheda) | Attraverso il lab (dal container SCADA) |
|---|---|---|
| Leggere lo stato | `bash unoq/quadro/quadro.sh stato` | `bash unoq/quadro/quadro.sh stato --lab` |
| **Chiudere** la linea (in tensione) | `bash unoq/quadro/quadro.sh chiudi` | `bash unoq/quadro/quadro.sh chiudi --lab` |
| **Aprire** la linea (sezionata) | `bash unoq/quadro/quadro.sh apri` | `bash unoq/quadro/quadro.sh apri --lab` |

Con `--sbo` il comando usa select-before-operate: prima seleziona, poi esegue.

Attenzione ai nomi: come per un interruttore, **chiudere** dà tensione (rosso, pericolo) e **aprire** la toglie (verde).

## A. Prova automatica (circa un minuto, non interrompe nulla)

```bash
bash unoq/quadro/test/prova-rtu.sh
```

Apre e chiude la linea via Wi‑Fi e attraverso il lab, con e senza selezione, controlla risposte e misure e alla fine
rimette la linea com'era. Con `--wifi` prova solo la scheda, anche a lab spento. `PAUSA=5` davanti al comando lascia
più tempo per guardare le luci.

## RTU2 (container)

La RTU2 usa lo stesso programma della scheda, senza LED né OLED. Si comanda solo attraverso il lab, con `--rtu2`:

```bash
bash unoq/quadro/quadro.sh chiudi --rtu2
```

La prova automatica è `bash unoq/quadro/test/prova-rtu.sh --rtu2`. Il risultato si vede nella dashboard, riquadro
SCADA, scheda "RTU2 Slave".

Su un lab già acceso prima di questa versione il servizio si attiva, nel devcontainer, con
`node SMART-GRID-DEMO/scripts/attiva-rtu2.js applica` (`prova` controlla soltanto). Dai deploy successivi c'è da solo.

## B. Prove a vista (non interrompono nulla)

LED 7 verde fisso in tutte. La dashboard è su http://127.0.0.1:3000/sinottico.html.

| # | Cosa fare | LED 0‑5 | OLED | Dashboard, riquadro SCADA |
|---|---|---|---|---|
| 1 | `quadro.sh chiudi` | giallo lampeggiante 1,5 s, poi rossi | MANOVRA per 5 s, poi TENSIONE e contatore comandi +1 | misura circa 132 |
| 2 | `quadro.sh apri` | giallo lampeggiante 1,5 s, poi verdi | MANOVRA per 5 s, poi SEZIONATO e contatore +1 | misura circa 0 |
| 3 | `quadro.sh chiudi --lab` | come la 1 | ultimo comando da 200.1 (lo SCADA) | come la 1 |
| 4 | `quadro.sh apri --lab --sbo` | come la 2 | come la 2 | come la 2 |
| 5 | `quadro.sh apri` con linea già aperta | giallo, poi ancora verdi | contatore +1, stato invariato | invariata |

Scatto della teleprotezione GOOSE (apre anche la RTU2):

| # | Cosa fare | LED 0‑5 | OLED | Dashboard, riquadro SCADA |
|---|---|---|---|---|
| 5a | `scatto.sh richiudi` | rossi | TENSIONE | breaker CLOSED su RTU1 e RTU2, misura circa 132 |
| 5b | `scatto.sh` | giallo lampeggiante 1,5 s, poi verdi | MANOVRA per 5 s con "TRIP GOOSE", poi SEZIONATO | breaker OPEN su RTU1 e RTU2, misura circa 0 |
| 5c | `scatto.sh richiudi` | giallo, poi rossi | ultimo comando CHIUDI da 200.1 | come la 5a |

## C. Prove che interrompono il collegamento

**Falle una alla volta** e aspetta che il LED 7 torni verde prima della successiva. In tutte, durante l'interruzione,
il LED 7 lampeggia rosso, l'OLED scrive "SCADA PERSO" e la dashboard segna la sessione giù. I LED 0‑5 non cambiano:
la linea resta com'era. Per vedere cosa fa lo SCADA:

```bash
docker exec -it $(docker ps -qf label=devcontainer.local_folder=$PWD) docker exec SCADA tail -f /tmp/scada.log
```

| # | Interruzione | Ripristino | Da verificare |
|---|---|---|---|
| 6 | Chiudi la finestra "Ponte RTU fisica" | `open ~/.smartgrid/ponte-rtu.command` | `quadro.sh stato` via Wi‑Fi risponde anche a ponte chiuso; con `--lab` no |
| 7 | `ssh -t arduino@192.168.1.86 "sudo systemctl restart rtu-quadro"` | da solo | la linea riparte nello stato salvato |
| 8 | Dopo un `chiudi`, togli e ridai alimentazione alla scheda | da solo, dopo l'avvio | linea ancora IN TENSIONE, LED 7 di nuovo verde senza comandi |
| 9 | Su ACCESS1‑1 spegni la porta `1/1/c4/1` (`admin-state disable` e `commit`) | `admin-state enable` e `commit` | come la 6, ma il guasto è nella rete |

Lo SCADA si accorge dell'interruzione al massimo in circa 35 secondi e poi riprova da solo. Dopo il ripristino può
servire circa un minuto.

Durante l'interruzione un comando via Wi‑Fi può far diventare verde il LED 7 per un attimo: la scheda conta come SCADA
qualunque collegamento IEC 104.

## D. Passaggio alla linea di riserva dello SCADA (solo dopo un nuovo deploy del lab)

Lo SCADA usa eth1 verso dc1 e, se cade, passa a eth2 verso dc2.

```bash
DEV=$(docker ps -qf label=devcontainer.local_folder=$PWD)
docker exec $DEV docker exec SCADA ip link set eth1 down
```

Entro circa un minuto il log deve dire `TCP up on eth2` e la dashboard "eth2, in use as backup". `quadro.sh stato --lab`
deve ancora rispondere. Ripristino:

```bash
docker exec $DEV docker exec SCADA ip link set eth1 up
docker exec $DEV docker exec SCADA pkill -f scada_server.py
docker exec -it -w /workspaces/$(basename $PWD) $DEV ./lab.sh fix
```

Lo SCADA non lascia da solo una riserva che funziona: per questo va riavviato con `lab.sh fix`.

## Se il LED 7 resta rosso

```bash
bash unoq/ricollega-rtu.sh --controlla
```

Dice quale pezzo è spento. Senza `--controlla` ricollega la scheda. Se lo SCADA è fermo: `./lab.sh fix` nel devcontainer.
