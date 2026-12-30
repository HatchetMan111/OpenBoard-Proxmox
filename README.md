# 📋 OpenBoard – Proxmox-Installer

> **OpenBoard ist eine Desktop-App, kein Webserver.** [OpenBoard](https://github.com/igorsyrbu/openboard)
> von [igorsyrbu](https://github.com/igorsyrbu/openboard) (MIT) ist ein nativer lokaler
> Projektmanager für eine Person (Rust-Core, GTK-4-Fenster auf Linux, CLI + MCP-Server).
> Es gibt keinen Web-Port, keine React-UI, kein PWA. Dieser Installer betreibt deshalb die
> **echte GTK-App im LXC** unter einem virtuellen Bildschirm (Xvfb) und liefert sie per
> **noVNC im Browser** aus – plus die `openboard`-CLI/das MCP für Agenten im selben Container.

One-Click-Installer für **OpenBoard** auf Proxmox VE – als unprivilegierter Debian-13-LXC
im Stil der Community-Scripts. Kein Docker, kein Cloud-Konto: Der Container lädt das
offizielle Linux-Release von GitHub (SHA-256-geprüft), installiert GTK 4 + Xvfb + noVNC und
richtet den systemd-Service `openboard-gui` ein. Daten liegen ausschließlich im Container
unter `/var/lib/openboard/data/` (`OpenBoard.sqlite`, `attachments/`, `Backups/`).
Zusätzlich liefert er den offiziellen S3-Sync-Connector mit (SHA-256-geprüft) und aktiviert
den Scheduler-Service `openboard-connectors`, damit die Desktop-App auf dem eigenen Rechner
per verschlüsseltem S3-Bucket synchronisieren kann.

![Vorschaubild der Web-UI von OpenBoard](docs/preview.png)

<details>
<summary>Mobile Ansicht (390×844 – noVNC skaliert den Desktop)</summary>

![Mobile Ansicht von OpenBoard im Browser](docs/preview-mobile.png)

</details>

## Installation

Auf dem Proxmox-Host als root:

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh)"
```

Mit Optionen (direkt hinter dem schließenden Anführungszeichen, gern mit `--`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh)" -- --id 240 --port 8090 --vnc-password 'MeinPass8'
```

Komplett ohne Rückfragen (Defaults + Umgebungsvariablen):

```bash
CTID=240 CPU=2 RAM=2048 DISK=4 PORT=8090 VNC_PASSWORD='MeinPass8' \
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh)" -- --non-interactive
```

Der Installer fragt interaktiv nach Container-ID, CPU, RAM, Disk, Unprivileged, optionaler
statischer IP, Root-Passwort (verdeckt, leer = generieren) und **VNC-Passwort** (verdeckt,
6–8 Zeichen, leer = generieren).

## Was das Script tut

1. Prüft Host-Architektur (Linux-Release gibt es nur für **x86_64**), Templates
   (`pveam update`/`available`/`download`, Debian 13 passend zur Architektur) und wählt den
   Storage automatisch: Thin-Pools (`lvmthin`/`zfs`/`btrfs`) zuerst, aber nur mit Reserve
   (mind. 25 % bzw. 5 GB müssen frei bleiben; sonst `dir`/`lvm` mit genug Platz; reicht
   nirgends genug, bricht es **vor** `pct create` ab).
2. Ermittelt die neueste Version von `igorsyrbu/openboard` über die GitHub-API (Fallback
   `v0.3.0`) inklusive **SHA-256-Digest** des Release-Assets – ohne Prüfsumme wird nichts
   heruntergeladen.
3. Erstellt unprivilegierten LXC (`--unprivileged 1`, `nesting=1,keyctl=1`, `onboot=1`,
   `start=1`, Hostname `openboard`).
4. Installiert im CT `libgtk-4-1`, `xvfb`, `x11vnc`, `novnc`, `websockify`, `openbox`,
   `dbus-x11`, `x11-utils`, `fonts-dejavu-core`, `procps`, `python3`.
5. Lädt das offizielle Linux-Release (`OpenBoard-linux-x86_64.tar.gz`) von GitHub, prüft
   die **SHA-256**, entpackt nach `/opt/openboard` und legt den CLI/MCP-Wrapper
   `/usr/local/bin/openboard` an (plus Symlink `/usr/bin/openboard`, weil `pct exec` einen
   minimalen PATH ohne `/usr/local/bin` nutzt). Lädt außerdem das offizielle
   S3-Sync-Connector-Sample (`samples/connector/s3`, MIT, Tag der Version) nach
   `/opt/openboard/connectors/s3` und prüft für v0.3.0 die **SHA-256** von `connector.json`
   und `bin/s3`.
6. Legt Systemuser `openboard` (Home `/var/lib/openboard`), Datenverzeichnis
   `/var/lib/openboard/data` (0700) und die VNC-Passwortdatei
   `/var/lib/openboard/.vncpass` (0600) an.
7. Schreibt das GUI-Startskript (Xvfb `:99` + openbox + `openboard` + x11vnc nur auf
   `127.0.0.1:5900` + websockify/noVNC auf `:PORT`) und zwei systemd-Services:
   `openboard-gui` (`Restart=always`, `User=openboard`) und `openboard-connectors`
   (`openboard connector serve` – führt aktivierte Connectoren wie S3-Sync im Minutentakt aus,
   weil die Linux-App selbst keinen Scheduler startet).
8. Verifiziert: Service `openboard-gui` + `openboard-connectors` `active`, noVNC `HTTP 200`
   (`/vnc.html` und `/app/ui.js`), GUI-Prozess als `openboard`, Daten-Store angelegt,
   `openboard projects` liefert JSON.
9. Zeigt URL, VNC-Passwort, Root-Passwort, Datenpfad, Sync-Hinweis und Update-/Status-/
   Deinstall-Kommandos.

## Optionen

| Option | Default | Bedeutung |
|---|---|---|
| `--id ID` | nächste freie / gefundener CT | Container-ID |
| `--hostname NAME` | `openboard` | Container-Hostname (auch für Auto-Finden) |
| `--cores N` | `2` | vCPUs |
| `--memory MB` | `2048` | RAM in MB (Swap = RAM) |
| `--rootfs GB` | `4` | Disk in GB (Anhänge bis 100 MB/Datei → ggf. mehr) |
| `--storage NAME` | automatisch | Storage explizit (Reserve-Regel wird übergangen) |
| `--template-storage S` | `local` | Template-Storage |
| `--bridge NAME` | `vmbr0` | Netzwerk-Bridge |
| `--ip CIDR` | DHCP | statische IP, z. B. `192.168.1.50/24` |
| `--gateway IP` | – | Gateway bei statischer IP |
| `--port PORT` | `8090` | noVNC-Port im Browser (5900 ist intern reserviert) |
| `--screen WxH` | `1280x800` | virtueller Bildschirm (entspricht dem App-Fenster) |
| `--vnc-password PW` | interaktiv/generiert | VNC-Passwort, **6–8 Zeichen** (RFB-Limit) |
| `--version VER` | `latest` | OpenBoard-Version pinnen, z. B. `0.3.0` |
| `--password PW` | interaktiv/generiert | Root-Passwort des Containers |
| `--update` | – | vorhandene Installation aktualisieren (Daten + VNC-Passwort bleiben) |
| `--status` | – | Zustand, Service, HTTP, Version anzeigen |
| `--uninstall` | – | Container inkl. Daten entfernen (non-interactive: `--yes`) |
| `--yes`, `-y` | – | Rückfragen automatisch mit ja beantworten |
| `--non-interactive` | – | keine Rückfragen, Defaults + Env-Variablen |
| `--debug` | – | `set -x`-Trace für die Fehlersuche |

Umgebungsvariablen: `CTID`, `CT_HOSTNAME`, `CPU`, `RAM`, `DISK`, `STORAGE`,
`TEMPLATE_STORAGE`, `BRIDGE`, `STATIC_IP`, `GATEWAY`, `UNPRIV`, `CT_PASSWORD`,
`VNC_PASSWORD`, `PORT`, `SCREEN`, `VERSION`.

## Ressourcen

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| Standard (Einzelperson, empfohlen) | 2 | 2048 MB | 4 GB |
| Viele Anhänge / große Backups | 2 | 2048 MB | 8–16 GB |
| Build aus Quellcode | – | – | nicht nötig, der Installer nutzt das fertige Release |

Upstream nennt für die Linux-App ~2,2 MB Binary, 0,1 % CPU und 69 MB RAM (31 MB eigen) im
Idle. Der Rest des RAMs ist Debian + Xvfb + noVNC-Puffer; 2 GB sind großzügig, 1 GB reicht
im Notfall auch.

## Zugriff

- **Browser (volle OpenBoard-GUI):** `http://<CT-IP>:8090/vnc.html` – VNC-Passwort eingeben.
  Single-User-Fernsteuerung einer Desktop-Instanz (wie ein Remote-Desktop), kein Multi-User.
- **CLI/MCP im Container:** `pct enter <CTID>` → `openboard help`, `openboard projects`,
  `openboard tasks WEB`, `openboard mcp`.
- **MCP von außen (stdio über SSH):**
  ```bash
  claude mcp add openboard -- ssh -T root@<CT-IP> openboard mcp
  ```
  (Der Wrapper nutzt den gemeinsamen Store `/var/lib/openboard/data/OpenBoard.sqlite` und
  läuft als Benutzer `openboard`, damit SQLite-WAL-Dateien die richtigen Rechte behalten.)
- **Demo-Daten (optional, fiktive Beispieldaten aus dem Upstream-Repo):**
  ```bash
  pct exec <CTID> -- sh -c 'curl -fsSL https://raw.githubusercontent.com/igorsyrbu/openboard/main/samples/sample-data.json -o /tmp/openboard-sample.json && openboard import /tmp/openboard-sample.json'
  ```

### Update, Status, Deinstallation

```bash
# Update (lädt das neueste Release, prüft SHA-256, ersetzt die Binary; Daten + VNC-Passwort bleiben)
CTID=<id> bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh)" -- --update

# Status (Service, IP, HTTP, GUI-Prozess, Store, CLI, Version)
CTID=<id> bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh)" -- --status

# Entfernen inkl. Daten
CTID=<id> bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh)" -- --uninstall --yes
```

Ohne `CTID`/`--id` findet der Installer den Container über den Hostnamen `openboard`
(`pct list`). Ein erneuter Installationsaufruf auf einem bestehenden eigenen CT bietet ein
Update an.

## Desktop-App auf dem eigenen Rechner (produktiv) + Sync mit dem LXC

OpenBoard ist local-first: Jedes Gerät hat seinen eigenen SQLite-Store. Es gibt keinen
Client-Server-Modus, aber zwei offizielle Wege, LXC und Desktop-App auf demselben Stand zu halten.

### 1) Desktop-App installieren

Offizielle Releases: https://github.com/igorsyrbu/openboard/releases/latest

| System | Download | Datenablage |
|---|---|---|
| macOS 15+ | `OpenBoard.dmg` (nicht notarisiert → „Open Anyway“ unter System Settings › Privacy & Security) | `~/Library/Application Support/OpenBoard/OpenBoard.sqlite` |
| Windows 10 2004+/11 | `OpenBoard-windows-x64.zip` (oder `-arm64.zip`), entpacken, `OpenBoard.exe`; Agent-CLI `bin\openboard.exe` | `%APPDATA%\OpenBoard\OpenBoard.sqlite` |
| Linux | `OpenBoard-linux-x86_64.tar.gz`, entpacken, `./install.sh` | `~/.local/share/OpenBoard/OpenBoard.sqlite` |

**Linux-Voraussetzung:** Ubuntu 24.04+ (GLIBC ≥ 2.38, GTK ≥ 4.12). Auf Ubuntu 22.04/Zorin 17
(startet mit `GLIBC_2.38 not found`) läuft das Release **nicht** – dort den Browser-Zugriff
(noVNC) oder die Mac-/Windows-App nutzen. Dieselbe Anforderung gilt für die Linux-CLI.

### 2) Sync über den S3-Sync-Connector (empfohlen: automatisch, verschlüsselt)

Der Installer liefert das offizielle Upstream-Sample `samples/connector/s3` (MIT, ein
Python-3-Skript ohne Zusatzpakete) nach `/opt/openboard/connectors/s3` mit (SHA-256-geprüft
für v0.3.0) und aktiviert den Scheduler-Service **`openboard-connectors`**
(`openboard connector serve` – weil die Linux-App selbst keinen Scheduler startet). Jedes
Gerät schreibt verschlüsselte Objekte in denselben Bucket; der Anbieter sieht nur Ciphertext
(`base/…jsonl.enc`, `changes/…jsonl.enc`, `devices/…json`).

**Im LXC einrichten** (Endpoint/Bucket/Keys je nach Anbieter, z. B. Cloudflare R2, Backblaze
B2, MinIO, AWS S3; `region` bei R2 = `auto`):

```bash
pct exec 240 -- openboard connector add /opt/openboard/connectors/s3 --yes
pct exec 240 -- openboard connector set s3 endpoint https://<account-id>.r2.cloudflarestorage.com
pct exec 240 -- openboard connector set s3 bucket my-boards
pct exec 240 -- openboard connector set s3 region auto
printf %s 'ACCESS_KEY_ID'     | pct exec 240 -- openboard connector set s3 access_key
printf %s 'SECRET_ACCESS_KEY' | pct exec 240 -- openboard connector set s3 secret_key
printf %s 'lange Passphrase'  | pct exec 240 -- openboard connector set s3 passphrase
pct exec 240 -- openboard connector run s3 --check   # muss „Connected …“ liefern
pct exec 240 -- openboard connector enable s3        # Scheduler (openboard-connectors) übernimmt
```

(Secrets gehen per stdin, nicht in die Shell-History; ohne `printf` liest
`openboard connector set s3 passphrase` den Wert auch interaktiv von stdin, bis Ctrl-D.)

**In der Desktop-App** denselben Bucket, Ordner (`openboard/`), Endpoint, Region, Keys und
**dieselbe Passphrase** eintragen:

- macOS/Windows: Settings › Connectors → S3-Sync-Connector hinzufügen (Ordner
  `samples/connector/s3` aus dem [Upstream-Repo](https://github.com/igorsyrbu/openboard/tree/main/samples/connector/s3);
  als ZIP herunterladen oder `git clone`), Felder ausfüllen, **Validate**, **Enable**. Der
  Scheduler läuft automatisch, solange die App offen ist (Mac/Windows: ✅ in `FEATURE_PARITY.md`).
- Linux-Desktop-App: Connector per CLI hinzufügen/konfigurieren
  (`openboard connector add <pfad>/samples/connector/s3 --yes`, `connector set/enable …`) und
  zusätzlich `openboard connector serve` laufen lassen (z. B. systemd-User-Service oder
  Terminal) – der Connectors-Dialog der Linux-App listet nur und bietet „Run now“.
- CLI-Alternative auf dem Desktop: `openboard connector add …` / `set …` (macOS `openboard`,
  Windows `bin\openboard.exe`).

Was **nicht** synchronisiert wird: App-Einstellungen, Repository-Pfade, Claim-Keys und die
Connector-Secrets selbst – die bleiben pro Gerät. Passphrase nicht vergessen: ohne sie sind die
Bucket-Objekte nicht lesbar; zum Neustart Bucket-Ordner leeren und auf allen Geräten dieselbe
neue Passphrase setzen. Konfliktregel: pro Feld gewinnt die neueste Änderung, ältere bleiben
in der History; kollidierende Work-Item-Nummern werden umnummeriert. Der Bucket wächst nur
(alte Change-Objekte werden nie gelöscht).

### 3) Sync ohne Bucket: Export/Import (JSON, manuell)

- **Server → Desktop:** `pct exec 240 -- openboard export /tmp/openboard-export.json [--project OB]`,
  Datei holen (`scp root@<CT-IP>:/tmp/openboard-export.json .`), in der Desktop-App
  **File › Import…** (Merge oder Replace) bzw. `openboard import datei.json`.
- **Desktop → Server:** in der App **File › Export…** (⇧⌘E / Ctrl Shift E) oder
  `openboard export datei.json`, hochladen (`scp datei.json root@<CT-IP>:/root/`), dann
  `pct exec 240 -- openboard import /root/datei.json` (`--replace --yes` ersetzt alles).
- Export enthält Projekte/Aufgaben/Anhänge, aber keine Repository-Pfade, App-Einstellungen
  oder Claim-Keys. Einbahnstraße pro Import; bei gleichzeitiger Bearbeitung auf beiden Seiten
  drohen Konflikte – dafür den S3-Connector nutzen.

### 4) Kein Sync: direkt auf dem Server arbeiten

- Browser im LAN: `http://<CT-IP>:8090/vnc.html` (noVNC, volle GUI).
- Agenten auf dem eigenen Rechner (Claude Code, Codex, …) sprechen mit dem Server-Board per
  MCP über SSH – getestet vom Zorin-Arbeitsplatz aus:
  ```bash
  ssh-copy-id root@<CT-IP>      # einmalig: Arbeitsplatz-Publickey in den CT
  claude mcp add openboard -- ssh -T root@<CT-IP> openboard mcp
  ```
  Alternativ mit der Desktop-App lokal: `claude mcp add openboard -- openboard mcp`
  (Windows: `bin\openboard.exe mcp`).
- **Nicht** die SQLite-Datei per SMB/NFS/Syncthing zwischen Geräten teilen: SQLite-WAL ist
  über Netzwerk-/Bridge-Dateisysteme unsicher (Upstream warnt ausdrücklich) – Datenverlust/
  Korruption droht. Für Austausch Export/Import oder S3-Connector nutzen.

## Produktiv nutzen – Schritt für Schritt

1. **Vorbereiten & sichern:** Vor der Installation Snapshot/Backup des Proxmox-Hosts bzw.
   der bestehenden CTs/VMs anlegen (`vzdump`), genug Storage-Platz prüfen (`pvesm status` –
   die Reserve-Regel des Installers beachten), feste IP oder DHCP-Reservierung einplanen.
2. **Installieren:** One-Liner auf dem Proxmox-Host als root ausführen, Abfragen
   (ID, CPU/RAM/Disk, Root- und VNC-Passwort) beantworten, Ausgabe mit URL/CTID/Passwort
   notieren. Beim ersten Start legt die App den Store an.
3. **Erster Login:** `http://<CT-IP>:8090/vnc.html` öffnen, VNC-Passwort eingeben. Es gibt
   kein App-Konto/Login – der VNC-Zugang ist die gesamte Zugriffskontrolle. In der App ein
   Projekt anlegen (oder Demo-Daten importieren, siehe oben).
4. **Netzwerk & Absicherung:** Port `8090` nur im LAN/VPN erreichbar lassen; keine direkte
   Internet-Freigabe. Für Zugriff von außen VPN (WireGuard/Tailscale) oder einen
   HTTPS-Reverse-Proxy (Caddy/nginx mit Basicauth/Zertifikat) davorsetzen. x11vnc lauscht
   nur auf `127.0.0.1` im Container, nach außen ist nur websockify/noVNC offen.
5. **VNC-Passwort pflegen:** Das RFB-Protokoll nutzt maximal 8 Zeichen wirksam. Ändern per
   `--update --vnc-password '<NeuesPW>'` (6–8 Zeichen). Das Root-Passwort des CTs nach dem
   ersten Login ändern (`passwd` im CT).
6. **Desktop-App & Sync (optional):** Auf dem eigenen Rechner (macOS/Windows/Ubuntu 24.04+)
   die Desktop-App installieren und per S3-Sync-Connector mit dem LXC verbinden (siehe
   „Desktop-App auf dem eigenen Rechner“); ohne Bucket Export/Import oder noVNC/SSH-MCP nutzen.
   Connector-Status im LXC: `pct exec <id> -- openboard connector log s3` und
   `systemctl status openboard-connectors`.
7. **Backup einrichten & testen:** Gesichert werden muss `/var/lib/openboard/data/`
   (`OpenBoard.sqlite`, `attachments/`, `Backups/`, `connectors/`). Nächtlicher `vzdump`-Job
   auf ein zweites Ziel; einmal eine Wiederherstellung proben (3-2-1-Regel). Die App selbst
   legt täglich ein Backup mit Anhängen unter `/var/lib/openboard/data/Backups/` an.
8. **Updates:** Regelmäßig `--update` über denselben veröffentlichten One-Liner ausführen;
   vorher Backup; nach jedem Update `--status` und Browser-Zugriff prüfen. Updates setzen
   weder Daten noch VNC-Passwort noch Connector-Konfiguration zurück.
9. **Betrieb & Monitoring:** `--status` (Service/HTTP/Version/Connector-Scheduler),
   `systemctl status openboard-gui openboard-connectors`, `journalctl -u openboard-gui -u
   openboard-connectors`, `pct status <id>`, Disk-Auslastung beobachten; einmal
   `pct reboot <id>` testen (Autostart + Erreichbarkeit).
10. **Sicherheit regelmäßig prüfen:** OS-/App-Updates, starke individuelle Passwörter, keine
    Standard-Zugänge, Logs ohne Secrets, Backups auf Ransomware-Schutz (unveränderliches/
    offline Ziel) prüfen, CT-Firewall (PVE-Firewall-Regeln) für Port 8090 auf LAN beschränken.
11. **Deinstallation / Datenlöschung:** `--uninstall --yes` entfernt Container und Daten.
    Eigene Backups/Kopien sowie Bucket-Daten separat löschen; Aufbewahrungsfristen prüfen.
12. **Rechtliches & Grenzen:** Lizenz, Datenschutz und bekannte Einschränkungen (siehe unten)
    lesen; öffentliche oder gewerbliche Bereitstellung nur nach rechtlicher Prüfung
    (Impressum/Datenschutzerklärung/AVV).

## Offline / PWA / HTTPS – ehrlich

- **Kein PWA, kein Service Worker, kein Manifest.** OpenBoard ist eine native Desktop-App;
  im Browser siehst du per noVNC ein ferngesteuertes Desktop-Fenster (Canvas-Stream).
  „Zum Home-Bildschirm hinzufügen“ legt höchstens einen Browser-Lesezeichen-Shortcut an.
- **Offline:** Ohne Netz zum Container ist nichts nutzbar (noVNC braucht die laufende
  Verbindung). Die App selbst ist local-first und läuft im Container weiter, auch wenn kein
  Browser verbunden ist.
- **Mobile:** noVNC skaliert den 1280×800-Bildschirm auf Handygrößen herunter; das ist eine
  Notlösung, keine mobile UI. Die App ist für Desktop-Bedienung gedacht.
- **HTTPS:** `http://<CT-IP>:8090` ist LAN-HTTP. Für Zugriff über unsichere Netze einen
  HTTPS-Reverse-Proxy (Caddy/nginx/Tailscale) davorsetzen; der Container selbst spricht
  kein TLS.

## Sicherheitshinweis

Vorher Backup/Snapshot der bestehenden CTs/VMs bzw. der PVE-Konfiguration anlegen. Der
Installer ändert nur den neu angelegten Container. noVNC/VNC ist eine Fernsteuerung mit
einfacher RFB-Passwortprüfung (max. 8 Zeichen) – nicht ohne VPN/Proxy ins Internet stellen.
Der Dienst läuft als eigener Systemuser `openboard`, nicht als root.

## Bekannte Stolpersteine

- **Nur x86_64:** Für Linux gibt es kein arm64-Release von OpenBoard; auf arm64-Hosts bricht
  der Installer mit klarer Meldung ab.
- **Debian 13 (trixie) nötig:** Das Release braucht GLIBC ≥ 2.38 und GTK ≥ 4.12; Debian 12
  ist zu alt.
- **Storage-Reserve:** Thin-Pools werden nur genutzt, wenn nach der Disk mindestens 25 %
  (min. 5 GB) frei bleiben. Ist der Host knapp, wählt der Installer `dir`/`lvm` oder bricht
  ab; mit `--storage` + `--rootfs` lässt sich das bewusst übersteuern.
- **VNC-Passwort max. 8 Zeichen:** RFB-Limit; längere Eingaben lehnt der Installer ab.
- **VNC-Passwort bei Update:** Ohne `--vnc-password` bleibt das bestehende Passwort erhalten.
- **MCP nur stdio:** `openboard mcp` spricht stdin/stdout – von außen per SSH
  (`ssh -T root@<CT-IP> openboard mcp`) oder im Container per `pct enter`.
- **Anhänge:** bis 100 MB pro Datei – bei vielen Anhängen `--rootfs` erhöhen.
- **Bildschirmgröße:** Standard `1280x800` entspricht dem App-Default-Fenster; andere Größe
  per `--screen WxH`.
- **Kein Login in der App:** Zugriffsschutz ist allein das VNC-Passwort → LAN/VPN only.
- **Linux-Desktop-App nur Ubuntu 24.04+:** braucht GLIBC ≥ 2.38 und GTK ≥ 4.12; auf Ubuntu
  22.04/Zorin 17 startet das Release nicht (`GLIBC_2.38 not found`) – Browser/noVNC oder
  Mac-/Windows-App nutzen.
- **Linux-App startet keinen Connector-Scheduler:** `openboard connector serve` separat
  laufen lassen; im LXC übernimmt das der Dienst `openboard-connectors`.
- **S3-Sync:** alle Geräte brauchen denselben Bucket, Ordner und dieselbe Passphrase (nicht
  wiederherstellbar); der Bucket wächst nur; App-Einstellungen/Repo-Pfade/Claims/secrets
  werden nicht synchronisiert.
- **SQLite nicht übers Netzwerk teilen:** WAL über SMB/NFS/Syncthing ist unsicher; für
  Abgleich S3-Connector oder Export/Import verwenden.

## Tests / Verifikation

### Mock-PVE-Harness

`bash harness/run.sh` testet den Installer gegen gemockte Proxmox-/Container-Umgebungen
(Fake-`pct`/`pvesm`/`pveam`/`pvesh`/`qm`/`curl`, echter Inner-Setup-Lauf in einem Mock-Root):
**332/332 Assertions in 74 Cases grün** – u. a. One-Liner-Formen (`--`/ohne/`$0`-Fallback/
Quotes/`--opt=val`), Storage-Parsing (PVE-9-KiB, Bytes, Reserve, inaktiv, Fallback), Template-
Arch-Filter, ID-Kollisionen (CT + VM), Idempotenz/Update (Daten + VNC-Passwort bleiben,
gestoppter CT startet), Status, Uninstall-Schutz/`--yes`, Fehlerketten/ERR-Trap, SHA-256-
Mismatch, API-Fallback, S3-Connector-Download (ok / SHA-Mismatch / nicht erreichbar /
neuere Version), `openboard-connectors.service`, `bash -n`/`shellcheck` für Installer und
Inner-Script.

### Live-Test ProxSmartHome (2026-12-30)

**Host:** ProxSmartHome, Proxmox VE 9.1.1 (Kernel 6.17.2-2-pve), SSH `root@10.120.1.11`.
**Getesteter Stand:** `main` @ `1d66ba3` (Installation via `3169a30`, Update/Status/UI via `1d66ba3`; Raw-Link jeweils HTTP 200, SHA-256 lokal = veröffentlicht).

- **Installation über den veröffentlichten One-Liner** (`wget --no-cache --no-cookies`, Raw-URL wie oben) mit
  `-- --non-interactive --id 240 --vnc-password "…"` → **Exit 0**. Storage-Auto-Wahl: `local (6.2 GB frei)`
  mit Hinweis „Thin-Pool hatte nicht genug Platz/Reserve" (local-lvm war am Testtag zu 96 % belegt →
  die Reserve-Regel griff live). Template `debian-13-standard_13.6-1_amd64.tar.zst`. CT **240** `openboard`
  @ **10.120.1.19**, 2 vCPU / 2048 MB / 4 GB Disk. `pct config`: `hostname: openboard`, `unprivileged: 1`,
  `onboot: 1`, `features: nesting=1,keyctl=1`, `rootfs: local:240/vm-240-disk-0.raw,size=4G`.
  Verifikation: Service `openboard-gui` aktiv, `http://10.120.1.19:8090/vnc.html` HTTP 200, `/app/ui.js`
  HTTP 200, GUI-Prozess als Benutzer `openboard`, Store `OpenBoard.sqlite` angelegt, `openboard projects`
  liefert JSON. (Die apt-Phase dauerte wegen paralleler Installer-Last auf dem Host ~20 min; die App selbst
  belegt 5,7 MB in `/opt/openboard`, der CT 1,7 GB von 3,9 GB.)
- **Reboot:** `pct reboot 240` → rc 0, Service wieder `active`, HTTP 200, IP unverändert `10.120.1.19`, `onboot: 1`.
- **Update:** derselbe One-Liner mit `-- --update --id 240` → **Exit 0**; Version v0.3.0 neu geladen,
  SHA-256 OK; Marker-Task `OB-23` vor/nach vorhanden, Projekte 4 → 4, `.vncpass`-SHA-256 unverändert
  (`8619d324…`), Summary „VNC-Passwort: (unverändert)"; Service `active`, HTTP 200. (Marker-Task danach
  per CLI gelöscht.)
