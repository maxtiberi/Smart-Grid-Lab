# Sicurezza

**Italiano** · [English](#security)

## Segnalare un problema

Usa la [segnalazione privata di GitHub](https://github.com/maxtiberi/Smart-Grid-Lab/security/advisories/new) e non aprire una issue pubblica. Indica il file o la pagina interessata, i passi per riprodurre il problema e cosa potrebbe ottenere un attaccante.

Il progetto è mantenuto da una sola persona nel tempo libero: non ci sono tempi di risposta garantiti. Le correzioni si fanno solo sul branch `main`.

## Cosa è già noto

È un laboratorio dimostrativo, non un sistema da usare in produzione. Questi punti sono voluti e non serve segnalarli:

- Le credenziali di router e Grafana nel repository sono quelle del laboratorio. Non usarle altrove.
- Il server della dashboard e quello di Agentic IP Lab non hanno autenticazione e possono modificare i router.
- Il gNMI dei router è senza TLS e i protocolli SCADA e GOOSE simulati non sono cifrati.

Per questo il laboratorio non va esposto direttamente su Internet. Per usarlo su un server segui la [guida cloud](cloud/README.md).

Sono invece utili le segnalazioni su: esecuzione di comandi sul computer che ospita il lab, modo di aggirare il filtro di sola lettura del terminale dei router, chiavi o dati personali finiti nel repository, regole del firewall della guida cloud che non bloccano ciò che dichiarano.

---

# Security

## Reporting a problem

Use [GitHub private vulnerability reporting](https://github.com/maxtiberi/Smart-Grid-Lab/security/advisories/new) and do not open a public issue. Include the file or page affected, the steps to reproduce the problem and what an attacker could gain.

The project is maintained by one person in their spare time, so there are no guaranteed response times. Fixes are made on the `main` branch only.

## What is already known

This is a demonstration lab, not a production system. These points are intentional and do not need a report:

- The router and Grafana credentials in the repository are the lab's own. Do not use them elsewhere.
- The dashboard server and the Agentic IP Lab server have no authentication and can change the routers.
- Router gNMI runs without TLS, and the simulated SCADA and GOOSE protocols are not encrypted.

For this reason the lab must not be exposed directly to the Internet. To run it on a server, follow the [cloud guide](cloud/README.md).

Reports are welcome on: command execution on the computer hosting the lab, ways around the read-only filter of the router terminal, keys or personal data left in the repository, and cloud guide firewall rules that do not block what they claim to.
