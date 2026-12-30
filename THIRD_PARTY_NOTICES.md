# Drittkomponenten & Lizenzen

Dieses Repository enthält **nur** den Installer, das Mock-Harness und die Doku.
Es bündelt keine Upstream-Binaries. Der Installer lädt das offizielle
OpenBoard-Linux-Release von GitHub und installiert im Container weitere
Distribution-Pakete (Debian 13).

## Laufzeit im Container

| Komponente | Version | Lizenz | Quelle |
|---|---|---|---|
| OpenBoard (Linux-Release, Rust-Core + GTK 4) | v0.3.0 (bzw. `latest`) | MIT, © 2026 igorsyrbu and OpenBoard contributors | https://github.com/igorsyrbu/openboard |
| Inter (Schriftart, im Upstream-Binary eingebettet) | InterVariable | SIL Open Font License 1.1 | im Release enthalten (`Inter-LICENSE.txt`) |
| GTK 4 (`libgtk-4-1`) | Debian 13 | LGPL-2.1-or-later | Debian-Paketquelle |
| Xvfb (`xvfb`) | Debian 13 | MIT | Debian-Paketquelle |
| x11vnc | Debian 13 | GPL-2.0-or-later | Debian-Paketquelle |
| noVNC + websockify | Debian 13 | MPL-2.0 (noVNC), Apache-2.0/BSD (websockify) | Debian-Paketquelle |
| openbox | Debian 13 | GPL-2.0-or-later | Debian-Paketquelle |
| dbus-x11 (dbus-launch) | Debian 13 | AFL-2.1/GPL-2.0+ | Debian-Paketquelle |
| fonts-dejavu-core | Debian 13 | Bitstream Vera / DejaVu (frei) | Debian-Paketquelle |
| Debian 13 (trixie) Basis-Template | 13.6 | diverse freie Lizenzen | Proxmox-Template-Repo |

## Harness-Fixtures

`harness/fixtures/s3/` enthält unveränderte Dateien des offiziellen
S3-Sync-Connector-Samples aus `igorsyrbu/openboard` (Tag `v0.3.0`,
`samples/connector/s3/`: `connector.json`, `bin/s3`, `README.md`), MIT-Lizenz,
© 2026 igorsyrbu and OpenBoard contributors – nur für die Mock-Harness-Tests.
Der Installer lädt diese Dateien zur Laufzeit vom Upstream-Repo (Tag) und
prüft für v0.3.0 die SHA-256 (`connector.json`
`9e139999…`, `bin/s3` `520ab1b5…`).

## Installer/Harness dieses Repos

MIT, siehe [LICENSE](LICENSE). Die Skripte nutzen Standardwerkzeuge von
Proxmox VE (`pct`, `pvesm`, `pveam`, `pvesh`, `qm`) und Debian (`curl`, `tar`,
`jq` optional).

## Hinweis

Die Lizenzen der im Container installierten Distribution-Pakete gelten
unverändert; die jeweiligen Copyright-/Lizenzdateien liegen unter
`/usr/share/doc/<paket>/copyright` im Container.
