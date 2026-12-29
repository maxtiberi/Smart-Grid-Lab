'use strict';
// La versione inglese di services.html deve tradurre tutti i messaggi che services.js scrive in italiano.
// Le regole si leggono dalla pagina stessa; i messaggi vengono dal motore quando si può, altrimenti da un elenco.
//   node --test SmartGrid-Nokia-Dashboard/test/
const test = require('node:test');
const assert = require('node:assert/strict');
const os = require('os');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

process.env.SERVICES_DIR = fs.mkdtempSync(path.join(os.tmpdir(), 'svc-en-test-'));
const { normalize, plan, candidateResult } = require('../services');
const DASH = path.join(__dirname, '..');
const SITES = Object.keys(require('../config.json').topology.sites).filter(k => !k.startsWith('_'));

function translator(lang) {
    const html = fs.readFileSync(path.join(DASH, 'services.html'), 'utf8');
    const js = html.slice(html.indexOf('const LANG = I18N.lang;'), html.indexOf('// ── utilità ──'));
    assert.ok(js.includes('function tr('));
    const ctx = vm.createContext({ window: {}, localStorage: { getItem: () => lang } });
    vm.runInContext(fs.readFileSync(path.join(DASH, 'i18n.js'), 'utf8') + '\nvar I18N = window.I18N;\n' + js + '\nvar out = { tr, IT_JS, EN_JS, EN };', ctx);
    return ctx.out;
}
const { tr, IT_JS, EN_JS, EN } = translator('en');
const ITALIAN = /[àèéìòù]|\b(il|lo|la|le|gli|di|del|dal|dalla|dei|su|sul|sulla|con|non|per|tra|già|una|servizio|sito|siti|porta|nome|valido|metrica|verso|trasporto|condivisa|scaduto|router ha|comandi|creata|rimoss[oa])\b/i;
const english = m => { const t = tr(m); assert.notEqual(t, m, `senza traduzione: ${m}`); assert.doesNotMatch(t, ITALIAN, `tradotto in parte: ${t}`); };

const base = (o = {}) => ({ name: 'TEST-SVC', type: 'evpn', vlan: 210, service_id: 410, transport: 'pce',
    sites: [{ node: SITES[0], ip: '172.16.210.1/24' }, { node: SITES[1], ip: '172.16.210.2/24' }], ...o });

test('errori di validazione in inglese', () => {
    const bad = [{ name: 'a b' }, { name: 'TELEPROTECTION' }, { type: 'x' }, { vlan: 1 }, { service_id: 1 }, { type: 'vpls' }, { sites: [{ node: SITES[0] }] },
        { sites: [{ node: SITES[0] }, { node: SITES[0] }] }, { sites: [{ node: SITES[0] }, { node: 'dc1' }] }, { sites: [{ node: SITES[0], ip: '1.2/24' }, { node: SITES[1] }] },
        { type: 'vpls', transport: 'sr-isis', sites: [{ node: SITES[0] }] }];
    for (const o of bad) { const { errors } = normalize(base(o)); assert.ok(errors.length); errors.forEach(english); }
});

test("note dell'anteprima in inglese", () => {
    for (const o of [{}, { transport: 'sr-isis' }, { type: 'vpls', transport: 'sr-isis' }])
        for (const layers of Object.values(plan(normalize(base(o)).spec, {}))) for (const l of layers) { english(l.note); assert.ok(EN_JS.layer[l.layer]); }
});

test('errori delle sessioni con i router in inglese', () => {
    for (const r of [{ out: '' }, { out: 'Permission denied' }, { out: '', timedOut: true }, { out: 'MINOR: MGMT_CORE #2102: locked' }])
        for (const commit of [true, false]) candidateResult(r, commit).errors.forEach(e => { english(e); english(`ACCESS1-1: ${e}`); });
});

test('registro operazioni in inglese', () => {
    ['LSP a-b già presente', 'LSP a-b creata dal PCE (ACCESS1-1 → ACCESS1-3, metrica te)', 'LSP a-b non creata', 'LSP a-b: cancellata',
        'LSP a-b: nessuna sessione PCEP attiva e sincronizzata con ACCESS1-1', 'ACCESS1-1: applico 12 comandi (porta, bgp, pce, servizio)',
        'ACCESS1-1: commit eseguito (3 righe cambiate)', 'ACCESS1-1: commit eseguito (nessuna differenza)', 'ACCESS1-1: rollback eseguito', 'ACCESS1-1: rollback fallito',
        'servizio X salvato nel registro (services/X.json)', 'servizio X tolto dal registro', 'servizio X non presente nel registro',
        'destinazioni EVPN non ancora risolte: reset della sessione BGP EVPN tra i siti', 'ACCESS1-1: servizio rimosso', 'RTU1: eth1.210 rimossa',
        'ACCESS1-1: servizio Up, tunnel 10.0.0.1 sr-te', 'ACCESS1-1: servizio ?', 'ping RTU1 → RTU2 su VLAN 210: riuscito', 'ping RTU1 → RTU2 su VLAN 210: non passa',
        'service-id 400 già usato dal servizio X', 'VLAN 210 già usata dal servizio X', 'ACCESS1-1: service-id 400 già usato da X', 'ACCESS1-1: la VLAN 210 è già usata (X)',
        'il PCE non risponde: avvia il lab con PCE oppure scegli il trasporto SR-ISIS', 'ACCESS1-1: manca il template "pce-init-sr" (lab senza PCE)',
        'ACCESS1-1: configurazione non letta (tempo scaduto)', 'ACCESS1-1: configurazione non letta (nessuna risposta)',
        'JSON non valido', 'servizio sconosciuto', 'job sconosciuto', 'metodo non consentito', 'non trovato', 'topologia non disponibile (HTTP 500)'].forEach(english);
});

test('messaggi sconosciuti invariati, e in italiano nessuna modifica', () => {
    assert.equal(tr('MINOR: MGMT_CORE #2203: x; y'), 'MINOR: MGMT_CORE #2203: x; y');
    const it = translator('it').tr;
    for (const m of ['ACCESS1-1: servizio rimosso', 'servono almeno due siti']) assert.equal(it(m), m);
});

test('testi fissi: ogni chiave ha la versione inglese', () => {
    assert.deepEqual(Object.keys(EN_JS).sort(), Object.keys(IT_JS).sort());
    const html = fs.readFileSync(path.join(DASH, 'services.html'), 'utf8');
    for (const [, k] of html.matchAll(/data-t="(\w+)"/g)) assert.ok(EN[k], `data-t="${k}" senza inglese`);
});
