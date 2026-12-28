#!/usr/bin/env bash
# Prepara un server cloud per il laboratorio: Ubuntu 24.04, x86_64, almeno 8 CPU e 32 GB di RAM consigliati.
# Uso, sul server, come root:   bash cloud/installa-server.sh
# Si può rilanciare: salta quello che c'è già. NON installa l'immagine SR-SIM né la licenza (sono di Nokia): vanno
# copiate a parte, vedi cloud/README.md.
set -euo pipefail

CLAB_VER=0.83.0
CLAB_SHA=679bce04e29f9f96784b6415d04675bb57ab52ffac3a63277f6157ee3635b998
GNMIC_VER=0.50.0
GNMIC_SHA=88634953f4ccb4d1abe1d7a9c1c1cae814a79ca6d76d8583f2800ad309e7d9b5
NODE_VER=22.24.0
NODE_SHA=d97f6cf3dcda8aac8401ffc168b0e6b6debb387a10816752e40e4bc88de33fa2

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
say() { printf '\n▶ %s\n' "$*"; }
die() { echo "✗ $*" >&2; exit 1; }

# ── Controlli ────────────────────────────────────────────────────────────────
[[ $EUID = 0 ]] || die "lancialo come root (sudo bash cloud/installa-server.sh)"
[[ "$(uname -m)" = x86_64 ]] || die "serve un server x86_64: SR-SIM non si avvia su ARM ($(uname -m))"
. /etc/os-release
[[ "${ID:-}" = ubuntu && "${VERSION_ID:-}" = 24.04 ]] || die "provato solo su Ubuntu 24.04 (qui: ${PRETTY_NAME:-sconosciuto})"
ram=$(awk '/MemTotal/ {printf "%d", $2 / 1048576 + 0.5}' /proc/meminfo)
echo "Server: $(nproc) CPU, ${ram} GB di RAM, $(df -h --output=avail / | tail -1 | tr -d ' ') liberi su disco"
(( ram >= 15 )) || die "servono almeno 16 GB di RAM (32 consigliati)"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
scarica() {   # scarica URL SHA256 FILE
    curl -fsSL --retry 3 -o "$TMP/$3" "$1"
    echo "$2  $TMP/$3" | sha256sum -c --quiet || die "il file scaricato non corrisponde: $1"
}

# ── Protezione: dall'esterno si entra solo in SSH ───────────────────────────
# Il lab pubblica su tutte le interfacce Grafana, Prometheus, gnmic e il gNMI dei router. Docker scavalca ufw, quindi il
# blocco sta nella tabella «raw», prima delle regole di Docker. Alle pagine si arriva con un tunnel SSH, oppure in HTTPS
# con password dopo cloud/accesso-web.sh, che apre anche le porte 80 e 443.
say "Blocco le connessioni in ingresso tranne SSH (e HTTPS, se è attivo l'accesso web)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq iptables iproute2 >/dev/null
cat >/usr/local/sbin/smartgrid-firewall <<'FW'
#!/bin/sh
# Installato da cloud/installa-server.sh del laboratorio Smart Grid.
# Porte TCP aperte dall'esterno: 22, più 80 e 443 se è attivo l'accesso web (cloud/accesso-web.sh).
PORTE=22
[ -r /etc/default/smartgrid-firewall ] && . /etc/default/smartgrid-firewall
IF=$(ip -4 route show default | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i + 1); exit}}')
[ -n "$IF" ] || { echo "interfaccia di rete non trovata" >&2; exit 1; }
for ipt in iptables ip6tables; do
    # la catena si sostituisce in un colpo solo: nessun istante senza protezione
    printf '*raw\n:SMARTGRID - [0:0]\n-A SMARTGRID -i %s -p tcp --syn -m multiport ! --dports %s -j DROP\nCOMMIT\n' "$IF" "$PORTE" |
        $ipt-restore -w --noflush || exit 1
    $ipt -w -t raw -C PREROUTING -j SMARTGRID 2>/dev/null || $ipt -w -t raw -A PREROUTING -j SMARTGRID || exit 1
    # regola delle versioni precedenti di questo script
    $ipt -w -t raw -D PREROUTING -i "$IF" -p tcp --syn ! --dport 22 -j DROP 2>/dev/null || true