- **Status:** `-- --status --id 240` → Exit 0 (Service active, HTTP 200, GUI läuft, Store/CLI vorhanden,
  Version v0.3.0); `-- --status` ohne ID findet CT 240 über den Hostnamen.
- **Uninstall:** `-- --uninstall --yes --id 240` → Exit 0; CT sauber gestoppt (`pct shutdown --timeout 60`),
  `pct destroy --purge`, LV `vm-240-disk-0` entfernt. Danach für die Live-Instanz frisch neu installiert.
- **CLI/MCP:** `pct exec 240 -- openboard projects` → JSON; `openboard add OB "…" --status todo` → `OB-23`;
  Demo-Import `samples/sample-data.json` → `{"projects": 5, "tasks": 56}` (4 aktive Projekte);
  MCP-`initialize` über `pct exec 240 -- openboard mcp` **und** `ssh -T root@10.120.1.19 openboard mcp`
  liefert `capabilities.tools` + Instruktionen.
- **UI-Check (Playwright/Chromium, `harness/ui_check.py`):** **56 grün, 0 Probleme, 58 noVNC/Upstream-Hinweise.**
  Tablet 768 + Desktop 1024/1280/1440/1920: noVNC verbunden (Canvas 768×480 … 1440×900), kein horizontaler
  Overflow, `scrollX` bleibt 0, Desktop gerendert (Varianz 34–132, ~1900–2000 Farben). Mobil
  320/360/375/390/414/430: verbunden, kein Overflow, Canvas skaliert (320×200 … 430×269), bei 390 sichtbar
  (Varianz 149, 1238 Farben). Passwortschutz: ohne Passwort erscheint die VNC-Credentials-Abfrage (kein
  Desktop). PWA: nicht anwendbar (kein Manifest/Service Worker). Browser-Konsole: keine Fehler/404 – nur der
  noVNC-Hinweis „requires a secure context (TLS)". Upstream-Hinweise: noVNC-Control-Bar liegt am Rand
  (by design) und noVNC-Toolbar-Buttons sind auf Mobil 35 px hoch (<40 px) – beides noVNC-eigen.
