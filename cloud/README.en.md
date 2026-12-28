# Running the lab on a cloud server

[Italiano](README.md) · **English**

The whole lab runs **on the server**, web pages included. You don't need to download the project to your computer: a terminal and a browser are enough.

The pages have no password of their own and can change the router configuration, so don't expose them as they are. There are two safe ways to open them (step 5): over HTTPS with a password, or through an SSH tunnel.

You need **your own** Nokia SR-SIM image (25.10.R1) and licence: they are not in the repository. **Never upload** `srsim.tar.xz` or `license.txt` to GitHub; copy them straight to the server.

In the commands, `IP` is the server's public address. The scripts print their messages in Italian; the ones you need are quoted here.

## 1. Create the server

- **System:** Ubuntu **24.04**. The script stops on any other version; on Hetzner, if you picked the wrong one, use the server's "Rebuild" tab (it erases the disk).
- **Machine:** **x86_64** processor, 8 CPUs and 32 GB of RAM. SR-SIM does not boot on ARM. With 16 GB, in a 4-core Codespace, three of the seven routers shut down.
- **SSH key:** select yours when you create the server. A key added to the console later is not copied to the server, and you will be asked for a password at login.

## 2. Install the software (on the server)

```bash
ssh root@IP          # run this one on your computer: from here on the prompt starts with root@
git clone -b pagina-servizi https://github.com/maxtiberi/Smart-Grid-Lab.git
cd Smart-Grid-Lab
bash cloud/installa-server.sh
```

It ends with "Programmi pronti" (software ready) and a warning that the image and the licence are missing.

## 3. Copy the image and the licence (on your computer)

In another terminal window, from the folder that holds the two files:

```bash
scp srsim.tar.xz root@IP:Smart-Grid-Lab/
scp license.txt root@IP:Smart-Grid-Lab/SMART-GRID-DEMO/
```

## 4. Start the lab and the pages (on the server)

`tmux` keeps everything running if the connection drops or you close your computer; to get back in: `tmux attach`.

```bash
tmux
cd ~/Smart-Grid-Lab
docker load -i srsim.tar.xz    # the image must be named localhost/nokia/srsim:25.10.R1 (if not, use docker tag)
./lab.sh pce-services          # with PCE and L2 services; or: ./lab.sh standard, ./lab.sh pce
bash start-all.sh --host 127.0.0.1 --no-open
```

`lab.sh` starts only the lab, `start-all.sh` starts the web pages: leave it running.

## 5. Open the pages

### A. From any browser, over HTTPS with a password

Once only, **on the server**, in another `tmux` window (Ctrl+B, then C):

```bash
cd ~/Smart-Grid-Lab
bash cloud/accesso-web.sh                    # without a domain of your own: uses <IP>.sslip.io
bash cloud/accesso-web.sh lab.example.com    # or, with your own domain
```

The script asks for a password (at least 12 characters; press Enter to have one generated) and ends by showing the address to open. It installs [Caddy](https://caddyserver.com), which obtains and renews the certificates, and opens ports 80 and 443; all other TCP ports stay closed, except SSH.

- **With your own domain** you first need two DNS A records pointing to the server's IP: `lab.example.com` and `*.lab.example.com`.
- **Without a domain** it uses [sslip.io](https://sslip.io), a free third-party DNS service. It is fine for trials; if the certificate does not arrive because the service has hit Let's Encrypt's limits, use your own domain.
- The browser asks for the user (`lab`) and password once per service: Home, dashboard, Grafana, Prometheus.
- Anyone with the password can change the routers: share it only with people you trust. To change it, run the script again; to close web access: `bash cloud/accesso-web.sh --disattiva`.

### B. Just for you, through an SSH tunnel

**On your computer:**

```bash
ssh -N -L 3000:localhost:3000 -L 3100:localhost:3100 -L 3001:localhost:3001 -L 9090:localhost:9090 root@IP
```

The command prints nothing: leave the window open. In the browser, open:

- <http://localhost:3100>: Home
- <http://localhost:3000>: dashboard, with `/pce.html` and `/services.html`

Here `localhost` is the entrance to the tunnel: the pages come from the server. If you see "Address already in use", the lab or another tunnel is still running on your computer.

The physical RTU (Arduino UNO Q) cannot be connected to the server, because its bridge runs on the Mac. The server uses the virtual RTU.

## 6. When you're done, delete the server

Hetzner charges for a server even when it is powered off: to stop the costs you must **delete** it, and everything on it is lost. If you have changes to keep, save them on the routers with `admin save` and copy them to your computer:

```bash
ssh root@IP "cd Smart-Grid-Lab/SMART-GRID-DEMO && tar czf - clab-Smart-Grid/*/A/config/cf3/config.cfg" > config-router.tgz
scp -r root@IP:Smart-Grid-Lab/services services-server
```

Then check that no paid IPs, volumes or snapshots are left in the project.

## Common problems

| Message | What to do |
|---|---|
| `Enter passphrase for key` | This is your SSH key's passphrase, not a server password |
| `root@IP's password:` | The server doesn't have your key: create it again and select the key |
| "Questo servizio non e' attivo sul server" | Web access works, but the lab or `start-all.sh` is not running (step 4) |
| The certificate doesn't arrive | On the server: `journalctl -u smartgrid-web -n 30 --no-pager` |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | Expected if you have just recreated or rebuilt the server: `ssh-keygen -R IP` |

## What `installa-server.sh` does

It installs Docker, containerlab, Node.js, gnmic and the other tools, with pinned versions and SHA-256 checks for those downloaded from outside Ubuntu. Its `smartgrid-firewall` service blocks incoming TCP connections except SSH on port 22 (plus 80 and 443 if you enable `accesso-web.sh`). This is needed because the lab publishes Grafana, Prometheus, gnmic and the routers' gNMI on every interface, and Docker bypasses `ufw`.
