# Zabbix Monitoring Lab (supervision avec Zabbix)

[English](README.md) | **Français**

Un laboratoire où un serveur **Zabbix 7.0 LTS** supervise un serveur Linux et un Windows Server, avec un dashboard et des **alertes Telegram** (messages de problème et de résolution).

Ce projet prolonge mes deux labs précédents :

- [windows-server-active-directory-lab](https://github.com/Babacar-mbaye-221/windows-server-active-directory-lab) : Windows Server 2022, AD, DNS, DHCP, GPO
- [linux-server-bash-lab](https://github.com/Babacar-mbaye-221/linux-server-bash-lab) : Ubuntu Server, clés SSH, UFW, Nginx, Samba, Bash et cron

## Objectifs

- Installer et configurer un serveur Zabbix (MariaDB + Nginx + PHP-FPM) sur Ubuntu Server.
- Superviser un serveur Linux et un Windows Server avec l'agent Zabbix 2.
- Construire un dashboard (CPU, mémoire, état du service, problèmes en cours).
- Détecter la panne d'un service (Nginx) et celle d'une machine, et envoyer des alertes Telegram.
- Documenter les incidents rencontrés et leur résolution.

## Architecture

```mermaid
flowchart LR
  Z["srv-zbx01<br/>Zabbix 7.0.32<br/>ens33 192.168.5.10<br/>ens32 192.168.10.20"]
  L["srvlinux01<br/>192.168.5.11<br/>Agent 2"]
  W["SRV-DC01 (Windows Server 2022)<br/>192.168.10.10<br/>Agent 2"]
  T["API Telegram"]
  Z -->|"10050/tcp (NAT VMware)"| L
  Z -->|"10050/tcp (VMnet2)"| W
  Z -->|"HTTPS"| T
```

Le serveur Zabbix a deux cartes réseau : l'une sur le réseau NAT de VMware (serveur Linux, accès Internet), l'autre sur VMnet2 (réseau du domaine Windows).

## Environnement

| Élément | Valeur |
|---|---|
| Machine hôte | PC portable, 8 Go de RAM, Windows 10, VMware Workstation |
| Contrainte | **2 VM maximum** allumées en même temps |
| VM du serveur Zabbix | Ubuntu Server 26.04.1 LTS, 1 vCPU, 2 Go de RAM (1 Go temporairement pendant les tests), disque de 20 Go |
| Version de Zabbix | 7.0.32 LTS (serveur, interface, agents) |
| Base de données / web | MariaDB, Nginx, PHP 8.5-FPM |
| Hôtes supervisés | `srvlinux01` (Ubuntu, Nginx) et `SRV-DC01` (Windows Server 2022) |

À cause de la limite de 2 VM, le lab se déroule en deux phases :

- **Phase A :** `srv-zbx01` + `srvlinux01`
- **Phase B :** `srv-zbx01` + `SRV-DC01` (la VM Linux est éteinte)

## Hôtes dans Zabbix

| Nom de l'hôte | IP | Template | Groupe |
|---|---|---|---|
| Zabbix server | 127.0.0.1 | Zabbix server health (par défaut) | Zabbix servers |
| srvlinux01 | 192.168.5.11 | Linux by Zabbix agent | Linux servers |
| SRV-DC01 | 192.168.10.10 | Windows by Zabbix agent | Windows servers |

Le nom de l'hôte dans Zabbix doit être **identique** à la valeur `Hostname=` de la configuration de l'agent.

## Résumé de la réalisation

### 1. VM de base et IP statique

IP statique dans la partie du réseau NAT VMware que le DHCP n'attribue pas (en dessous de `.128`). Voir [`config/netplan-60-vmnet2.yaml`](config/netplan-60-vmnet2.yaml) pour la seconde carte.

```bash
sudo netplan try        # retour automatique après 120 s si le réseau tombe
sudo chmod 600 /etc/netplan/*.yaml
```

Le volume LVM n'utilisait que la moitié du disque après l'installation, je l'ai donc étendu :

```bash
sudo lvextend -r -l +100%FREE /dev/ubuntu-vg/ubuntu-lv
df -h /
```

### 2. Serveur Zabbix

```bash
. /etc/os-release
wget "https://repo.zabbix.com/zabbix/7.0/ubuntu/pool/main/z/zabbix-release/zabbix-release_latest_7.0+ubuntu${VERSION_ID}_all.deb"
sudo dpkg -i zabbix-release_latest_7.0+ubuntu${VERSION_ID}_all.deb
sudo apt update
sudo apt install -y mariadb-server zabbix-server-mysql zabbix-frontend-php \
  zabbix-nginx-conf zabbix-sql-scripts zabbix-agent2
```

Base de données (remplacer le mot de passe, ne jamais le publier) :

```bash
sudo mariadb <<'EOF'
CREATE DATABASE zabbix CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;
CREATE USER 'zabbix'@'localhost' IDENTIFIED BY '<MOT_DE_PASSE_BASE>';
GRANT ALL PRIVILEGES ON zabbix.* TO 'zabbix'@'localhost';
SET GLOBAL log_bin_trust_function_creators = 1;
EOF
zcat /usr/share/zabbix-sql-scripts/mysql/server.sql.gz | mysql --default-character-set=utf8mb4 -uzabbix -p zabbix
sudo mariadb -e "SET GLOBAL log_bin_trust_function_creators = 0;"
```

Ensuite : renseigner `DBPassword=` dans `/etc/zabbix/zabbix_server.conf`, mettre `listen 80;` et `server_name _;` dans `/etc/zabbix/nginx.conf`, supprimer le site Nginx par défaut, puis activer les services au démarrage :

```bash
sudo nginx -t
sudo systemctl enable --now zabbix-server zabbix-agent2 nginx php8.5-fpm mariadb
```

L'assistant web est ensuite accessible sur `http://192.168.5.10`. Le mot de passe par défaut du compte `Admin` doit être changé tout de suite.

### 3. Agent Linux

```bash
sudo apt install -y zabbix-agent2   # même dépôt 7.0
sudo sed -i 's/^Server=.*/Server=192.168.5.10/; s/^ServerActive=.*/ServerActive=192.168.5.10/; s/^Hostname=.*/Hostname=srvlinux01/' /etc/zabbix/zabbix_agent2.conf
sudo systemctl enable --now zabbix-agent2
sudo ufw allow from 192.168.5.10 to any port 10050 proto tcp comment 'Zabbix server'
```

Depuis le serveur Zabbix, avant d'ajouter l'hôte :

```bash
zabbix_get -s 192.168.5.11 -p 10050 -k agent.ping       # 1
zabbix_get -s 192.168.5.11 -p 10050 -k agent.hostname   # srvlinux01
```

### 4. Contrôle de Nginx et trigger

Le template Linux ne surveille pas Nginx, j'ai donc ajouté :

- Un élément : `net.tcp.service[http,,80]` (agent Zabbix, toutes les 30 s)
- Un trigger : `Nginx is down on {HOST.NAME}`, sévérité **High**

```
max(/srvlinux01/net.tcp.service[http,,80],#3)=0
```

Le trigger se déclenche après 3 vérifications ratées de suite, ce qui évite les fausses alertes.

### 5. Dashboard

Dashboard `Supervision srvlinux01` : graphique CPU, jauge de mémoire, état de Nginx, widget de problèmes sans filtre d'hôte, et graphique CPU de `SRV-DC01`.

### 6. Alertes Telegram

1. Créer un bot avec @BotFather et récupérer le chat ID avec `getUpdates`.
2. Dans **Alerts > Media types > Telegram**, renseigner `api_token`. Garder `alert_subject={ALERT.SUBJECT}` et `alert_message={ALERT.MESSAGE}`.
3. Dans **Users > Admin > Media**, ajouter un média Telegram avec le chat ID.
4. Créer une action par groupe d'hôtes (`Linux servers`, `Windows servers`) avec la condition *sévérité supérieure ou égale à Average*.
5. Remplir **Operations** et **Recovery operations**, sinon aucun message de résolution n'est envoyé.

### 7. Agent Windows

La VM Windows n'a pas accès à Internet : le fichier MSI est téléchargé sur le PC hôte puis copié dans la VM. Voir [`config/install-agent2-windows.ps1`](config/install-agent2-windows.ps1). La règle de pare-feu de l'installateur est désactivée (`SKIP=fw`) et remplacée par une règle qui n'accepte que le serveur Zabbix (`192.168.10.20`).

## Tests de validation

| Test | Action | Résultat |
|---|---|---|
| Agent Linux joignable | `zabbix_get ... agent.ping` | `1` |
| Agent Windows joignable | `zabbix_get -s 192.168.10.10 ... agent.hostname` | `SRV-DC01` |
| Panne de service | `sudo systemctl stop nginx` sur `srvlinux01` | Problème *Nginx is down* (High), alerte Telegram |
| Retour du service | `sudo systemctl start nginx` | Problème résolu, message Telegram « Resolved » |
| Panne de l'agent Windows | `Stop-Service "Zabbix Agent 2"` sur `SRV-DC01` | *Zabbix agent is not available (for 3m)*, alerte Telegram |
| Retour de l'agent Windows | `Start-Service "Zabbix Agent 2"` | Problème résolu, message Telegram |
| Machine éteinte | Arrêt de `srvlinux01` | *Zabbix agent is not available*, hôte en rouge |

## Captures d'écran

### Serveur Zabbix

![Ressources de la VM](docs/captures/01-vmware-srv-zbx01-ressources.png)
*VM `srv-zbx01` dans VMware.*

![IP statique](docs/captures/02-srv-zbx01-ip-statique-ping.png)
*IP statique et tests de connectivité.*

![Dépôt Zabbix](docs/captures/03-depot-zabbix-7-0-apt-policy.png)
*Dépôt Zabbix 7.0 et version des paquets.*

![Base de données](docs/captures/04-base-zabbix-203-tables.png)
*Schéma importé : 203 tables.*

![Services](docs/captures/05-services-actifs-ports.png)
*Services actifs et ports 80, 10051 et 10050 en écoute.*

![Extension du disque](docs/captures/06-disque-etendu-lvextend.png)
*Volume LVM étendu.*

![Installation web](docs/captures/10-install-web-congratulations.png)
*Installation web terminée.*

![Premier hôte](docs/captures/11-hosts-zabbix-server-zbx-vert.png)
*Le serveur Zabbix se supervise lui-même.*

### Serveur Linux

![IP Linux](docs/captures/20-srvlinux01-ip-statique-ping.png)
*IP statique `192.168.5.11` et ping vers le serveur Zabbix.*

![Configuration de l'agent](docs/captures/21-agent2-config-service-actif.png)
*Configuration de l'agent 2 et état du service.*

![Règle UFW](docs/captures/22-ufw-regle-10050.png)
*Règle de pare-feu : port 10050 uniquement depuis le serveur Zabbix.*

![zabbix_get Linux](docs/captures/23-zabbix-get-srvlinux01.png)
*Test de l'agent depuis le serveur.*

![Hôte Linux vert](docs/captures/24-hosts-srvlinux01-zbx-vert.png)
*Hôte Linux disponible.*

![Dernières données](docs/captures/25-latest-data-srvlinux01.png)
*Métriques collectées (CPU, mémoire, réseau).*

![Problème Nginx](docs/captures/26-nginx-probleme-resolu.png)
*Problème Nginx et sa résolution.*

### Dashboard et alertes

![Dashboard normal](docs/captures/30-dashboard-normal.png)
*Dashboard en état normal.*

![Dashboard Nginx en panne](docs/captures/31-dashboard-nginx-panne.png)
*Dashboard pendant une panne de Nginx.*

![Dashboard deux serveurs](docs/captures/32-dashboard-deux-serveurs.png)
*Linux et Windows sur le même dashboard.*

![Telegram Nginx](docs/captures/33-telegram-alerte-nginx.png)
*Messages Telegram pour la panne et le retour de Nginx.*

![Journal des actions](docs/captures/34-action-log-sent.png)
*Journal des actions : messages envoyés.*

### Windows Server

![Réseau VMnet2](docs/captures/40-srv-zbx01-reseau-vmnet2.png)
*Seconde carte réseau sur VMnet2.*

![Agent Windows installé](docs/captures/41-windows-agent2-installe.png)
*Agent 2 installé sur Windows Server.*

![Service et pare-feu Windows](docs/captures/42-windows-service-pare-feu.png)
*Service en cours d'exécution, port 10050 en écoute, règle de pare-feu limitée au serveur Zabbix.*

![zabbix_get Windows](docs/captures/43-zabbix-get-srv-dc01.png)
*Test de l'agent depuis le serveur.*

![Formulaire de l'hôte Windows](docs/captures/44-formulaire-hote-srv-dc01.png)
*Formulaire de création de l'hôte.*

![Hôte Windows vert](docs/captures/45-hosts-srv-dc01-zbx-vert.png)
*Hôte Windows disponible.*

![Telegram Windows](docs/captures/46-telegram-alerte-windows.png)
*Messages Telegram pour la panne de l'agent Windows.*

### Preuves de dépannage

![Démarrage lent](docs/captures/90-demarrage-lent-systemd-analyze.png)
*Durée de démarrage mesurée avec `systemd-analyze`.*

![Blocage du noyau](docs/captures/91-noyau-soft-lockup-rcu.png)
*Messages `soft lockup` et blocage RCU du noyau.*

![Verrou apt](docs/captures/92-verrou-apt-unattended-upgrades.png)
*Verrou `apt` tenu par `unattended-upgrades`.*

![Erreur Nginx](docs/captures/93a-erreur-nginx-server-name.png)
*Reproduction de l'erreur `server_name_` (espace manquant).*

![Correction Nginx](docs/captures/93b-correction-nginx-server-name.png)
*Après correction : `nginx -t` réussi.*

![Machine éteinte](docs/captures/94-detection-vm-eteinte.png)
*Une VM éteinte est détectée comme indisponible.*

## Dépannage

| Symptôme | Cause | Solution |
|---|---|---|
| `sudo install -y ...` échoue avec « unexpected argument '-y' » | `apt` manquant dans la commande | Utiliser `sudo apt install -y ...` |
| Mot de passe de la base refusé | J'avais lancé le bloc `CREATE USER` avec le mot de passe d'exemple | `ALTER USER 'zabbix'@'localhost' IDENTIFIED BY '...'` puis mise à jour de `zabbix_server.conf` |
| `nginx -t` : `unknown directive "server_name_"` | Espace manquant entre `server_name` et `_` | Corriger la ligne, relancer `nginx -t` avant de redémarrer |
| `Waiting for cache lock` pendant `apt install` | `unattended-upgrades` (et `needrestart`) tiennent le verrou apt | Regarder `/var/log/dpkg.log` et les processus ; arrêter le service, puis `dpkg --configure -a` et `apt -f install` ; ne jamais supprimer les fichiers de verrou |
| Changement du mot de passe web refusé | Zabbix refuse un mot de passe contenant le nom, le prénom ou l'identifiant | Choisir un mot de passe sans `admin` ni `zabbix` |
| Services en `timeout` au démarrage, `systemctl is-system-running` = `degraded` | VM figée environ 5 minutes au démarrage (messages `soft lockup` et blocage RCU du noyau) | Relancer les unités en échec (`scripts/post-boot.sh`) ; voir Limites connues |
| Arrêt bloqué sur `zabbix-server.service/stop` | Même type de blocage à l'arrêt | Attendre, puis *Reset* VMware en dernier recours |
| Horloge de la VM en retard de 27 minutes | VM figée, service NTP en échec | Démarrer `chrony`, vérifier `timedatectl` et `chronyc tracking` |
| Test Telegram en échec avec `Not Found` | Token invalide | Vérifier le token avec `getMe` en saisie masquée, ne jamais le coller dans une capture |
| Bouton **Test** du type de média en échec : `Incorrect "event_source" parameter` | Le formulaire de test envoie des macros non résolues | Tester avec une vraie alerte |
| Telegram affiche `{ALERTE.MESSAGE}` | Macro écrite en français ; Zabbix attend `{ALERT.MESSAGE}` | Corriger le nom de la macro |
| Pas de message de résolution | **Recovery operations** vide | Ajouter une opération de récupération *Send message* |
| Deux messages de résolution identiques | Opération de récupération remplie deux fois | Ne garder qu'une seule opération de récupération |
| Le dashboard affiche encore Nginx = 1 sur une VM éteinte | Les widgets affichent la dernière valeur reçue | Les lire avec le widget des problèmes et activer l'affichage de l'heure |

## Limites connues

- **Démarrage lent :** les deux VM mettent environ 4 à 5 minutes à atteindre l'invite de connexion. Plusieurs services expirent pendant ce blocage. Le même comportement est apparu sur deux VM différentes et s'est amélioré après avoir fermé des programmes de l'hôte et réduit les ressources des VM, ce qui désigne l'hôte de 8 Go plutôt que les invités. La cause racine n'est pas démontrée.
- **Pas de HTTPS :** l'interface web est servie en HTTP, acceptable seulement dans un lab isolé.
- **Pas de chiffrement entre le serveur et les agents :** ni PSK ni certificats.
- **Serveur unique :** pas de haute disponibilité, pas de sauvegarde de la base configurée.
- **Alertes :** Telegram uniquement. Les alertes par email n'ont pas été configurées.
- **Nom de machine :** la VM Linux s'appelle `srvlinux01` (sans tiret), contrairement au nom du dépôt du lab précédent.

## Sécurité

- Le **token du bot Telegram**, le mot de passe de la base et le chat ID ne sont **pas** dans ce dépôt.
- Si un token apparaît dans une capture ou un journal, le révoquer avec `/revoke` auprès de @BotFather et mettre à jour `api_token` dans Zabbix.
- Les règles de pare-feu n'autorisent que le serveur Zabbix à joindre le port 10050.

## Organisation du dépôt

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

## Compétences démontrées

Déploiement d'un serveur et d'agents Zabbix, templates, éléments et triggers, dashboards, routage d'alertes avec Telegram, réseau Linux avec netplan et UFW, règles de pare-feu Windows, gestion des services avec systemd, diagnostic d'incidents avec `journalctl`, `dpkg.log` et `systemd-analyze`.

## Pistes d'amélioration

HTTPS avec un reverse proxy, chiffrement PSK des agents, alertes par email, template pour Nginx, supervision des services Windows (AD, DNS, DHCP) et sauvegardes de la base.

## Auteur

Babacar Mbaye, technicien réseaux et systèmes junior (Dakar, Sénégal), candidat au CCNA.
