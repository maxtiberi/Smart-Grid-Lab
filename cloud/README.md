# Il laboratorio su un server cloud

**Italiano** · [English](README.en.md)

Tutto il laboratorio gira **sul server**, pagine web comprese. Sul tuo computer non serve scaricare il progetto: bastano il Terminale e il browser.

Le pagine non hanno una password propria e possono modificare i router, quindi non vanno esposte così come sono. Ci sono due modi sicuri per aprirle (passo 5): in HTTPS con password, oppure con un tunnel SSH.

Servono un'immagine Nokia SR-SIM (25.10.R1) e una licenza **tue**: nel repository non ci sono. **Non caricare mai su GitHub** `srsim.tar.xz` e `license.txt`: si copiano direttamente sul server.

Nei comandi, `IP` è l'indirizzo pubblico del server.

## 1. Crea il server

- **Sistema:** Ubuntu **24.04**. Lo script si ferma sulle altre versioni; su Hetzner, se hai scelto quella sbagliata, usa la scheda «Rebuild» del server (cancella il disco).
- **Macchina:** processore **x86_64**, 8 CPU e 32 GB di RAM. SR-SIM non si avvia su ARM. Con 16 GB, in un Codespace da 4 core, tre router su sette si sono spenti.
- **Chiave SSH:** seleziona la tua alla creazione del server. Aggiunta dopo nella console, non viene copiata sul server e al login ti viene chiesta la password.

## 2. Installa i programmi (sul server)

```bash
ssh root@IP          # questo dal tuo computer: da qui in poi il prompt inizia con root@
git clone -b pagina-servizi https://github.com/maxtiberi/Smart-Grid-Lab.git
cd Smart-Grid-Lab
bash cloud/installa-server.sh
```

Alla fine compare «Programmi pronti», con l'avviso che mancano immagine e licenza.

## 3. Copia immagine e licenza (sul tuo computer)

In un'altra finestra del Terminale, dalla cartella che contiene i due file:

```bash
scp srsim.tar.xz root@IP:Smart-Grid-Lab/
scp license.txt root@IP:Smart-Grid-Lab/SMART-GRID-DEMO/
```

## 4. Avvia il lab e le pagine (sul server)

`tmux` fa proseguire tutto anche se la connessione cade o chiudi il computer; per rientrare: `tmux attach`.

```bash
tmux
cd ~/Smart-Grid-Lab
docker load -i srsim.tar.xz    # l'immagine deve chiamarsi localhost/nokia/srsim:25.10.R1 (altrimenti: docker tag)
./lab.sh pce-services          # con PCE e servizi L2; oppure: ./lab.sh standard, ./lab.sh pce
bash start-all.sh --host 127.0.0.1 --no-open
```

`lab.sh` avvia solo il laboratorio, `start-all.sh` le pagine web: lascialo in esecuzione.

## 5. Apri le pagine

### A. Da qualsiasi browser, in HTTPS con password

Una volta sola, **sul server**, in un'altra finestra di `tmux` (Ctrl+B, poi C):

```bash
cd ~/Smart-Grid-Lab
bash cloud/accesso-web.sh                    # senza un dominio tuo: usa <IP>.sslip.io
bash cloud/accesso-web.sh lab.example.com    # in alternativa, con un dominio tuo
```

Lo script chiede una password (almeno 12 caratteri; con Invio ne crea una) e alla fine mostra l'indirizzo da aprire. Installa [Caddy](https://caddyserver.com), che ottiene e rinnova i certificati, e apre le porte 80 e 443; tutte le altre restano chiuse, tranne SSH.

- **Con un dominio tuo** servono prima due record DNS di tipo A verso l'IP del server: `lab.example.com` e `*.lab.example.com`.
- **Senza dominio** si usa [sslip.io](https://sslip.io), un servizio DNS gratuito di terzi. Va bene per le prove; se il certificato non arriva perché il servizio ha raggiunto i limiti di Let's Encrypt, usa un dominio tuo.
- Il browser chiede utente (`lab`) e password una volta per ogni servizio: Home, dashboard, Grafana, Prometheus.
- Chi ha la password può modificare i router: dalla a chi ti fidi. Per cambiarla rilancia lo script; per chiudere l'accesso: `bash cloud/accesso-web.sh --disattiva`.

### B. Solo per te, con un tunnel SSH

**Sul tuo computer:**

```bash
ssh -N -L 3000:localhost:3000 -L 3100:localhost:3100 -L 3001:localhost:3001 -L 9090:localhost:9090 root@IP
```

Il comando non mostra nulla: lascia aperta la finestra. Nel browser apri:

- <http://localhost:3100>: Home
- <http://localhost:3000>: dashboard, con `/pce.html` e `/services.html`

Qui `localhost` è l'ingresso del tunnel: rispondono le pagine del server. Se compare «Address already in use», è ancora acceso il lab sul computer o un altro tunnel.

La RTU fisica (Arduino UNO Q) non è collegabile al server: il suo ponte passa dal Mac. Sul server si usa la RTU virtuale.

## 6. Alla fine, elimina il server

Su Hetzner un server spento si paga ancora: per fermare i costi va **eliminato**, e con il server si perde tutto. Se hai modifiche da tenere, salvale sui router con `admin save` e copiale sul tuo computer:

```bash
ssh root@IP "cd Smart-Grid-Lab/SMART-GRID-DEMO && tar czf - clab-Smart-Grid/*/A/config/cf3/config.cfg" > config-router.tgz
scp -r root@IP:Smart-Grid-Lab/services services-server
```

Poi controlla che nel progetto non restino IP, volumi o snapshot a pagamento.

## Problemi comuni

| Messaggio | Che cosa fare |
|---|---|
| `Enter passphrase for key` | È la frase della tua chiave SSH, non una password del server |
| `root@IP's password:` | Il server non ha la tua chiave: ricrealo selezionandola |
| «Questo servizio non e' attivo sul server» | L'accesso web funziona, ma manca il lab o `start-all.sh` (passo 4) |
| Il certificato non arriva | Sul server: `journalctl -u smartgrid-web -n 30 --no-pager` |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | Normale se hai appena ricreato o reinstallato il server: `ssh-keygen -R IP` |

## Cosa fa `installa-server.sh`

Installa Docker, containerlab, Node.js, gnmic e gli altri programmi, con versioni fissate e controllo SHA-256 per quelli scaricati fuori da Ubuntu. Con il servizio `smartgrid-firewall` blocca le connessioni TCP in ingresso tranne SSH sulla porta 22 (e 80 e 443, se attivi `accesso-web.sh`): serve perché il lab pubblica Grafana, Prometheus, gnmic e il gNMI dei router su tutte le interfacce, e Docker scavalca `ufw`.