- **Offline:** nicht anwendbar (online-only-Fernsteuerung; kein Service Worker, ohne Verbindung kein Bild).
  Die App läuft im Container weiter, auch wenn kein Browser verbunden ist.
- **Vorschaubilder:** `docs/preview.png` (1440×900, 496 KB) und `docs/preview-mobile.png` (390×844, 191 KB)
  mit `harness/capture_preview.py` gegen die Live-Instanz aufgenommen (fiktive Demo-Daten aus
  `samples/sample-data.json`, keine echten Personendaten).
- **Live-Instanz:** CT **240** `openboard` @ `http://10.120.1.19:8090/vnc.html` (VNC-Passwort beim
  Installieren gesetzt, Demo-Daten importiert).

**Nachtrag 30.12.2026 (Installer v1.1.0, `main` @ `565b977`): S3-Connector + Scheduler-Service**

- Update über den veröffentlichten One-Liner (`-- --update`): **Exit 0**; `S3-Sync-Connector`
  geladen (SHA-256 OK für `connector.json` + `bin/s3`), `/opt/openboard/connectors/s3`
  angelegt, `openboard-connectors.service` aktiv (beide Services `active`), alle
  Verifikationen ✔ inkl. „Connector-Scheduler läuft“; Daten/VNC-Passwort unverändert.
