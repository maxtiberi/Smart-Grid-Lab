#!/usr/bin/env node
'use strict';
// attiva-rtu2.js — porta il servizio SCADA della RTU2 su un lab GIÀ ACCESO, senza ricrearlo.
// Serve una volta sola: dal prossimo avvio la stessa configurazione arriva da network.yaml e saved-configs/.
// Da lanciare nel devcontainer:
//
//   node SMART-GRID-DEMO/scripts/attiva-rtu2.js prova      i router controllano i comandi e li scartano
//   node SMART-GRID-DEMO/scripts/attiva-rtu2.js applica    router, RTU2 e riavvio del solo programma dello SCADA
//
// Con «applica» la sessione SCADA della RTU1 cade per qualche secondo e poi riprende.

const path = require('path');
const { spawnSync } = require('child_process');
const ROOT = path.join(__dirname, '..', '..');
const { sros, candidateResult } = require(path.join(ROOT, 'SmartGrid-Nokia-Dashboard', 'services'));

const B = '/configure router "Base"', V = '/configure service vprn "RTU-SCADA"';
const vicino = (ip, locale) => [`${B} bgp neighbor "${ip}" admin-state enable`, `${B} bgp neighbor "${ip}" group "SCADA"`,
    `${B} bgp neighbor "${ip}" local-address ${locale}`, `${B} bgp neighbor "${ip}" peer-as 65000`];
// gli stessi valori di saved-configs/{ACCESS1-3,dc1,dc2}.cfg
const COMANDI = {
    'ACCESS1-3': [
        '/configure policy-options policy-statement "SCADA-PREFER-DC1" entry 10 action action-type accept',
        '/configure policy-options policy-statement "SCADA-PREFER-DC1" entry 10 action local-preference 200',
        '/configure port 1/1/c4 admin-state enable', '/configure port 1/1/c4 connector breakout c1-10g',
        '/configure port 1/1/c4/1 admin-state enable', '/configure port 1/1/c4/1 ethernet mode access',
        `${B} autonomous-system 65000`, `${B} bgp admin-state enable`, `${B} bgp local-as as-number 65000`,
        `${B} bgp next-hop-resolution labeled-routes transport-tunnel family vpn resolution-filter sr-isis true`,
        `${B} bgp group "SCADA" admin-state enable`, `${B} bgp group "SCADA" family vpn-ipv4 true`,
        ...vicino('10.0.0.1', '100.10.0.3'), `${B} bgp neighbor "10.0.0.1" vpn-apply-import true`,
        `${B} bgp neighbor "10.0.0.1" import policy ["SCADA-PREFER-DC1"]`,
        ...vicino('10.0.0.2', '100.10.0.3'),
        `${V} admin-state enable`, `${V} service-id 200`, `${V} customer "1"`,
        `${V} bgp-ipvpn mpls admin-state enable`, `${V} bgp-ipvpn mpls route-distinguisher "65000:200"`,
        `${V} bgp-ipvpn mpls vrf-target community "target:65000:200"`,
        `${V} bgp-ipvpn mpls auto-bind-tunnel resolution filter`, `${V} bgp-ipvpn mpls auto-bind-tunnel resolution-filter sr-isis true`,
        `${V} interface "to-RTU" admin-state enable`, `${V} interface "to-RTU" ipv4 primary address 192.168.200.9`,
        `${V} interface "to-RTU" ipv4 primary prefix-length 29`, `${V} interface "to-RTU" sap 1/1/c4/1 admin-state enable`],
    dc1: vicino('100.10.0.3', '10.0.0.1'),
    dc2: vicino('100.10.0.3', '10.0.0.2'),
};

