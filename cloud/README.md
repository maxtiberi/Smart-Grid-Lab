# Il laboratorio su un server cloud

Serve un server **x86_64** con Ubuntu 24.04, 8 CPU e 32 GB di RAM (SR-SIM non si avvia su ARM). Le pagine si aprono dal tuo computer con un tunnel SSH: il lab non ha password robuste e non va esposto su Internet.

**Non caricare mai su GitHub** `srsim.tar.xz` e `license.txt`: sono di Nokia e il repository è pubblico. Si copiano direttamente sul server.

`IP` è l'indirizzo del server. I comandi «sul computer» si lanciano dalla cartella del progetto.

1. Sul server (`ssh root@IP`):
   ```bash
   git clone -b pagina-servizi https://github.com/maxtiberi/Smart-Grid-Lab.git
   cd Smart-Grid-Lab
   bash cloud/installa-server.sh
   ```
2. Sul computer, copia immagine e licenza:
   ```bash
   scp srsim.tar.xz root@IP:Smart-Grid-Lab/
   scp SMART-GRID-DEMO/license.txt root@IP:Smart-Grid-Lab/SMART-GRID-DEMO/
   ```
3. Sul server, avvia il lab. `tmux` lo fa proseguire se la connessione cade (per rientrare: `tmux attach`):
   ```bash
   tmux
   docker load -i srsim.tar.xz
   ./lab.sh standard        # oppure: ./lab.sh pce
   ```
4. Sul computer, apri il tunnel e avvia le pagine, lasciando aperta la finestra:
   ```bash
   ssh -t -L 3000:localhost:3000 -L 3100:localhost:3100 -L 3001:localhost:3001 -L 9090:localhost:9090 root@IP \
       "cd Smart-Grid-Lab && bash start-all.sh --host 127.0.0.1 --no-open"
   ```
   Poi apri <http://localhost:3100> (Home) o <http://localhost:3000> (dashboard). Le porte devono essere libere: ferma prima il lab sul computer.

La RTU fisica (Arduino UNO Q) non è collegabile al server: il suo ponte passa dal Mac.

## Cosa fa `installa-server.sh`

Installa Docker, containerlab, Node.js, gnmic e gli altri programmi, con versioni fissate e controllo SHA-256 per quelli scaricati fuori da Ubuntu. Con il servizio `smartgrid-firewall` blocca le connessioni TCP in ingresso tranne SSH sulla porta 22: serve perché il lab pubblica Grafana, Prometheus, gnmic e il gNMI dei router su tutte le interfacce, e Docker scavalca `ufw`.

## Alla fine

Su Hetzner un server spento si paga ancora: per fermare i costi va **eliminato**. Prima salva le configurazioni dei router che vuoi tenere, perché con il server si perde tutto.
