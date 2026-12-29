'use strict';
// Richieste da altri siti e richieste malformate. Il server parte con un PATH vuoto: non trova gnmic, docker o pkill,
// quindi non tocca un laboratorio acceso sulla stessa macchina.
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const http = require('http');
const { spawn } = require('child_process');
const { crossSite } = require('../lib/origin');

const post = headers => crossSite({ method: 'POST', headers: { host: 'localhost:3000', ...headers } });

test('crossSite: rifiuta gli altri siti, accetta la pagina stessa e chi non è un browser', () => {
    assert.equal(post({}), false);
    assert.equal(post({ origin: 'http://localhost:3000' }), false);
    assert.equal(post({ origin: 'https://evil.example' }), true);
    assert.equal(post({ origin: 'http://localhost:3100' }), true);
    assert.equal(post({ origin: 'null' }), true);
    assert.equal(post({ 'sec-fetch-site': 'cross-site' }), true);
    assert.equal(post({ 'sec-fetch-site': 'same-site' }), true);
    assert.equal(crossSite({ method: 'GET', headers: { host: 'x', origin: 'https://evil.example' } }), false);
});

test('crossSite: dietro un proxy vale il nome pubblico', () => {
    const o = 'https://lab-3000.app.github.dev';
    assert.equal(post({ origin: o, 'x-forwarded-host': 'lab-3000.app.github.dev' }), false);
    assert.equal(post({ origin: o, 'sec-fetch-site': 'same-origin' }), false);
    assert.equal(post({ origin: 'https://evil.example', 'x-forwarded-host': 'lab-3000.app.github.dev' }), true);
});

test('le due copie di origin.js sono identiche', () => {
    const read = d => fs.readFileSync(path.join(__dirname, '..', d), 'utf8');
    assert.equal(read('lib/origin.js'), read('../agentic-ip-lab/lib/origin.js'));
});

test('il server risponde 400 e 403 senza fermarsi e non manda CORS', async () => {
    const port = 3410 + (process.pid % 50);
    const srv = spawn(process.execPath, ['-e', `require('./lib/context').PORT = ${port}; require('./ping-service.js')`], { cwd: path.join(__dirname, '..'), stdio: ['ignore', 'pipe', 'ignore'],
        env: { PATH: fs.mkdtempSync(path.join(os.tmpdir(), 'vuoto-')), NET_ACCESS: 'host', DASH_HOST: '127.0.0.1' } });
    const req = (method, p, headers = {}) => new Promise((ok, ko) => {
        const r = http.request({ host: '127.0.0.1', port, method, path: p, headers }, res => { res.resume(); res.on('end', () => ok(res)); });
        r.on('error', ko); r.end();
    });
    try {
        await new Promise((ok, ko) => { const t = setTimeout(() => ko(new Error('server non partito')), 8000); srv.stdout.on('data', d => { if (String(d).includes('running on')) { clearTimeout(t); ok(); } }); });
        assert.equal((await req('GET', 'http://[')).statusCode, 400);
        assert.equal((await req('POST', '/api/services', { origin: 'https://evil.example' })).statusCode, 403);
        const h = await req('GET', '/health', { origin: 'https://evil.example' });
        assert.equal(h.statusCode, 200);
        assert.equal(h.headers['access-control-allow-origin'], undefined);
        assert.equal(srv.exitCode, null);
    } finally { srv.kill(); }
});