- Connector-Workflow live: `openboard connector add /opt/openboard/connectors/s3 --yes`
  (Liste der fehlenden Felder Endpoint/Bucket/Access key/Secret key/Passphrase),
  `connector set …` inkl. Secrets per stdin, `connector run s3 --check` mit Dummy-Endpoint
  `http://127.0.0.1:1` → erwartetes `Can't reach 127.0.0.1:1: [Errno 111] Connection
  refused` (Python-Connector läuft), `connector log s3` zeigt den Lauf, `connector remove
  s3 --yes` räumt auf (Liste danach leer).
- MCP vom Zorin-Arbeitsplatz (Produktiv-Rechner): Arbeitsplatz-Key in CT `authorized_keys`,
  danach `ssh -T root@10.120.1.19 openboard mcp` → `initialize` + `tools/list` mit **26 Tools**
  (gleicher Store wie die GUI).
- Hinweis Linux-Desktop-App auf dem Zorin-Arbeitsplatz: Release startet dort **nicht**
  (`GLIBC_2.38 not found`, GTK 4.10 statt 4.12) – produktiv daher Desktop-App auf
  macOS/Windows/Ubuntu 24.04+ oder Browser/noVNC bzw. SSH-MCP.

UI-Check selbst ausführen:

```bash
VNC_URL=http://<CT-IP>:8090/vnc.html VNC_PASSWORD='<pw>' python3 harness/ui_check.py
VNC_URL=http://<CT-IP>:8090/vnc.html VNC_PASSWORD='<pw>' OUT_DIR=docs python3 harness/capture_preview.py
```

