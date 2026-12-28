#!/usr/bin/env bash
# Rende le pagine del laboratorio raggiungibili da Internet in HTTPS, con utente e password.
# Prima va eseguito cloud/installa-server.sh. Uso, sul server, come root:
#   bash cloud/accesso-web.sh                       senza un dominio proprio: usa <IP>.sslip.io
#   bash cloud/accesso-web.sh lab.example.com       con un dominio: servono due record DNS di tipo A verso l'IP del
#                                                   server, «lab.example.com» e «*.lab.example.com»
#   bash cloud/accesso-web.sh --disattiva           chiude l'accesso web: resta solo SSH
# Rilanciandolo si cambiano password o dominio. L'utente è «lab» (altro nome: UTENTE_WEB=nome bash cloud/accesso-web.sh).
#
# Davanti alle pagine c'è Caddy, che ottiene e rinnova da solo i certificati. Ogni porta del lab ha un suo nome:
# lab-3100 (Home), lab-3000 (dashboard), lab-3001 (Grafana), lab-9090 (Prometheus).
set -euo pipefail

CADDY_VER=2.11.9
CADDY_SHA=5b8cb7faf8726a2028ad96a66e54e6e81e8f361bc6175e5d22bbd997cc5177fb
PORTE_LAB=(3100 3000 3001 9090)
CONF=/etc/smartgrid-web/Caddyfile
UNITA=/etc/systemd/system/smartgrid-web.service

say() { printf '\n▶ %s\n' "$*"; }
die() { echo "✗ $*" >&2; exit 1; }
firewall() { echo "PORTE=$1" >/etc/default/smartgrid-firewall; systemctl restart smartgrid-firewall; }

[[ $EUID = 0 ]] || die "lancialo come root (sudo bash cloud/accesso-web.sh)"
[[ -d /run/systemd/system ]] || die "serve un server con systemd"
grep -qs 'SMARTGRID' /usr/local/sbin/smartgrid-firewall || die "esegui prima: bash cloud/installa-server.sh"

if [[ "${1:-}" = --disattiva ]]; then
    firewall 22
    systemctl disable --now smartgrid-web 2>/dev/null || true
    rm -f "$UNITA" "$CONF"; systemctl daemon-reload
    echo "✓ Accesso web chiuso: dall'esterno resta aperta solo SSH."
    exit 0
fi

# ── Nome del server ──────────────────────────────────────────────────────────
IP="$(ip -4 route get 1.1.1.1 | awk '{for (i = 1; i < NF; i++) if ($i == "src") {print $(i + 1); exit}}')"
DOMINIO="${1:-}"
if [[ -z "$DOMINIO" ]]; then
    [[ "$IP" =~ ^(10\.|127\.|192\.168\.|169\.254\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.) ]] &&
        die "il server vede solo un indirizzo privato ($IP): indica un dominio, per esempio  bash cloud/accesso-web.sh <IP pubblico con i trattini>.sslip.io"
    DOMINIO="${IP//./-}.sslip.io"