function docker(...args) {
    const r = spawnSync('docker', args, { encoding: 'utf8' });
    if (r.status !== 0) throw new Error(`docker ${args.slice(0, 3).join(' ')}: ${(r.stderr || '').trim() || 'errore ' + r.status}`);
    return r.stdout;
}
// pkill in una sessione sua: nella stessa shell che poi avvia il programma troverebbe, e fermerebbe, anche quella
function ferma(nodo, ...programmi) {
    for (const p of programmi) spawnSync('docker', ['exec', nodo, 'pkill', '-f', p]);
}
async function router(commit) {
    for (const [nodo, comandi] of Object.entries(COMANDI)) {
        const out = await sros(nodo, ['edit-config private', ...comandi, 'exit all', 'validate', 'compare', commit ? 'commit' : 'discard', 'quit-config']);
        const { errors } = candidateResult({ out, timedOut: false }, commit);
        if (errors.length) throw new Error(`${nodo}:\n  ${errors.join('\n  ')}`);
        console.log(`✓ ${nodo}: ${commit ? 'configurazione applicata' : 'comandi validi, nessuna modifica fatta'}`);
    }
}
function rtu2() {
    docker('exec', 'RTU2', 'mkdir', '-p', '/opt/quadro');
    if (!docker('exec', 'RTU2', 'sh', '-c', 'ls /opt/quadro').trim()) docker('cp', path.join(ROOT, 'unoq', 'quadro') + '/.', 'RTU2:/opt/quadro');
    ferma('RTU2', 'rtu_responder.py', 'rtu_quadro.py');
    docker('exec', 'RTU2', 'sh', '-c', `sleep 1; ip route replace 192.168.200.0/29 via 192.168.200.9
        PYTHONDONTWRITEBYTECODE=1 RTU_BIND=192.168.200.10 nohup python3 /opt/quadro/scada/rtu_quadro.py --config /opt/quadro/deploy/rtu2.json --senza-bridge >/tmp/rtu-quadro.log 2>&1 </dev/null &`);
    console.log('✓ RTU2: quadro simulato avviato');
}
function scada() {
    // /opt/scada è la cartella del progetto: se è ancora quella di prima, si usa una copia
    let dir = '/opt/scada';
    if (spawnSync('docker', ['exec', 'SCADA', 'grep', '-q', 'SCADA_RTUS', '/opt/scada/scada_server.py']).status !== 0) {
        dir = '/opt/scada-rtu2';
        docker('exec', 'SCADA', 'mkdir', '-p', dir);
        docker('cp', path.join(ROOT, 'SMART-GRID-DEMO', 'scada-simulator') + '/.', `SCADA:${dir}`);
    }
    ferma('SCADA', 'scada_server.py');
    docker('exec', 'SCADA', 'sh', '-c', `sleep 1
        PYTHONDONTWRITEBYTECODE=1 SCADA_RTUS=RTU1=192.168.200.20,RTU2=192.168.200.10 SCADA_SVC_IP=192.168.200.1 SCADA_SVC_CIDR=29 SCADA_PRIMARY_IF=eth1 SCADA_BACKUP_IF=eth2 nohup python3 ${dir}/scada_server.py >/tmp/scada.log 2>&1 </dev/null &`);
    console.log(`✓ SCADA riavviato da ${dir}: una sessione per RTU1 e una per RTU2`);
}
async function main() {
    const azione = process.argv[2];
    if (!['prova', 'applica'].includes(azione)) { console.error('uso: node attiva-rtu2.js prova|applica'); process.exit(2); }
    await router(false);
    if (azione === 'prova') return;
    await router(true);
    rtu2();
    scada();
    for (let i = 0; i < 30; i++) {
        await new Promise(r => setTimeout(r, 2000));
        const log = docker('exec', 'SCADA', 'cat', '/tmp/scada.log');
        if (['RTU1', 'RTU2'].every(r => log.includes(`[${r}] STARTDT_CON received`))) return console.log('✓ sessioni IEC 104 attive con RTU1 e RTU2');
    }
    throw new Error('dopo un minuto manca una sessione: guarda «docker exec SCADA tail /tmp/scada.log»');
}
main().catch(e => { console.error('✗ ' + e.message); process.exit(1); });
