'use strict';
// Test della lettura del log dello SCADA (lib/scada.js): nessun container coinvolto.
const test = require('node:test');
const assert = require('node:assert/strict');
const { parseOutput, LOG_CMD } = require('../lib/scada');

const HEAD = '[10:00:00] SCADA connecting via eth1 -> 192.168.200.20:2404\n[10:00:00] SCADA TCP up on eth1; sending STARTDT\n[10:00:00] SCADA STARTDT_CON received — session up\n';
const MEAS = '[10:30:00] SCADA <- RTU I send=1800 ioa=4001 val=132.043 q=0x00\n';
const out = (tail, now) => `${HEAD}---SPLIT---\n${tail}---NOW---${now}\n`;

test('sessione attiva sull\'interfaccia primaria', () => {
    const s = parseOutput(out(MEAS, '10:30:01'));
    assert.deepEqual([s.sessionUp, s.activeIface, s.lastVal, s.lastIoa, s.ageSec, s.stale], [true, 'eth1', 132.043, 4001, 1, false]);
});
test('una caduta dopo l\'ultima misura conta come sessione giù', () => {
    assert.equal(parseOutput(out(MEAS + '[10:30:05] SCADA session on eth1 failed: reset\n', '10:30:06')).sessionUp, false);
});
test('passaggio al backup', () => {
    const s = parseOutput(out('[10:30:05] SCADA primary eth1 failed — failing over to backup eth2\n[10:30:06] SCADA connecting via eth2 -> 192.168.200.20:2404\n[10:30:06] SCADA STARTDT_CON received — session up\n', '10:30:07'));
    assert.deepEqual([s.sessionUp, s.activeIface, s.failedOver], [true, 'eth2', true]);
});
test('log fermo: la sessione non è più attiva, anche a cavallo della mezzanotte', () => {
    assert.equal(parseOutput(out(MEAS, '10:35:00')).stale, true);
    assert.equal(parseOutput(out(MEAS, '10:35:00')).sessionUp, false);
    assert.equal(parseOutput(out(MEAS.replace('10:30:00', '23:59:58'), '00:00:01')).ageSec, 3);
});
test('passaggio al backup nel mezzo del log: arriva dagli eventi di linea, non da inizio e fine', () => {
    const inizio = '[10:00:00] SCADA start: primary=eth1 backup=eth2 target=192.168.200.20:2404 primary-retries=5\n[10:00:00] SCADA connecting via eth1 -> 192.168.200.20:2404\n';
    const eventi = '[10:01:05] SCADA connecting via eth2 -> 192.168.200.20:2404\n[10:01:05] SCADA TCP up on eth2; sending STARTDT\n[10:01:05] SCADA STARTDT_CON received — session up\n';
    const s = parseOutput(`${inizio}${eventi}---SPLIT---\n${MEAS}---NOW---10:30:01\n`);
    assert.deepEqual([s.sessionUp, s.activeIface, s.failedOver], [true, 'eth2', true]);
});
test('ritorno sulla primaria e ruoli letti dal log', () => {
    const base = '[10:00:00] SCADA start: primary=eth2 backup=eth1 target=192.168.200.20:2404 primary-retries=5\n';
    const su = (n) => `[10:01:00] SCADA connecting via ${n} -> 192.168.200.20:2404\n[10:01:00] SCADA TCP up on ${n}; sending STARTDT\n`;
    const leggi = (righe) => parseOutput(`${base}${righe}---SPLIT---\n${MEAS}---NOW---10:30:01\n`);
    const a = leggi(su('eth1')), b = leggi(su('eth1') + su('eth2'));
    assert.deepEqual([a.primaryIface, a.activeIface, a.failedOver], ['eth2', 'eth1', true]);
    assert.deepEqual([b.activeIface, b.failedOver], ['eth2', false]);
});

// ── più RTU ──
const DUE = '[10:00:00] SCADA start: primary=eth1 backup=eth2 target=RTU1=192.168.200.20,RTU2=192.168.200.10 port=2404 primary-retries=5\n'
    + '[10:00:00] SCADA [RTU1] connecting via eth1 -> 192.168.200.20:2404\n[10:00:00] SCADA [RTU2] connecting via eth1 -> 192.168.200.10:2404\n'
    + '[10:00:00] SCADA [RTU1] STARTDT_CON received — session up\n[10:00:00] SCADA [RTU2] STARTDT_CON received — session up\n'
    + '[10:00:01] SCADA [RTU1] <- RTU I send=0 ioa=1001 breaker=open q=0x00\n[10:05:00] SCADA [RTU2] <- RTU I send=9 ioa=1001 breaker=closed q=0x00\n';
const mis = (n, v, t = '10:30:00') => `[${t}] SCADA [${n}] <- RTU I send=1800 ioa=4001 val=${v} q=0x00\n`;
const due = (tail, now = '10:30:01') => parseOutput(`${DUE}---SPLIT---\n${tail}---NOW---${now}\n`);

test('due RTU: misura, quadro e sessione di ciascuna', () => {
    const s = due(mis('RTU1', '0.012') + mis('RTU2', '132.043'));
    assert.deepEqual(s.rtus.map(r => [r.name, r.ip, r.sessionUp, r.lastVal, r.breaker]),
        [['RTU1', '192.168.200.20', true, 0.012, 'open'], ['RTU2', '192.168.200.10', true, 132.043, 'closed']]);
    assert.deepEqual([s.sessionUp, s.sessionsUp, s.lastVal, s.activeIface], [true, 2, 0.012, 'eth1']);
});
test('una RTU giù non spegne l\'altra', () => {
    const s = due(mis('RTU1', '132.0') + mis('RTU2', '132.0') + '[10:30:01] SCADA [RTU2] session on eth1 failed: recv: peer closed\n');
    assert.deepEqual([s.sessionUp, s.sessionsUp, s.rtus[0].sessionUp, s.rtus[1].sessionUp], [true, 1, true, false]);
});
test('dati fermi di una sola RTU', () => {
    const s = due(mis('RTU2', '132.0', '10:29:00') + mis('RTU1', '132.0'));
    assert.deepEqual(s.rtus.map(r => [r.stale, r.sessionUp]), [[false, true], [true, false]]);
    assert.equal(s.stale, false);
});
test('log della versione precedente: una sola RTU, riconosciuta dall\'indirizzo', () => {
    const s = parseOutput(out(MEAS, '10:30:01'));
    assert.deepEqual(s.rtus.map(r => [r.name, r.ip, r.lastVal, r.breaker]), [[null, '192.168.200.20', 132.043, null]]);
});
test('LOG_CMD su un log vero: ultimo evento di ogni RTU, in ordine', () => {
    const fs = require('fs'), path = require('path'), { execFileSync } = require('child_process');
    const f = path.join(fs.mkdtempSync(path.join(require('os').tmpdir(), 'scada-')), 'scada.log');
    let log = DUE; for (let i = 0; i < 100; i++) log += mis('RTU1', '0.01') + mis('RTU2', '132.0');
    fs.writeFileSync(f, log);
    const s = parseOutput(execFileSync('sh', ['-c', LOG_CMD.replaceAll('/tmp/scada.log', f).replace('$(date +%H:%M:%S)', '10:30:01')], { encoding: 'utf8' }));
    assert.deepEqual(s.rtus.map(r => [r.name, r.breaker, r.lastVal, r.sessionUp]), [['RTU1', 'open', 0.01, true], ['RTU2', 'closed', 132, true]]);
    assert.equal(s.primaryIface, 'eth1');
});
