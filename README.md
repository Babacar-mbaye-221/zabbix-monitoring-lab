# Zabbix Monitoring Lab

**English** | [Français](README.fr.md)

A home lab where a **Zabbix 7.0 LTS** server monitors a Linux server and a Windows Server, with a dashboard and **Telegram alerts** (problem and recovery messages).

It builds on my two previous labs:

- [windows-server-active-directory-lab](https://github.com/Babacar-mbaye-221/windows-server-active-directory-lab): Windows Server 2022, AD, DNS, DHCP, GPO
- [linux-server-bash-lab](https://github.com/Babacar-mbaye-221/linux-server-bash-lab): Ubuntu Server, SSH keys, UFW, Nginx, Samba, Bash and cron

## Objectives

- Install and configure a Zabbix server (MariaDB + Nginx + PHP-FPM) on Ubuntu Server.
- Monitor a Linux server and a Windows Server with Zabbix Agent 2.
- Build a dashboard (CPU, memory, service status, current problems).
- Detect a service failure (Nginx) and a host failure, and send alerts to Telegram.
- Document the incidents met during the lab and how they were solved.

## Architecture

```mermaid
flowchart LR
  Z["srv-zbx01<br/>Zabbix 7.0.32<br/>ens33 192.168.5.10<br/>ens32 192.168.10.20"]
  L["srvlinux01<br/>192.168.5.11<br/>Agent 2"]
  W["SRV-DC01 (Windows Server 2022)<br/>192.168.10.10<br/>Agent 2"]
  T["Telegram Bot API"]
  Z -->|"10050/tcp (VMware NAT)"| L
  Z -->|"10050/tcp (VMnet2)"| W
  Z -->|"HTTPS"| T
```

The Zabbix server has two network cards: one on the VMware NAT network (Linux server, Internet access) and one on VMnet2 (Windows domain network).

## Environment

| Item | Value |
|---|---|
| Host machine | Laptop, 8 GB RAM, Windows 10, VMware Workstation |
| Constraint | Maximum **2 VMs running at the same time** |
| Zabbix server VM | Ubuntu Server 26.04.1 LTS, 1 vCPU, 2 GB RAM (temporarily 1 GB during tests), 20 GB disk |
| Zabbix version | 7.0.32 LTS (server, frontend, agents) |
| Database / web | MariaDB, Nginx, PHP 8.5-FPM |
| Monitored hosts | `srvlinux01` (Ubuntu, Nginx) and `SRV-DC01` (Windows Server 2022) |

Because of the 2-VM limit, the lab runs in two phases:

- **Phase A:** `srv-zbx01` + `srvlinux01`
- **Phase B:** `srv-zbx01` + `SRV-DC01` (the Linux VM is powered off)

## Hosts in Zabbix

| Host name | IP | Template | Host group |
|---|---|---|---|
| Zabbix server | 127.0.0.1 | Zabbix server health (default) | Zabbix servers |
| srvlinux01 | 192.168.5.11 | Linux by Zabbix agent | Linux servers |
| SRV-DC01 | 192.168.10.10 | Windows by Zabbix agent | Windows servers |

The host name in Zabbix must be **identical** to the `Hostname=` value in the agent configuration.

## Build summary

### 1. Base VM and static IP

Static IP in the DHCP-free part of the VMware NAT range (below `.128`). See [`config/netplan-60-vmnet2.yaml`](config/netplan-60-vmnet2.yaml) for the second card.

```bash
sudo netplan try        # automatic rollback after 120 s if the network breaks
sudo chmod 600 /etc/netplan/*.yaml
```

The LVM volume only used half of the disk after installation, so I extended it:

```bash
sudo lvextend -r -l +100%FREE /dev/ubuntu-vg/ubuntu-lv
df -h /
```

### 2. Zabbix server

```bash
. /etc/os-release
wget "https://repo.zabbix.com/zabbix/7.0/ubuntu/pool/main/z/zabbix-release/zabbix-release_latest_7.0+ubuntu${VERSION_ID}_all.deb"
sudo dpkg -i zabbix-release_latest_7.0+ubuntu${VERSION_ID}_all.deb
sudo apt update
sudo apt install -y mariadb-server zabbix-server-mysql zabbix-frontend-php \
  zabbix-nginx-conf zabbix-sql-scripts zabbix-agent2
```

Database (replace the password, never commit it):

```bash
sudo mariadb <<'EOF'
CREATE DATABASE zabbix CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;
CREATE USER 'zabbix'@'localhost' IDENTIFIED BY '<DB_PASSWORD>';
GRANT ALL PRIVILEGES ON zabbix.* TO 'zabbix'@'localhost';
SET GLOBAL log_bin_trust_function_creators = 1;
EOF
zcat /usr/share/zabbix-sql-scripts/mysql/server.sql.gz | mysql --default-character-set=utf8mb4 -uzabbix -p zabbix
sudo mariadb -e "SET GLOBAL log_bin_trust_function_creators = 0;"
```

Then set `DBPassword=` in `/etc/zabbix/zabbix_server.conf`, set `listen 80;` and `server_name _;` in `/etc/zabbix/nginx.conf`, remove the default Nginx site, and enable everything at boot:

```bash
sudo nginx -t
sudo systemctl enable --now zabbix-server zabbix-agent2 nginx php8.5-fpm mariadb
```

The web installer is then reached at `http://192.168.5.10`. The default `Admin` password must be changed immediately.

### 3. Linux agent

```bash
sudo apt install -y zabbix-agent2   # same 7.0 repository
sudo sed -i 's/^Server=.*/Server=192.168.5.10/; s/^ServerActive=.*/ServerActive=192.168.5.10/; s/^Hostname=.*/Hostname=srvlinux01/' /etc/zabbix/zabbix_agent2.conf
sudo systemctl enable --now zabbix-agent2
sudo ufw allow from 192.168.5.10 to any port 10050 proto tcp comment 'Zabbix server'
```

From the Zabbix server, before adding the host:

```bash
zabbix_get -s 192.168.5.11 -p 10050 -k agent.ping       # 1
zabbix_get -s 192.168.5.11 -p 10050 -k agent.hostname   # srvlinux01
```

### 4. Nginx check and trigger

The Linux template does not watch Nginx, so I added:

- Item: `net.tcp.service[http,,80]` (Zabbix agent, every 30 s)
- Trigger: `Nginx is down on {HOST.NAME}`, severity **High**

```
max(/srvlinux01/net.tcp.service[http,,80],#3)=0
```

The trigger fires after 3 failed checks in a row, which avoids false alarms.

### 5. Dashboard

Dashboard `Supervision srvlinux01`: CPU graph, memory gauge, Nginx status (item value), a Problems widget with no host filter, and a CPU graph for `SRV-DC01`.

### 6. Telegram alerts

1. Create a bot with @BotFather and get your chat ID with `getUpdates`.
2. In **Alerts > Media types > Telegram**, fill `api_token`. Keep `alert_subject={ALERT.SUBJECT}` and `alert_message={ALERT.MESSAGE}`.
3. In **Users > Admin > Media**, add a Telegram media with the chat ID.
4. Create one action per host group (`Linux servers`, `Windows servers`) with the condition *severity is greater than or equals Average*.
5. Fill both **Operations** and **Recovery operations**, otherwise no "resolved" message is sent.

### 7. Windows agent

The Windows VM has no Internet access, so the MSI is downloaded on the host PC and copied into the VM. See [`config/install-agent2-windows.ps1`](config/install-agent2-windows.ps1). The installer firewall rule is skipped (`SKIP=fw`) and replaced by a rule that only accepts the Zabbix server (`192.168.10.20`).

## Validation tests

| Test | Action | Result |
|---|---|---|
| Linux agent reachable | `zabbix_get ... agent.ping` | `1` |
| Windows agent reachable | `zabbix_get -s 192.168.10.10 ... agent.hostname` | `SRV-DC01` |
| Service failure | `sudo systemctl stop nginx` on `srvlinux01` | Problem *Nginx is down* (High), Telegram alert |
| Service recovery | `sudo systemctl start nginx` | Problem resolved, Telegram "Resolved" message |
| Windows agent failure | `Stop-Service "Zabbix Agent 2"` on `SRV-DC01` | *Zabbix agent is not available (for 3m)*, Telegram alert |
| Windows agent recovery | `Start-Service "Zabbix Agent 2"` | Problem resolved, Telegram message |
| Host powered off | `srvlinux01` shut down | *Zabbix agent is not available*, host marked red |

## Screenshots

### Zabbix server

![VM resources](docs/captures/01-vmware-srv-zbx01-ressources.png)
*VM `srv-zbx01` in VMware.*

![Static IP](docs/captures/02-srv-zbx01-ip-statique-ping.png)
*Static IP and connectivity checks.*

![Zabbix repository](docs/captures/03-depot-zabbix-7-0-apt-policy.png)
*Zabbix 7.0 repository and package version.*

![Database](docs/captures/04-base-zabbix-203-tables.png)
*Schema imported: 203 tables.*

![Services](docs/captures/05-services-actifs-ports.png)
*Services active and ports 80, 10051 and 10050 listening.*

![Disk extension](docs/captures/06-disque-etendu-lvextend.png)
*LVM volume extended.*

![Web installer](docs/captures/10-install-web-congratulations.png)
*Web installation completed.*

![First host](docs/captures/11-hosts-zabbix-server-zbx-vert.png)
*The Zabbix server monitors itself.*

### Linux server

![Linux IP](docs/captures/20-srvlinux01-ip-statique-ping.png)
*Static IP `192.168.5.11` and ping to the Zabbix server.*

![Agent config](docs/captures/21-agent2-config-service-actif.png)
*Agent 2 configuration and service state.*

![UFW rule](docs/captures/22-ufw-regle-10050.png)
*Firewall rule: port 10050 only from the Zabbix server.*

![zabbix_get Linux](docs/captures/23-zabbix-get-srvlinux01.png)
*Agent check from the server.*

![Linux host green](docs/captures/24-hosts-srvlinux01-zbx-vert.png)
*Linux host available.*

![Latest data](docs/captures/25-latest-data-srvlinux01.png)
*Collected metrics (CPU, memory, network).*

![Nginx problem](docs/captures/26-nginx-probleme-resolu.png)
*Nginx problem and its resolution.*

### Dashboard and alerts

![Dashboard normal](docs/captures/30-dashboard-normal.png)
*Dashboard in a normal state.*

![Dashboard Nginx down](docs/captures/31-dashboard-nginx-panne.png)
*Dashboard during an Nginx failure.*

![Dashboard two servers](docs/captures/32-dashboard-deux-serveurs.png)
*Linux and Windows on the same dashboard.*

![Telegram Nginx](docs/captures/33-telegram-alerte-nginx.png)
*Telegram messages for the Nginx failure and recovery.*

![Action log](docs/captures/34-action-log-sent.png)
*Action log: messages sent.*

### Windows Server

![VMnet2 network](docs/captures/40-srv-zbx01-reseau-vmnet2.png)
*Second network card on VMnet2.*

![Windows agent installed](docs/captures/41-windows-agent2-installe.png)
*Agent 2 installed on Windows Server.*

![Windows service and firewall](docs/captures/42-windows-service-pare-feu.png)
*Service running, port 10050 listening, firewall rule limited to the Zabbix server.*

![zabbix_get Windows](docs/captures/43-zabbix-get-srv-dc01.png)
*Agent check from the server.*

![Windows host form](docs/captures/44-formulaire-hote-srv-dc01.png)
*Host creation form.*

![Windows host green](docs/captures/45-hosts-srv-dc01-zbx-vert.png)
*Windows host available.*

![Telegram Windows](docs/captures/46-telegram-alerte-windows.png)
*Telegram messages for the Windows agent failure.*

### Troubleshooting evidence

![Slow boot](docs/captures/90-demarrage-lent-systemd-analyze.png)
*Boot time measured with `systemd-analyze`.*

![Kernel lockup](docs/captures/91-noyau-soft-lockup-rcu.png)
*Kernel soft lockup and RCU stall messages.*

![apt lock](docs/captures/92-verrou-apt-unattended-upgrades.png)
*apt lock held by `unattended-upgrades`.*

![Nginx error](docs/captures/93a-erreur-nginx-server-name.png)
*Reproduction of the `server_name_` error (a missing space).*

![Nginx fix](docs/captures/93b-correction-nginx-server-name.png)
*After the fix: `nginx -t` successful.*

![Host powered off](docs/captures/94-detection-vm-eteinte.png)
*A powered-off VM is detected as unavailable.*

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `sudo install -y ...` fails with "unexpected argument '-y'" | `apt` missing from the command | Use `sudo apt install -y ...` |
| Database password refused | I ran the `CREATE USER` block with the placeholder password | `ALTER USER 'zabbix'@'localhost' IDENTIFIED BY '...'` and update `zabbix_server.conf` |
| `nginx -t`: `unknown directive "server_name_"` | Missing space between `server_name` and `_` | Fix the line, re-run `nginx -t` before restarting |
| `Waiting for cache lock` during `apt install` | `unattended-upgrades` (and `needrestart`) holding the apt lock | Check `/var/log/dpkg.log` and the process list; stop the service, then `dpkg --configure -a` and `apt -f install`; never delete the lock files |
| Web UI password change refused | Zabbix rejects passwords containing the user name, surname or login | Use a password without `admin` or `zabbix` |
| Services in `timeout` after boot, `systemctl is-system-running` = `degraded` | VM frozen for about 5 minutes during boot (kernel `soft lockup` and RCU stall messages) | Restart the failed units (`scripts/post-boot.sh`); see Known limitations |
| Shutdown stuck on `zabbix-server.service/stop` | Same freeze pattern during shutdown | Wait, then use the VMware *Reset* only as a last resort |
| VM clock 27 minutes late after a restart | VM frozen, NTP service had failed | Start `chrony`, check `timedatectl` and `chronyc tracking` |
| Telegram test fails with `Not Found` | Invalid token | Verify the token with `getMe` using a masked input, never paste it in a screenshot |
| Media type **Test** button fails: `Incorrect "event_source" parameter` | The test form sends unresolved macros | Test with a real alert instead |
| Telegram shows `{ALERTE.MESSAGE}` | Macro written in French; Zabbix expects `{ALERT.MESSAGE}` | Fix the macro name |
| No "resolved" message | **Recovery operations** left empty | Add a *Send message* recovery operation |
| Two identical "resolved" messages | Recovery operation filled twice | Keep a single recovery operation |
| Dashboard still shows Nginx = 1 on a powered-off VM | Widgets display the last received value | Read them together with the Problems widget and enable the time display |

## Known limitations

- **Slow boot:** both VMs take about 4 to 5 minutes to reach the login prompt. Several services time out during this freeze. The same behaviour appeared on two different VMs and improved after closing host programs and lowering VM resources, which points at the 8 GB host rather than the guests. I did not prove the root cause.
- **No HTTPS:** the web interface is served over plain HTTP, acceptable for an isolated lab only.
- **No encryption between server and agents:** no PSK or certificates are configured.
- **Single server:** no high availability, no database backup configured.
- **Alerts:** Telegram only. Email alerts were not configured.
- **Hostname:** the Linux VM is named `srvlinux01` (no hyphen), unlike the repository name of the previous lab.

## Security notes

- The Telegram **bot token**, the database password and the chat ID are **not** in this repository.
- Bot token exposure: if a token appears in a screenshot or log, revoke it with `/revoke` in @BotFather and update `api_token` in Zabbix.
- Firewall rules only allow the Zabbix server to reach port 10050.

## Repository layout

```
zabbix-monitoring-lab/
├── README.md
├── README.fr.md
├── config/
│   ├── netplan-60-vmnet2.yaml
│   ├── zabbix_agent2-linux.conf.example
│   └── install-agent2-windows.ps1
├── scripts/
│   ├── post-boot.sh
│   └── check-captures.sh
└── docs/
    └── captures/
```

## Skills demonstrated

Zabbix server and agent deployment, host templates, items and triggers, dashboards, alert routing with Telegram, Linux networking with netplan and UFW, Windows firewall rules, Linux service management with systemd, incident diagnosis with `journalctl`, `dpkg.log` and `systemd-analyze`.

## Next steps

HTTPS with a reverse proxy, PSK encryption for agents, email alerts, a template for Nginx, Windows service monitoring (AD, DNS, DHCP), and database backups.

## Author

Babacar Mbaye, junior network and systems technician (Dakar, Senegal), CCNA candidate.
