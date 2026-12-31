'use strict';
// lib/scada.js — stato delle sessioni IEC 60870-5-104 tra lo SCADA e le RTU, ricavato dal log di scada_server.py
// (/tmp/scada.log nel container SCADA). parseLog è una funzione pura: test in test/scada.test.js.
//
// Le righe di una sessione portano il nome dell'RTU: «[10:00:00] SCADA [RTU2] <- RTU I …». Nel log di una versione
// precedente il nome manca: c'è una sola RTU, riconoscibile dall'indirizzo («connecting via eth1 -> 192.168.200.20»).

const STALE_S = 15;     // l'RTU manda una misura al secondo: oltre questo tempo il log è fermo

const secs = hms => hms.split(':').reduce((t, v) => t * 60 + Number(v), 0);
const TS = /^\[(\d+:\d+:\d+)\]/;

const newRtu = name => ({ name, ip: null, sessionUp: false, lastVal: null, lastTs: null, lastIoa: null, lastSendSeq: null, breaker: null, seen: null, ageSec: null, stale: false });

// eventLines: ultimi eventi di ogni sessione, in ordine; tailLines: attività recente; now: ora del container «HH:MM:SS»
function parseLog(eventLines, tailLines, now) {
    const all = [...eventLines, ...tailLines], rtus = new Map();
    let activeIface = null, primaryIface = 'eth1', backupIface = 'eth2';
    for (const line of all) {
        const tag = (line.match(/SCADA \[([\w.-]+)\] /) || [])[1] || null;
        let m = line.match(/start: primary=(\w+) backup=(\w+)/);
        if (m) { primaryIface = m[1]; backupIface = m[2]; continue; }
        const isSession = tag || /connecting via|TCP up on|STARTDT|TESTFR|session |ioa=/.test(line);
        if (!isSession) continue;
        if (!rtus.has(tag)) rtus.set(tag, newRtu(tag));
        const r = rtus.get(tag), ts = line.match(TS);
        if (ts) r.seen = ts[1];
        m = line.match(/connecting via (\w+)(?: -> ([\d.]+))?/);
        if (m) { activeIface = m[1]; r.sessionUp = false; if (m[2]) r.ip = m[2]; }
        m = line.match(/TCP up on (\w+);/);
        if (m) activeIface = m[1];
        if (line.includes('STARTDT_CON received')) r.sessionUp = true;
        if ((line.includes('session on') && line.includes('failed')) || line.includes('session lost') || line.includes('session ended')) r.sessionUp = false;
        // misura: «<- RTU I send=N ioa=4001 val=132.043 q=0x00». Se arriva, la sessione è attiva
        // (STARTDT_CON può essere fuori dalla finestra letta); una caduta successiva la smentisce.
        m = line.match(/ioa=(\d+)\s+val=(-?[\d.]+)/);
        if (m) {
            r.sessionUp = true;
            r.lastIoa = parseInt(m[1], 10);
            r.lastVal = parseFloat(m[2]);
            if (ts) r.lastTs = ts[1];
            const seq = line.match(/send=(\d+)/); if (seq) r.lastSendSeq = parseInt(seq[1], 10);
        }
        m = line.match(/ioa=1001\s+breaker=(closed|open)/);     // stato del quadro
        if (m) r.breaker = m[1];
    }
    if (!activeIface) activeIface = primaryIface;       // nel log solo misure: interfaccia primaria
    const failedOver = activeIface === backupIface;     // lo SCADA può tornare da solo sulla primaria
    // età dell'ultima riga di ogni sessione: un processo fermo lascia nel log una sessione che sembra attiva
    const list = [...rtus.values()].sort((a, b) => String(a.name).localeCompare(String(b.name)));
    for (const r of list) {
        if (now && r.seen) r.ageSec = (secs(now) - secs(r.seen) + 86400) % 86400;
        r.stale = r.ageSec != null && r.ageSec > STALE_S;
        if (r.stale) r.sessionUp = false;
        delete r.seen;
    }
    // sessionUp: almeno una sessione. I campi lastVal, lastTs… sono della prima RTU: chi ne vuole un'altra usa rtus
    const first = list[0] || newRtu(null);
    return { ok: true, running: all.length > 0, activeIface, primaryIface, backupIface, failedOver, rtus: list,
        sessionUp: list.some(r => r.sessionUp), sessionsUp: list.filter(r => r.sessionUp).length,
        lastVal: first.lastVal, lastTs: first.lastTs, lastIoa: first.lastIoa, lastSendSeq: first.lastSendSeq,
        ageSec: first.ageSec, stale: list.length > 0 && list.every(r => r.stale), lastLines: tailLines.slice(-12) };
}

// Comando eseguito nel container e lettura del suo output. Un passaggio al backup o un cambio del quadro possono
// stare nel mezzo del log, lontano dalle ultime righe: awk tiene l'ultima riga di ogni tipo per ogni RTU e le
// restituisce nell'ordine in cui sono state scritte.
const LOG_CMD = `awk '{ k = "" }
/start: primary/ { k = "start" }
/connecting via/ { k = "connecting" }
/TCP up on/ { k = "tcp" }
/STARTDT_CON received/ { k = "startdt" }
/session on .* failed/ { k = "failed" }
/ioa=1001 / { k = "breaker" }
k != "" { t = ($3 ~ /^\\[/) ? $3 : ""; n[k t] = NR; l[k t] = $0 }
END { for (i in l) print n[i] "\\t" l[i] }' /tmp/scada.log | sort -n | cut -f2- && echo "---SPLIT---" && tail -60 /tmp/scada.log && echo "---NOW---$(date +%H:%M:%S)"`;
function parseOutput(out) {
    const lines = s => s.split('\n').filter(l => l.trim());
    const [body, now] = out.split('---NOW---');
    const [head, tail] = body.includes('---SPLIT---') ? body.split('---SPLIT---') : ['', body];
    return parseLog(lines(head), lines(tail), now ? now.trim() : null);
}

module.exports = { parseLog, parseOutput, LOG_CMD, STALE_S };
