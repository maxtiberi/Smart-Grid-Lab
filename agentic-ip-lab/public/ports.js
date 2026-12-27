// Indirizzo di un altro servizio dello stesso host (es. la dashboard sulla porta 3000) visto dal browser.
// In un Codespace (<codespace>-<porta>.app.github.dev) e con cloud/accesso-web.sh (lab-<porta>.<dominio>) ogni porta ha
// un nome proprio in HTTPS: lì si cambia il nome, altrove la porta.
function portUrl(port, loc) {
  loc = loc || location;
  var m = loc.protocol === 'https:' && /^(.+)-(?:3000|3001|3100|9090)(\..+)$/.exec(loc.hostname);
  return m ? 'https://' + m[1] + '-' + port + m[2] + '/' : loc.protocol + '//' + loc.hostname + ':' + port + '/';
}
if (typeof module !== 'undefined') module.exports = { portUrl: portUrl };