fi
DOMINIO="${DOMINIO,,}"
[[ "$DOMINIO" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || die "dominio non valido: $DOMINIO"
UTENTE="${UTENTE_WEB:-lab}"
[[ "$UTENTE" =~ ^[A-Za-z0-9_.-]+$ ]] || die "nome utente non valido: $UTENTE"

say "Controllo i nomi di $DOMINIO"
# Un DNS sbagliato farebbe fallire i certificati, e dopo pochi errori Let's Encrypt fa aspettare un'ora.
for n in "$DOMINIO" "${PORTE_LAB[@]/%/.$DOMINIO}"; do
    [[ "$n" = "$DOMINIO" ]] || n="lab-$n"
    a="$(getent ahostsv4 "$n" | awk 'NR == 1 {print $1}' || true)"
    [[ -n "$a" ]] || die "$n non esiste nel DNS: servono i record A «$DOMINIO» e «*.$DOMINIO» verso l'IP pubblico del server"
    [[ "$a" = "$IP" ]] || echo "  ! $n porta a $a, mentre questo server ha $IP: va bene solo se $a è il suo indirizzo pubblico"
done

# ── Password ─────────────────────────────────────────────────────────────────
GENERATA=0
if [[ -t 0 ]]; then
    while true; do
        read -r -s -p "Password per l'utente «$UTENTE» (almeno 12 caratteri, Invio per crearne una): " PW; echo
        [[ -n "$PW" ]] || break
        (( ${#PW} >= 12 )) || { echo "  troppo corta"; continue; }
        read -r -s -p "Ripetila: " PW2; echo
        [[ "$PW" = "$PW2" ]] && break
        echo "  le due password sono diverse"
    done
else PW=""; fi
[[ -n "$PW" ]] || { PW="$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"; GENERATA=1; }

# ── Caddy ────────────────────────────────────────────────────────────────────
if [[ "$(/usr/local/bin/caddy version 2>/dev/null)" != "v$CADDY_VER "* ]]; then
    say "Installo Caddy $CADDY_VER"
    TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
    curl -fsSL --retry 3 -o "$TMP/caddy.tar.gz" \
        "https://github.com/caddyserver/caddy/releases/download/v$CADDY_VER/caddy_${CADDY_VER}_linux_amd64.tar.gz"
    echo "$CADDY_SHA  $TMP/caddy.tar.gz" | sha256sum -c --quiet || die "il file di Caddy scaricato non corrisponde"
    tar -xzf "$TMP/caddy.tar.gz" -C "$TMP" --no-same-owner caddy
    install -m 755 "$TMP/caddy" /usr/local/bin/caddy
fi
HASH="$(printf '%s\n' "$PW" | /usr/local/bin/caddy hash-password)"
[[ "$HASH" = \$2* ]] || die "Caddy non ha creato l'impronta della password"

# ── Configurazione ───────────────────────────────────────────────────────────
say "Configuro l'accesso web"
id smartgrid-web >/dev/null 2>&1 || useradd --system --user-group --no-create-home --home-dir /var/lib/smartgrid-web --shell /usr/sbin/nologin smartgrid-web
install -d -m 750 -g smartgrid-web "$(dirname "$CONF")"
(
    umask 077
    cat <<CADDY
# Creato da cloud/accesso-web.sh: per cambiarlo rilancia lo script.
{
	admin off
}
(protetto) {
	route {
		basic_auth {
			$UTENTE $HASH
		}
		# un altro sito aperto nello stesso browser non deve poter comandare il lab
		@altro_sito {
			header Origin *
			not header_regexp Origin ^https://lab-($(IFS='|'; echo "${PORTE_LAB[*]}"))\.${DOMINIO//./\\.}\$
		}
		respond @altro_sito "Richiesta da un altro sito" 403
		# la password serve solo qui: Grafana la prenderebbe per una sua
		reverse_proxy 127.0.0.1:{args[0]} {
			header_up -Authorization
		}
	}
	handle_errors 502 {
		header Content-Type "text/plain; charset=utf-8"
		respond "Questo servizio non e' attivo sul server. Avvia il lab con ./lab.sh e le pagine con: bash start-all.sh --host 127.0.0.1 --no-open" 502
	}
}
$DOMINIO {
	redir https://lab-3100.$DOMINIO/
}
CADDY
    for p in "${PORTE_LAB[@]}"; do printf 'lab-%s.%s {\n\timport protetto %s\n}\n' "$p" "$DOMINIO" "$p"; done
) >"$CONF.nuovo"
chgrp smartgrid-web "$CONF.nuovo"; chmod 640 "$CONF.nuovo"
XDG_DATA_HOME=/tmp /usr/local/bin/caddy validate --config "$CONF.nuovo" --adapter caddyfile >/dev/null 2>&1 || die "configurazione di Caddy non valida: $CONF.nuovo"
mv "$CONF.nuovo" "$CONF"

cat >"$UNITA" <<'UNIT'
[Unit]
Description=Smart Grid lab: accesso web in HTTPS con password (Caddy)
After=network-online.target
Wants=network-online.target

[Service]
User=smartgrid-web
Group=smartgrid-web
StateDirectory=smartgrid-web
StateDirectoryMode=0700
Environment=XDG_DATA_HOME=/var/lib/smartgrid-web XDG_CONFIG_HOME=/var/lib/smartgrid-web
ExecStart=/usr/local/bin/caddy run --config /etc/smartgrid-web/Caddyfile --adapter caddyfile
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable smartgrid-web >/dev/null 2>&1
systemctl restart smartgrid-web
sleep 2
systemctl is-active --quiet smartgrid-web || { journalctl -u smartgrid-web -n 15 --no-pager >&2; die "Caddy non parte (le porte 80 e 443 sono libere?)"; }
firewall 22,80,443

# ── Verifica ─────────────────────────────────────────────────────────────────
say "Attendo i certificati (di solito meno di un minuto)"
ok=0
for _ in $(seq 1 30); do
    ok=1
    for p in "${PORTE_LAB[@]}"; do
        # senza password deve rispondere 401: così si controllano insieme certificato e protezione
        [[ "$(curl -s -m 5 -o /dev/null -w '%{http_code}' "https://lab-$p.$DOMINIO/")" = 401 ]] || { ok=0; break; }
    done
    (( ok )) && break
    sleep 4
done
if (( ok )); then echo "  ✓ certificati attivi, pagine protette da password"
else
    echo "  ! non tutti i nomi rispondono ancora. Caddy riprova da solo; per vedere perché:"
    echo "    journalctl -u smartgrid-web -n 30 --no-pager"
fi
echo
echo "Indirizzo:  https://$DOMINIO"
echo "Utente:     $UTENTE"
if (( GENERATA )); then echo "Password:   $PW   (annotala: non viene salvata in chiaro)"; else echo "Password:   quella che hai scelto"; fi
echo
echo "Le pagine devono essere avviate con:  bash start-all.sh --host 127.0.0.1 --no-open"
echo "Il browser chiede utente e password una volta per ogni servizio (Home, dashboard, Grafana, Prometheus)."