## Rechtliches

- **Lizenz:** MIT – siehe [LICENSE](LICENSE). Upstream: [igorsyrbu/openboard](https://github.com/igorsyrbu/openboard),
  MIT, © 2026 igorsyrbu and OpenBoard contributors. Drittkomponenten siehe
  [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- **Datenschutz:** Läuft vollständig lokal im Container; keine Telemetrie, keine Analytics,
  keine externen CDNs/Schriften. Der Installer lädt nur das offizielle GitHub-Release
  (HTTPS) und Debian-Pakete. Gespeicherte Daten: Projekt-/Aufgaben-Daten, Anhänge und
  Backups unter `/var/lib/openboard/data/` im Container – Löschung per `--uninstall --yes`
  bzw. `pct destroy`; eigene Backups separat löschen. Es werden keine personenbezogenen
  Daten an Dritte übermittelt.
- **Demo-Daten & Connector-Sample:** Die optional importierbare `samples/sample-data.json`
  sowie der mitgelieferte S3-Sync-Connector (`samples/connector/s3`) stammen aus dem
  Upstream-Repo (MIT, © 2026 igorsyrbu and OpenBoard contributors) und enthalten fiktive
  Beispieldaten bzw. ein reines Python-Skript ohne Zusatzpakete. Der Connector sendet nur
  verschlüsselte Objekte an den vom Nutzer konfigurierten S3-Bucket.
- **Betrieb:** Nur im eigenen Netz/VPN betreiben (VNC-Fernsteuerung!). Öffentliche oder
  gewerbliche Bereitstellung (Impressum, Datenschutzerklärung, AVV, TOM) liegt in der
  Verantwortung des Betreibers.
- **Haftung:** Software wird ohne Gewähr bereitgestellt; Nutzung auf eigene Verantwortung.
  Keine Rechtsberatung.
