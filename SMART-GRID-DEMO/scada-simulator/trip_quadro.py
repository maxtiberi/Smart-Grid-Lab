#!/usr/bin/env python3
"""Scatto della protezione -> apertura del quadro di una RTU.

Gira nel container della RTU accanto a tpt-daemon.py (GOOSE). Legge lo stato della
teleprotezione dalla sua API locale e, quando compare un trip (dato qui o arrivato via
GOOSE dall'altra RTU), manda al quadro della stessa RTU il comando APRI:

    C_SC_NA_1 (tipo 45), IOA 2001, SCS = 0, indirizzo dell'originatore 61

L'originatore 61 dice a rtu_quadro.py che il comando viene dalla protezione: sull'OLED e nel
log compare "TRIP GOOSE" invece di "APRI da <indirizzo>".

Regole:
  - apre una volta per ogni trip; se il quadro non risponde riprova finche' il trip e' attivo;
  - non chiude mai: finito il trip (clear) la richiusura e' un comando dello SCADA;
  - non blocca la richiusura mentre il trip e' ancora attivo;
  - il collegamento al quadro dura solo il tempo del comando: la scheda conta come SCADA
    (LED 7) qualunque sessione IEC 104 aperta.

Uso (nel container):
    python3 trip_quadro.py 192.168.200.20          # RTU1, la scheda UNO Q
    python3 trip_quadro.py 192.168.200.10          # RTU2, quadro virtuale
Solo libreria standard, un solo file: si puo' copiare da solo in un container gia' acceso.
"""

import argparse
import json
import socket
import time
import urllib.request

ORIGINE_PROTEZIONE = 61        # lo stesso valore in unoq/quadro/scada/rtu_quadro.py
IOA_COMANDO = 2001
STARTDT_ACT, STARTDT_CON = 0x07, 0x0B
C_SC_NA_1, COT_ACT, COT_ACTCON, NEGATIVO = 45, 6, 7, 0x40


def log(msg: str):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


def leggi_apdu(sock, buf: bytearray, scadenza: float) -> bytes:
    """Un APDU completo; TimeoutError allo scadere, ConnectionError se il quadro chiude."""
    while len(buf) < 2 or len(buf) < 2 + buf[1]:
        resta = scadenza - time.monotonic()
        if resta <= 0:
            raise TimeoutError("nessuna conferma dal quadro")
        sock.settimeout(resta)
        try:
            dati = sock.recv(4096)
        except socket.timeout:
            raise TimeoutError("nessuna conferma dal quadro")
        if not dati:
            raise ConnectionError("il quadro ha chiuso la connessione")
        buf += dati
    n = 2 + buf[1]
    apdu = bytes(buf[:n])
    del buf[:n]
    return apdu


def apri_quadro(ip: str, porta: int, ca: int = 1, attesa: float = 3.0):
    """Manda APRI e aspetta la conferma. OSError (anche TimeoutError) se non arriva."""
    with socket.create_connection((ip, porta), timeout=attesa) as s:
        scadenza, buf = time.monotonic() + attesa, bytearray()
        s.sendall(bytes([0x68, 4, STARTDT_ACT, 0, 0, 0]))
        while leggi_apdu(s, buf, scadenza)[2] != STARTDT_CON:
            pass
        s.sendall(bytes([0x68, 14, 0, 0, 0, 0, C_SC_NA_1, 1, COT_ACT, ORIGINE_PROTEZIONE, ca & 0xFF, ca >> 8,
                         IOA_COMANDO & 0xFF, IOA_COMANDO >> 8, 0, 0]))
        while True:
            a = leggi_apdu(s, buf, scadenza)
            if a[2] & 1 == 0 and len(a) >= 16 and a[6] == C_SC_NA_1:      # le misure si ignorano
                if a[8] & NEGATIVO or a[8] & 0x3F != COT_ACTCON:
                    raise ConnectionError(f"comando rifiutato dal quadro (causa {a[8] & 0x3F})")
                return


def stato_protezione(url: str) -> dict:
    # senza proxy: l'API e' in questo stesso container
    with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(url, timeout=2) as r:
        return json.load(r)


class Scatto:
    """Decide quando aprire: una volta per ogni trip, riconosciuto dal suo istante (trip_ts)."""

    def __init__(self, apri, riprova: float = 2.0):
        self.apri, self.riprova = apri, riprova
        self.fatto = None              # trip_ts dell'ultimo trip gia' eseguito
        self.visto = None              # trip_ts dell'ultimo trip scritto nel log
        self.prossimo, self.errore = 0.0, None

    def passo(self, stato: dict):
        ts = stato.get("trip_ts")
        if not stato.get("trip_asserted"):
            if self.visto is not None:
                log("trip rientrato: il quadro resta aperto finche' lo SCADA non lo richiude")
            self.visto = self.fatto = None
            return
        if ts != self.visto:
            da = "dall'altra RTU via GOOSE" if stato.get("trip_source") == "intertrip" else "da questa RTU"
            log(f"TRIP {da}: apro il quadro")
            self.visto, self.errore, self.prossimo = ts, None, 0.0
        if ts == self.fatto or time.monotonic() < self.prossimo:
            return
        inizio = time.monotonic()
        try:
            self.apri()
        except OSError as e:
            if str(e) != self.errore:
                log(f"quadro NON aperto: {e}. Riprovo finche' il trip e' attivo")
                self.errore = str(e)
            self.prossimo = time.monotonic() + self.riprova
            return
        self.fatto = ts
        log(f"quadro APERTO, confermato in {(time.monotonic() - inizio) * 1000:.0f} ms")


def main():
    ap = argparse.ArgumentParser(description="Apre il quadro della RTU quando scatta la teleprotezione GOOSE")
    ap.add_argument("quadro", help="indirizzo IEC 104 del quadro")
    ap.add_argument("--porta", type=int, default=2404)
    ap.add_argument("--ca", type=int, default=1, help="indirizzo comune ASDU")
    ap.add_argument("--api", default="http://127.0.0.1:8850/status", help="stato di tpt-daemon.py")
    ap.add_argument("--periodo", type=float, default=0.1, help="secondi tra due letture")
    a = ap.parse_args()

    scatto = Scatto(lambda: apri_quadro(a.quadro, a.porta, a.ca))
    log(f"in attesa di un trip da {a.api}; quadro {a.quadro}:{a.porta}")
    raggiungibile = True
    while True:
        try:
            stato = stato_protezione(a.api)
            if not raggiungibile:
                log("teleprotezione di nuovo raggiungibile")
            raggiungibile = True
        except (OSError, ValueError) as e:
            if raggiungibile:
                log(f"teleprotezione non raggiungibile: {e}")
            raggiungibile = False
            time.sleep(1)
            continue
        scatto.passo(stato)
        time.sleep(a.periodo)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
