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
   `dbus-x11`, `x11-utils`, `fonts-dejavu-core`, `procps`.
5. Lädt das offizielle Linux-Release (`OpenBoard-linux-x86_64.tar.gz`) von GitHub, prüft
   die **SHA-256**, entpackt nach `/opt/openboard` und legt den CLI/MCP-Wrapper
   `/usr/local/bin/openboard` an (plus Symlink `/usr/bin/openboard`, weil `pct exec` einen
   minimalen PATH ohne `/usr/local/bin` nutzt).
6. Legt Systemuser `openboard` (Home `/var/lib/openboard`), Datenverzeichnis
   `/var/lib/openboard/data` (0700) und die VNC-Passwortdatei
   `/var/lib/openboard/.vncpass` (0600) an.
7. Schreibt das GUI-Startskript (Xvfb `:99` + openbox + `openboard` + x11vnc nur auf
   `127.0.0.1:5900` + websockify/noVNC auf `:PORT`) und den gehärteten systemd-Service
   `openboard-gui` (`Restart=always`, `User=openboard`).
8. Verifiziert: Service `active`, noVNC `HTTP 200` (`/vnc.html` und `/app/ui.js`), GUI-Prozess
   als `openboard`, Daten-Store angelegt, `openboard projects` liefert JSON.
9. Zeigt URL, VNC-Passwort, Root-Passwort, Datenpfad und Update-/Status-/Deinstall-Kommandos.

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
6. **Backup einrichten & testen:** Gesichert werden muss `/var/lib/openboard/data/`
   (`OpenBoard.sqlite`, `attachments/`, `Backups/`). Nächtlicher `vzdump`-Job auf ein
   zweites Ziel; einmal eine Wiederherstellung proben (3-2-1-Regel). Die App selbst legt
   täglich ein Backup mit Anhängen unter `/var/lib/openboard/data/Backups/` an.
7. **Updates:** Regelmäßig `--update` über denselben veröffentlichten One-Liner ausführen;
   vorher Backup; nach jedem Update `--status` und Browser-Zugriff prüfen. Updates setzen
   weder Daten noch VNC-Passwort zurück.
8. **Betrieb & Monitoring:** `--status` (Service/HTTP/Version), `systemctl status
   openboard-gui`, `journalctl -u openboard-gui`, `pct status <id>`, Disk-Auslastung
   beobachten; einmal `pct reboot <id>` testen (Autostart + Erreichbarkeit).
9. **Sicherheit regelmäßig prüfen:** OS-/App-Updates, starke individuelle Passwörter, keine
   Standard-Zugänge, Logs ohne Secrets, Backups auf Ransomware-Schutz (unveränderliches/
   offline Ziel) prüfen, CT-Firewall (PVE-Firewall-Regeln) für Port 8090 auf LAN beschränken.
10. **Deinstallation / Datenlöschung:** `--uninstall --yes` entfernt Container und Daten.
    Eigene Backups/Kopien separat löschen; Aufbewahrungsfristen prüfen.
11. **Rechtliches & Grenzen:** Lizenz, Datenschutz und bekannte Einschränkungen (siehe unten)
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

## Tests / Verifikation

### Mock-PVE-Harness

`bash harness/run.sh` testet den Installer gegen gemockte Proxmox-/Container-Umgebungen
(Fake-`pct`/`pvesm`/`pveam`/`pvesh`/`qm`/`curl`, echter Inner-Setup-Lauf in einem Mock-Root):
**296/296 Assertions in 70 Cases grün** – u. a. One-Liner-Formen (`--`/ohne/`$0`-Fallback/
Quotes/`--opt=val`), Storage-Parsing (PVE-9-KiB, Bytes, Reserve, inaktiv, Fallback), Template-
Arch-Filter, ID-Kollisionen (CT + VM), Idempotenz/Update (Daten + VNC-Passwort bleiben,
gestoppter CT startet), Status, Uninstall-Schutz/`--yes`, Fehlerketten/ERR-Trap, SHA-256-
Mismatch, API-Fallback, `bash -n`/`shellcheck` für Installer und Inner-Script.

### Live-Test ProxSmartHome

Wird nach dem Live-Test über den veröffentlichten One-Liner ergänzt.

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
- **Demo-Daten:** Die optional importierbare `samples/sample-data.json` stammt aus dem
  Upstream-Repo und enthält fiktive Beispieldaten.
- **Betrieb:** Nur im eigenen Netz/VPN betreiben (VNC-Fernsteuerung!). Öffentliche oder
  gewerbliche Bereitstellung (Impressum, Datenschutzerklärung, AVV, TOM) liegt in der
  Verantwortung des Betreibers.
- **Haftung:** Software wird ohne Gewähr bereitgestellt; Nutzung auf eigene Verantwortung.
  Keine Rechtsberatung.
