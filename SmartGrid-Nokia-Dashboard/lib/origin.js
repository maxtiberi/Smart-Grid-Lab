'use strict';
// Rifiuta le richieste che un ALTRO sito, aperto nello stesso browser, manda a questo server.
// Le pagine non hanno login: senza questo controllo basterebbe visitare un sito qualsiasi per far partire comandi.
// Chi non è un browser (curl, scenarios/run.py, client MCP) non manda queste intestazioni e continua a funzionare.
// Copia identica in SmartGrid-Nokia-Dashboard/lib/ e agentic-ip-lab/lib/ (lo verifica un test).
const SAFE = new Set(['GET', 'HEAD', 'OPTIONS']);

function crossSite(req) {
    if (SAFE.has(req.method)) return false;
    const h = req.headers;
    // Il browser la manda su HTTPS e localhost, e una pagina non può falsificarla
    const site = h['sec-fetch-site'];
    if (site) return site !== 'same-origin' && site !== 'none';
    if (h.origin === undefined) return false;
    let from; try { from = new URL(h.origin).host; } catch { return true; }   // comprende «Origin: null»
    // Dietro un proxy (Caddy, Codespaces) il nome pubblico è in X-Forwarded-Host
    const own = [h.host, ...String(h['x-forwarded-host'] || '').split(',')].map(x => String(x || '').trim().toLowerCase()).filter(Boolean);
    return !own.includes(from);
}

module.exports = { crossSite };