done
FW
chmod 755 /usr/local/sbin/smartgrid-firewall
if [[ -d /run/systemd/system ]]; then
    cat >/etc/systemd/system/smartgrid-firewall.service <<'UNIT'
[Unit]
Description=Smart Grid lab: blocco delle porte dall'esterno
After=network-online.target
Wants=network-online.target
Before=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/smartgrid-firewall

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    systemctl enable smartgrid-firewall >/dev/null 2>&1
    systemctl restart smartgrid-firewall
else
    /usr/local/sbin/smartgrid-firewall
fi

# ── Programmi ────────────────────────────────────────────────────────────────
say "Installo i pacchetti di Ubuntu"
apt-get install -y -qq sudo ca-certificates curl git make xz-utils tmux openssh-client sshpass python3 python3-yaml >/dev/null
command -v docker >/dev/null || apt-get install -y -qq docker.io >/dev/null
if [[ -d /run/systemd/system ]]; then systemctl enable --now docker >/dev/null 2>&1; fi

if ! command -v clab >/dev/null; then
    say "Installo containerlab $CLAB_VER"
    scarica "https://github.com/srl-labs/containerlab/releases/download/v$CLAB_VER/containerlab_${CLAB_VER}_linux_amd64.deb" "$CLAB_SHA" clab.deb
    dpkg -i "$TMP/clab.deb" >/dev/null
fi
if ! command -v gnmic >/dev/null; then
    say "Installo gnmic $GNMIC_VER"
    scarica "https://github.com/openconfig/gnmic/releases/download/v$GNMIC_VER/gnmic_${GNMIC_VER}_Linux_x86_64.deb" "$GNMIC_SHA" gnmic.deb
    dpkg -i "$TMP/gnmic.deb" >/dev/null
fi
if ! node -e 'process.exit(parseInt(process.versions.node, 10) >= 20 ? 0 : 1)' 2>/dev/null; then
    say "Installo Node.js $NODE_VER"
    scarica "https://nodejs.org/dist/v$NODE_VER/node-v$NODE_VER-linux-x64.tar.xz" "$NODE_SHA" node.tar.xz
    tar -xJf "$TMP/node.tar.xz" -C /usr/local --strip-components=1 --no-same-owner --exclude='*.md' --exclude=LICENSE
fi
say "Installo le dipendenze dell'Agentic IP Lab"
( cd "$ROOT/agentic-ip-lab" && npm ci --no-audit --no-fund --silent ) || echo "! non installate: servono solo per usare Claude"

# ── Verifica ─────────────────────────────────────────────────────────────────
say "Verifica"
for c in docker clab gnmic node sshpass git tmux; do command -v "$c" >/dev/null || die "manca $c"; done
python3 -c 'import yaml' || die "manca PyYAML"
docker info >/dev/null 2>&1 || die "Docker non risponde"
echo "  docker $(docker version -f '{{.Server.Version}}'), containerlab $(clab version | awk '$1 == "version:" {print $2}'), node $(node --version), gnmic $GNMIC_VER"
manca=0
docker image inspect localhost/nokia/srsim:25.10.R1 >/dev/null 2>&1 || { echo "  ! manca l'immagine SR-SIM:  docker load -i srsim.tar.xz"; manca=1; }
[[ -s "$ROOT/SMART-GRID-DEMO/license.txt" ]] || { echo "  ! manca la licenza: SMART-GRID-DEMO/license.txt"; manca=1; }
echo
if (( manca )); then echo "Programmi pronti. Copia i file mancanti (cloud/README.md), poi: ./lab.sh standard"
else echo "Tutto pronto: ./lab.sh standard"; fi
