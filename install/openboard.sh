#!/usr/bin/env bash
# =============================================================================
#  📋 OpenBoard – One-Click-Installer (Proxmox VE)
#  https://github.com/HatchetMan111/OpenBoard-Proxmox
#
#  OpenBoard (igorsyrbu/openboard, MIT) ist eine native Desktop-App
#  (Rust-Core + GTK-4-Fenster auf Linux) mit CLI und MCP-Server (stdio) –
#  KEIN Web-Server, kein HTTP-Port. Damit man im Browser darauf zugreifen
#  kann, läuft die App hier in einem LXC unter Xvfb/openbox und wird per
#  noVNC (x11vnc + websockify) ausgeliefert:
#
#    • Volle OpenBoard-GUI im Browser            http://<CT-IP>:8090/vnc.html
#    • openboard-CLI + MCP-Server im CT          /usr/local/bin/openboard
#      (gleicher Daten-Store; Agenten per `pct enter`/SSH oder MCP über
#       stdio, z. B. `ssh -T root@<CT-IP> openboard mcp`)
#    • Daten: /var/lib/openboard/data/OpenBoard.sqlite (+ attachments/, Backups/)
#    • Systemuser openboard, systemd-Service openboard-gui
#
#  Architektur im Container (Debian 13):
#    openboard-gui.service : Xvfb :99 + openbox + openboard
#                            + x11vnc (127.0.0.1:5900, RFB-Passwort)
#                            + websockify/noVNC (:8090)
#
#  WICHTIG / Grenzen (ehrlich):
#    • Single-User: eine Desktop-Instanz, die du im Browser fernbedienst.
#      Kein Multi-User-Webserver, keine native Mobile-App, kein PWA.
#    • noVNC ist eine Fernsteuerung des Desktop-Fensters: auf dem Handy
#      nur als skalierte Ansicht nutzbar, nicht als mobile UI.
#    • VNC-Passwort (RFB): max. 8 Zeichen wirksam – nur im LAN/VPN betreiben,
#      keine direkte Internet-Freigabe; für HTTPS/VPN Caddy/nginx/Tailscale davorsetzen.
#    • Linux-Release existiert nur für x86_64 (kein arm64).
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh)"
#
#  Mit Optionen (direkt hinter dem schließenden Anführungszeichen):
#    ... " -- --id 240 --port 8090 --vnc-password 'MeinPass8'
#
#  Update / Status / Deinstall / Debug:
#    ... " -- --update  |  ... " -- --status  |  ... " -- --uninstall --yes  |  ... " -- --debug
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen („…“) sind Absicht
set -Eeuo pipefail

# ── Defaults ────────────────────────────────────────────────────────────────
INSTALLER_VERSION="1.0.0"
APP_NAME="OpenBoard"
APP_SLUG="openboard"
RAW_URL="https://raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh"
# shellcheck disable=SC2016  # Absicht: Literal, das zum Ausgeben gedacht ist
ONE_LINER='bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh)"'

# Upstream (offizielle GitHub-Releases von igorsyrbu/openboard)
GH_OWNER="igorsyrbu"
GH_REPO="openboard"
ASSET_NAME="OpenBoard-linux-x86_64.tar.gz"
FALLBACK_TAG="v0.3.0"
PINNED_TAG="v0.3.0"
PINNED_SHA256="4b4cab5401945292ea19c77a0437173a61c655cfea36c066c004642af045cd79"
# S3-Sync-Connector (Upstream-Sample, MIT) – gepinnte Prüfsummen für v0.3.0
S3_CONNECTOR_JSON_SHA256="9e139999d8499dcd4e2291270a4c28f9cb3519fa3eea3390bfa4e9829ea6f713"
S3_CONNECTOR_SCRIPT_SHA256="520ab1b58ee89d9c9fadeba9da2b9b0a4699d9da89c49a13d045d6aef490db03"

# Container-Defaults
ID_SCAN_START=100
CT_ID="${CTID:-}"
CT_HOSTNAME="${CT_HOSTNAME:-openboard}"
CT_STORAGE="${STORAGE:-}"
TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-local}"
CT_ROOTFS="${DISK:-4}"
CT_CORES="${CPU:-2}"
CT_MEMORY="${RAM:-2048}"
CT_BRIDGE="${BRIDGE:-vmbr0}"
STATIC_IP="${STATIC_IP:-}"
GATEWAY="${GATEWAY:-}"
UNPRIV="${UNPRIV:-1}"
CT_PASSWORD="${CT_PASSWORD:-}"
VNC_PASSWORD="${VNC_PASSWORD:-}"
PORT="${PORT:-8090}"
SCREEN="${SCREEN:-1280x800}"
VERSION="${VERSION:-latest}"
DEFAULT_OS="debian"
DEFAULT_OS_VERSION="13"

# Laufzeit-Zustand
ACTION="install"
NON_INTERACTIVE=0
ASSUME_YES=0
CT_IP=""
TEMPLATE_VOLID=""
OPENBOARD_TAG=""
TARBALL_URL=""
EXPECTED_SHA256=""
TMP_DIR=""
LOG_FILE="${OPENBOARD_LOG_FILE:-/tmp/openboard-installer-$(date +%Y%m%d-%H%M%S).log}"
CURRENT_STAGE="Initialisierung"

# ── Ausgabe ─────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
    RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'; CYAN=$'\033[0;36m'; NC=$'\033[0m'; BOLD=$'\033[1m'
else
    RED=""; GREEN=""; YELLOW=""; BLUE=""; CYAN=""; NC=""; BOLD=""
fi

info()  { echo -e "${BLUE}ℹ${NC}  $1"; }
ok()    { echo -e "${GREEN}✔${NC}  $1"; }
warn()  { echo -e "${YELLOW}⚠${NC}  $1"; }
err()   { echo -e "${RED}✘${NC}  $1" >&2; }
die()   { err "$1"; exit 1; }
header() { echo -e "\n${CYAN}${BOLD}━━━ $1 ━━━${NC}"; }

cleanup() {
    if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}

on_error() {
    local ec=$1 line=$2 cmd=$3
    err "Installationsfehler – Exit-Code ${ec} in Zeile ${line}"
    err "Fehlgeschlagener Befehl: ${cmd}"
    err "Phase: ${CURRENT_STAGE} · CTID: ${CT_ID:-<noch nicht gesetzt>}"
    if [[ -f "${LOG_FILE:-}" ]]; then
        info "Letzte Logzeilen (${LOG_FILE}):"
        tail -n 25 "$LOG_FILE" | sed 's/^/    /' || true
    fi
    if [[ -n "${CT_ID:-}" ]] && pct status "$CT_ID" &>/dev/null; then
        info "Container ${CT_ID} wurde NICHT gelöscht – Inspektion: pct enter ${CT_ID}"
        info "Aufräumen: pct stop ${CT_ID} && pct destroy ${CT_ID} --purge"
    fi
    info "Vollständiges Log: ${LOG_FILE}"
    info "Neu ausführen mit vollem bash -x-Trace:"
    echo "    ${ONE_LINER} -- --debug"
    exit "$ec"
}

usage() {
    cat <<EOF
${APP_NAME}-Installer für Proxmox VE (One-Liner, Community-Scripts-Stil)

Aufruf auf dem Proxmox-Host als root:
  ${ONE_LINER}

Optionen (hinter dem schließenden Anführungszeichen, gern mit --):
  --id ID              Container-ID (Default: nächste freie / vorhandener CT)
  --hostname NAME      Container-Hostname (Default: ${APP_SLUG})
  --cores N            vCPUs (Default: ${CT_CORES})
  --memory MB          RAM in MB (Default: ${CT_MEMORY})
  --rootfs GB          Disk in GB (Default: ${CT_ROOTFS})
  --storage NAME       Storage explizit (Default: automatisch, Thin-Pool mit Reserve)
  --template-storage S Template-Storage (Default: ${TEMPLATE_STORAGE})
  --bridge NAME        Netzwerk-Bridge (Default: ${CT_BRIDGE})
  --ip CIDR            Statische IP, z. B. 192.168.1.50/24 (Default: DHCP)
  --gateway IP         Gateway bei statischer IP
  --port PORT          noVNC-Port im Browser (Default: ${PORT})
  --screen WxH         Virtueller Bildschirm (Default: ${SCREEN})
  --vnc-password PW    VNC-Passwort (6–8 Zeichen; leer = interaktiv/generiert)
  --version VER        OpenBoard-Version, z. B. 0.3.0 (Default: latest)
  --password PW        Root-Passwort des Containers (leer = interaktiv/generiert)
  --update             Vorhandene Installation aktualisieren (Daten bleiben)
  --status             Zustand der Installation anzeigen
  --uninstall          Container inkl. Daten entfernen (non-interactive: --yes)
  --yes, -y            Rückfragen automatisch mit ja beantworten
  --non-interactive    Keine Rückfragen, Defaults + Umgebungsvariablen nutzen
  --debug              Bash-Trace (set -x) für vollständige Fehlersuche
  -h, --help           Diese Hilfe

Umgebungsvariablen:
  CTID CT_HOSTNAME CPU RAM DISK STORAGE TEMPLATE_STORAGE BRIDGE STATIC_IP
  GATEWAY UNPRIV CT_PASSWORD VNC_PASSWORD PORT SCREEN VERSION

Beispiele:
  ${ONE_LINER} -- --non-interactive
  CTID=240 CPU=2 RAM=2048 DISK=4 PORT=8090 \\\\
    ${ONE_LINER} -- --non-interactive
  ${ONE_LINER} -- --update
  ${ONE_LINER} -- --status
  ${ONE_LINER} -- --uninstall --yes
EOF
}

# ── Argumente ───────────────────────────────────────────────────────────────
# `bash -c "$(wget …)" --id 150` setzt $0 auf "--id" (und $1 auf "150") –
# `bash -c "$(wget …)" -- --update` setzt $0 auf "--" und $1 auf "--update".
# Copy-Paste kann ein überzähliges Anführungszeichen hinterlassen.
parse_args() {
    local -a args=()
    if [[ "$0" == -* && "$0" != "--" ]]; then
        args=("$0")
    fi
    args+=("$@")

    local i=0 n=${#args[@]} arg val has_val
    while ((i < n)); do
        arg="${args[$i]}"
        val=""
        has_val=0
        case "$arg" in
            ""|"--"|"\""|"'") i=$((i + 1)); continue ;;
        esac
        if [[ "$arg" == --*=* ]]; then
            val="${arg#*=}"
            arg="${arg%%=*}"
            has_val=1
        fi
        case "$arg" in
            --update)          ACTION="update" ;;
            --status)          ACTION="status" ;;
            --uninstall)       ACTION="uninstall" ;;
            --yes|-y)          ASSUME_YES=1 ;;
            --debug|-x)        set -x ;;
            --non-interactive) NON_INTERACTIVE=1 ;;
            -h|--help)         usage; exit 0 ;;
            --id|--hostname|--cores|--memory|--rootfs|--storage|--template-storage|\
            --bridge|--ip|--gateway|--port|--screen|--vnc-password|--version|--password)
                if ((!has_val)); then
                    if ((i + 1 < n)); then
                        i=$((i + 1))
                        val="${args[$i]}"
                    else
                        err "Wert fehlt für ${arg}"
                        exit 1
                    fi
                fi
                case "$arg" in
                    --id)               CT_ID="$val" ;;
                    --hostname)         CT_HOSTNAME="$val" ;;
                    --cores)            CT_CORES="$val" ;;
                    --memory)           CT_MEMORY="$val" ;;
                    --rootfs)           CT_ROOTFS="$val" ;;
                    --storage)          CT_STORAGE="$val" ;;
                    --template-storage) TEMPLATE_STORAGE="$val" ;;
                    --bridge)           CT_BRIDGE="$val" ;;
                    --ip)               STATIC_IP="$val" ;;
                    --gateway)          GATEWAY="$val" ;;
                    --port)             PORT="$val" ;;
                    --screen)           SCREEN="$val" ;;
                    --vnc-password)     VNC_PASSWORD="$val" ;;
                    --version)          VERSION="$val" ;;
                    --password)         CT_PASSWORD="$val" ;;
                esac
                ;;
            *)
                err "Unbekannte Option: ${arg}"
                usage
                exit 1
                ;;
        esac
        i=$((i + 1))
    done
}

require_root() {
    [[ ${EUID:-$(id -u)} -eq 0 ]] || {
        err "Bitte als root ausführen (Proxmox-Shell oder sudo -i)."
        exit 1
    }
    command -v pct >/dev/null 2>&1 || {
        err "pct nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
        exit 1
    }
    command -v pvesh >/dev/null 2>&1 || {
        err "pvesh nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
        exit 1
    }
}

# ── Interaktion ─────────────────────────────────────────────────────────────
ask() { # <prompt> <default> <zielvariable>
    local prompt=$1 default=$2 __var=$3 answer=""
    if ((NON_INTERACTIVE)); then
        printf -v "$__var" '%s' "$default"
        return
    fi
    if [[ -n "$default" ]]; then
        read -erp "${prompt} [${default}]: " answer
    else
        read -erp "${prompt}: " answer
    fi
    printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # <prompt> <default: y|n>
    local prompt=$1 default=${2:-n} answer=""
    if ((NON_INTERACTIVE)); then
        [[ "$default" == "y" ]]
        return
    fi
    read -r -p "${prompt} [j/N]: " answer
    answer=${answer:-$default}
    [[ "$answer" =~ ^[jJyY]$ ]]
}

gen_password() {
    openssl rand -hex 12 2>/dev/null || printf '%s%s' "$(date +%s%N)" "$RANDOM" | sha256sum | cut -c1-24
}

# VNC/RFB nutzt maximal 8 Zeichen wirksam (Protokoll-Limit).
gen_vnc_password() {
    openssl rand -hex 4 2>/dev/null || printf '%s' "$(date +%s%N)" | sha256sum | cut -c1-8
}

# Root-Passwort verdeckt abfragen (leer = automatisch generieren).
ask_password() { # <prompt> <zielvariable>
    local prompt=$1 __var=$2 p1="" p2=""
    if ((NON_INTERACTIVE)); then
        return 0
    fi
    while true; do
        read -rsp "${prompt} (leer = automatisch generieren): " p1; echo
        if [[ -z "$p1" ]]; then
            printf -v "$__var" ''
            return 0
        fi
        if ((${#p1} < 12)); then
            warn "Mindestens 12 Zeichen."
            continue
        fi
        read -rsp "Passwort wiederholen: " p2; echo
        if [[ "$p1" == "$p2" ]]; then
            printf -v "$__var" '%s' "$p1"
            return 0
        fi
        warn "Passwörter stimmen nicht überein."
    done
}

# VNC-Passwort verdeckt abfragen (6–8 Zeichen; leer = generieren).
ask_vnc_password() {
    local p1="" p2=""
    if ((NON_INTERACTIVE)); then
        return 0
    fi
    info "VNC-Passwort schützt noVNC (Fernsteuerung der App). RFB-Limit: 8 Zeichen."
    while true; do
        read -rsp "VNC-Passwort (6–8 Zeichen, leer = automatisch generieren): " p1; echo
        if [[ -z "$p1" ]]; then
            VNC_PASSWORD=""
            return 0
        fi
        if ((${#p1} < 6)); then
            warn "Mindestens 6 Zeichen."
            continue
        fi
        if ((${#p1} > 8)); then
            warn "Maximal 8 Zeichen (VNC-Limit)."
            continue
        fi
        read -rsp "VNC-Passwort wiederholen: " p2; echo
        if [[ "$p1" == "$p2" ]]; then
            VNC_PASSWORD="$p1"
            return 0
        fi
        warn "Passwörter stimmen nicht überein."
    done
}

# ── Validierung ─────────────────────────────────────────────────────────────
validate_port() {
    local p="$1"
    [[ "$p" =~ ^[0-9]+$ ]] || { err "Port muss numerisch sein: ${p}"; return 1; }
    ((p >= 1024 && p <= 65535)) || { err "Port muss zwischen 1024 und 65535 liegen: ${p}"; return 1; }
    ((p != 5900)) || { err "Port 5900 ist intern für x11vnc reserviert – anderen Port wählen."; return 1; }
    return 0
}

validate_vnc_password() {
    local p="${VNC_PASSWORD:-}"
    [[ -z "$p" ]] && return 0
    if ((${#p} < 6 || ${#p} > 8)); then
        err "VNC-Passwort muss 6–8 Zeichen lang sein (RFB-Limit: 8 Zeichen)."
        return 1
    fi
    case "$p" in
        *[[:space:]]*|*\"*|*\'*|*\\*)
            err "VNC-Passwort: keine Leerzeichen, Anführungszeichen oder Backslashes."
            return 1
            ;;
    esac
    return 0
}

validate_options() {
    local name
    name="$CT_HOSTNAME"
    [[ "$name" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || {
        err "Hostname '${name}' ist ungültig (klein, [a-z0-9-], max. 63 Zeichen)."
        return 1
    }
    [[ "$CT_CORES" =~ ^[0-9]+$ ]] && ((CT_CORES >= 1 && CT_CORES <= 64)) || {
        err "CPU-Kerne müssen zwischen 1 und 64 liegen: ${CT_CORES}"
        return 1
    }
    [[ "$CT_MEMORY" =~ ^[0-9]+$ ]] && ((CT_MEMORY >= 512 && CT_MEMORY <= 65536)) || {
        err "RAM muss zwischen 512 und 65536 MB liegen: ${CT_MEMORY}"
        return 1
    }
    [[ "$CT_ROOTFS" =~ ^[0-9]+$ ]] && ((CT_ROOTFS >= 2 && CT_ROOTFS <= 512)) || {
        err "Disk muss zwischen 2 und 512 GB liegen: ${CT_ROOTFS}"
        return 1
    }
    [[ "$UNPRIV" == "0" || "$UNPRIV" == "1" ]] || {
        err "UNPRIV muss 0 oder 1 sein."
        return 1
    }
    [[ -n "$CT_BRIDGE" ]] || { err "Bridge darf nicht leer sein."; return 1; }
    validate_port "$PORT" || return 1
    validate_vnc_password || return 1
    [[ "$SCREEN" =~ ^[0-9]{3,5}x[0-9]{3,5}$ ]] || {
        err "Screen muss das Format BREITExHÖHE haben, z. B. 1280x800: ${SCREEN}"
        return 1
    }
    if [[ "$VERSION" != "latest" && ! "$VERSION" =~ ^v?[0-9][0-9A-Za-z._-]*$ ]]; then
        err "Ungültige Version: ${VERSION} (z. B. 0.3.0 oder latest)"
        return 1
    fi
    if [[ -n "$STATIC_IP" ]]; then
        [[ "$STATIC_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] || {
            err "Statische IP muss CIDR sein, z. B. 192.168.1.50/24: ${STATIC_IP}"
            return 1
        }
        if [[ -n "$GATEWAY" ]]; then
            [[ "$GATEWAY" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || {
                err "Gateway muss eine IPv4-Adresse sein: ${GATEWAY}"
                return 1
            }
        fi
    fi
    return 0
}

validate_ctid() {
    local id=$1
    [[ "$id" =~ ^[0-9]+$ ]] || { err "CTID muss numerisch sein."; return 1; }
    ((id >= 100 && id <= 999999999)) || {
        err "CTID muss zwischen 100 und 999999999 liegen."
        return 1
    }
    if pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; then
        err "ID ${id} ist bereits belegt (CT oder VM)."
        return 1
    fi
    return 0
}

next_free_id() {
    local id
    id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
    [[ "$id" =~ ^[0-9]+$ ]] || id="$ID_SCAN_START"
    while pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; do
        id=$((id + 1))
    done
    printf '%s\n' "$id"
}

# SIGPIPE-sicher (kein `pct status | grep -q` unter pipefail).
container_running() {
    local st
    st=$(pct status "$CT_ID" 2>/dev/null) || return 1
    [[ "$st" == *running* ]]
}

find_ct_by_hostname() {
    local name="$1" id=""
    id=$(pct list 2>/dev/null | LC_ALL=C awk -v n="$name" '
        NR > 1 { for (i = 2; i <= NF; i++) if ($i == n) { print $1; exit } }') || true
    [[ -n "$id" ]] && printf '%s\n' "$id"
    return 0
}

resolve_existing_ctid() {
    if [[ -n "$CT_ID" ]]; then
        return 0
    fi
    local id=""
    id=$(find_ct_by_hostname "$CT_HOSTNAME")
    if [[ -n "$id" ]]; then
        CT_ID="$id"
        info "Container ${CT_ID} (${CT_HOSTNAME}) automatisch gefunden"
        return 0
    fi
    if ((NON_INTERACTIVE)); then
        err "Kein Container '${CT_HOSTNAME}' gefunden – CTID=<id> oder --id setzen."
        exit 1
    fi
    ask "Container-ID der bestehenden Installation" "" CT_ID
    [[ -n "$CT_ID" ]] || { err "Keine Container-ID angegeben."; exit 1; }
}

# ── Version vom offiziellen Upstream-Release ────────────────────────────────
resolve_version() {
    CURRENT_STAGE="Version ermitteln"
    local api="" tag="" digest="" url_ver=""
    if [[ "$VERSION" == "latest" ]]; then
        api=$(curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/${GH_OWNER}/${GH_REPO}/releases/latest" 2>/dev/null || true)
        if command -v jq >/dev/null 2>&1 && [[ -n "$api" ]]; then
            tag=$(printf '%s' "$api" | jq -r '.tag_name // empty' 2>/dev/null || true)
            digest=$(printf '%s' "$api" | jq -r --arg n "$ASSET_NAME" \
                '.assets[]? | select(.name == $n) | .digest // empty' 2>/dev/null || true)
        elif [[ -n "$api" ]]; then
            tag=$(printf '%s' "$api" | tr -d '\n' \
                | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' \
                | head -n1 | sed -E 's/.*"([^"]+)"$/\1/' || true)
        fi
        if [[ -z "$tag" || "$tag" == "null" ]]; then
            tag="$FALLBACK_TAG"
            warn "GitHub-API nicht erreichbar oder ohne tag_name – nutze Fallback ${tag}."
        fi
        OPENBOARD_TAG="$tag"
        TARBALL_URL="https://github.com/${GH_OWNER}/${GH_REPO}/releases/download/${OPENBOARD_TAG}/${ASSET_NAME}"
    else
        OPENBOARD_TAG="v${VERSION#v}"
        url_ver="${OPENBOARD_TAG#v}"
        api=$(curl -fsSL --max-time 20 -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/${GH_OWNER}/${GH_REPO}/releases/tags/${OPENBOARD_TAG}" 2>/dev/null || true)
        if command -v jq >/dev/null 2>&1 && [[ -n "$api" ]]; then
            digest=$(printf '%s' "$api" | jq -r --arg n "OpenBoard-${url_ver}-linux-x86_64.tar.gz" \
                '.assets[]? | select(.name == $n) | .digest // empty' 2>/dev/null || true)
            [[ -n "$digest" ]] || digest=$(printf '%s' "$api" | jq -r --arg n "$ASSET_NAME" \
                '.assets[]? | select(.name == $n) | .digest // empty' 2>/dev/null || true)
        fi
        TARBALL_URL="https://github.com/${GH_OWNER}/${GH_REPO}/releases/download/${OPENBOARD_TAG}/OpenBoard-${url_ver}-linux-x86_64.tar.gz"
    fi

    EXPECTED_SHA256="${digest#sha256:}"
    if [[ -z "$EXPECTED_SHA256" && "$OPENBOARD_TAG" == "$PINNED_TAG" ]]; then
        EXPECTED_SHA256="$PINNED_SHA256"
    fi
    if [[ -z "$EXPECTED_SHA256" ]]; then
        err "Keine SHA256-Prüfsumme für ${OPENBOARD_TAG} ermittelbar (GitHub-API nicht erreichbar oder Asset ohne digest)."
        err "Ohne Prüfsumme wird nichts heruntergeladen – später erneut versuchen oder eine bekannte Version (--version ${PINNED_TAG#v}) nutzen."
        exit 1
    fi
    ok "Version: ${OPENBOARD_TAG} (SHA256 ${EXPECTED_SHA256:0:12}…)"
    info "Tarball: ${TARBALL_URL}"
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
pvesm_rows() {
    pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
        NR == 1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
        $3 != "active" { next }
        {
            total = $4
            avail = $(NF - 1)
            div = kib ? 1048576 : 1073741824
            printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
        }'
}

select_storage() {
    CURRENT_STAGE="Storage-Wahl"
    local rows row name type total_gb avail_gb
    rows=$(pvesm_rows)
    if [[ -n "$CT_STORAGE" ]]; then
        row=$(printf '%s\n' "$rows" | LC_ALL=C awk -v n="$CT_STORAGE" '$1 == n { print; exit }')
        [[ -n "$row" ]] || {
            err "Storage '${CT_STORAGE}' existiert nicht, ist inaktiv oder unterstützt kein rootdir."
            exit 1
        }
        warn "Storage '${CT_STORAGE}' explizit vorgegeben – Platz/Reserve selbst geprüft?"
        return
    fi

    local thin_pick="" thin_pick_avail="" other_pick="" other_pick_avail=""
    local reserve_gb fits
    while read -r name type total_gb avail_gb; do
        [[ -n "${name:-}" ]] || continue
        case "$type" in
            lvmthin|zfspool|btrfs)
                # Thin-Pool nur wählen, wenn nach der Disk mind. 25 % (min. 5 GB) frei bleiben.
                reserve_gb=$(LC_ALL=C awk -v t="$total_gb" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
                fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_ROOTFS" -v r="$reserve_gb" \
                    'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
                if ((fits)) && [[ -z "$thin_pick" ]]; then
                    thin_pick="$name"; thin_pick_avail="$avail_gb"
                fi
                ;;
            dir|lvm)
                fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_ROOTFS" \
                    'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
                if ((fits)) && [[ -z "$other_pick" ]]; then
                    other_pick="$name"; other_pick_avail="$avail_gb"
                fi
                ;;
        esac
    done <<< "$rows"

    if [[ -n "$thin_pick" ]]; then
        CT_STORAGE="$thin_pick"
        info "Storage automatisch gewählt: ${CT_STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
    elif [[ -n "$other_pick" ]]; then
        CT_STORAGE="$other_pick"
        info "Storage automatisch gewählt: ${CT_STORAGE} (${other_pick_avail} GB frei)"
        info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve – daher ${CT_STORAGE}."
    else
        err "Kein Storage hat genug freien Platz für ${CT_ROOTFS} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve)."
        info "pvesm status prüfen, aufräumen, kleineres --rootfs wählen oder STORAGE explizit setzen."
        exit 1
    fi
}

# ── Template ────────────────────────────────────────────────────────────────
select_template() {
    CURRENT_STAGE="Template"
    info "Aktualisiere Template-Liste (pveam update)"
    pveam update >/dev/null || warn "pveam update fehlgeschlagen – nutze vorhandene Liste"

    local arch tpl tpl_storage
    arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
    tpl=$(pveam available --section system 2>/dev/null \
        | LC_ALL=C awk -v p="^${DEFAULT_OS}-${DEFAULT_OS_VERSION}-standard_" -v a="_${arch}.tar" \
            '$2 ~ p && index($2, a) { print $2 }' \
        | sort -V | tail -n1)
    [[ -n "$tpl" ]] || {
        err "Kein Template ${DEFAULT_OS}-${DEFAULT_OS_VERSION}-standard (${arch}) verfügbar."
        exit 1
    }

    tpl_storage="${TEMPLATE_STORAGE:-local}"
    info "Lade Template ${tpl} nach ${tpl_storage}"
    pveam download "$tpl_storage" "$tpl" >/dev/null 2>&1 || true

    TEMPLATE_VOLID=$(pveam list "$tpl_storage" 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
        {
            line = $0
            sub(/^.*\//, "", line)
            sub(/[[:space:]].*$/, "", line)
            if (line == b) { print $1; exit }
        }') || true
    if [[ -z "$TEMPLATE_VOLID" ]]; then
        err "Template ${tpl} wurde nicht in '${tpl_storage}' gefunden (pveam list ${tpl_storage})."
        exit 1
    fi
    ok "Template: ${TEMPLATE_VOLID}"
}

# ── Container ───────────────────────────────────────────────────────────────
create_container() {
    CURRENT_STAGE="Container-Erstellung"
    local net="name=eth0,bridge=${CT_BRIDGE}"
    if [[ -n "$STATIC_IP" ]]; then
        net+=",ip=${STATIC_IP}"
        [[ -n "$GATEWAY" ]] && net+=",gw=${GATEWAY}"
    else
        net+=",ip=dhcp"
    fi

    local -a args=(
        "$CT_ID" "$TEMPLATE_VOLID"
        --hostname "$CT_HOSTNAME"
        --cores "$CT_CORES"
        --memory "$CT_MEMORY"
        --swap "$CT_MEMORY"
        --rootfs "${CT_STORAGE}:${CT_ROOTFS}"
        --net0 "$net"
        --unprivileged "$UNPRIV"
        --features "nesting=1,keyctl=1"
        --onboot 1
        --start 1
        --description "OpenBoard - https://github.com/igorsyrbu/openboard"
    )
    [[ -n "$CT_PASSWORD" ]] && args+=(--password "$CT_PASSWORD")

    info "Erstelle Container ${CT_ID}: ${CT_CORES} vCPU, ${CT_MEMORY} MB RAM, ${CT_ROOTFS} GB Disk, ${CT_STORAGE}"
    pct create "${args[@]}"
    # PVE 9 setzt onboot nicht zuverlässig aus --onboot → explizit setzen und prüfen.
    pct set "$CT_ID" --onboot 1 >/dev/null
    local onboot
    onboot=$(pct config "$CT_ID" 2>/dev/null | LC_ALL=C awk -F': ' '/^onboot/ { print $2; exit }') || true
    [[ "$onboot" == "1" ]] || die "onboot konnte nicht auf 1 gesetzt werden (ist: ${onboot:-leer})."
    ok "Container ${CT_ID} erstellt und gestartet (onboot=1)"
}

wait_for_container() {
    CURRENT_STAGE="Container-Start"
    local i st
    for ((i = 1; i <= 60; i++)); do
        st=$(pct status "$CT_ID" 2>/dev/null || true)
        [[ "$st" == *running* ]] && break
        sleep 1
    done
    container_running || {
        err "Container ${CT_ID} läuft nach 60 s nicht."
        exit 1
    }

    for ((i = 1; i <= 90; i++)); do
        CT_IP=$(pct exec "$CT_ID" -- ip -4 -o addr show dev eth0 2>/dev/null \
            | awk '{ print $4 }' | cut -d/ -f1 | head -n1 || true)
        [[ -n "$CT_IP" ]] && break
        sleep 1
    done
    if [[ -z "$CT_IP" ]]; then
        err "Container ${CT_ID} hat keine IPv4-Adresse erhalten."
        pct exec "$CT_ID" -- ip addr || true
        exit 1
    fi
    ok "Container-IP: ${CT_IP}"
}

# ── In-Container-Setup (idempotent) ─────────────────────────────────────────
# ACHTUNG: QUOTETER Heredoc ('INNEREOF') – nichts wird vom HOST-Script expandiert.
# Alle Werte kommen als Umgebungsvariablen via `pct exec -- env …` in den Container.
write_inner_script() {
    cat > "$TMP_DIR/setup-inner.sh" <<'INNEREOF'
#!/usr/bin/env bash
# =============================================================================
# OpenBoard In-Container-Setup (idempotent – safe für Update & Re-Run)
# Variablen via env: PORT, OPENBOARD_VERSION, OPENBOARD_TARBALL_URL,
#                    EXPECTED_SHA256, S3_CONNECTOR_JSON_SHA256,
#                    S3_CONNECTOR_SCRIPT_SHA256, VNC_PASSWORD (leer = vorhandenes
#                    behalten), SCREEN, NOVNC_DIR
# =============================================================================
set -Eeuo pipefail
trap 'echo "✘ Setup-Fehler: exit $? in Zeile $LINENO: $BASH_COMMAND" >&2' ERR
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
export PATH="${PATH:-/usr/bin:/bin}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

err(){ echo "✘ $1" >&2; }
warn(){ echo "⚠  $1" >&2; }
die(){ err "$1"; exit 1; }

: "${PORT:?PORT fehlt (env)}"
: "${OPENBOARD_VERSION:?OPENBOARD_VERSION fehlt (env)}"
: "${OPENBOARD_TARBALL_URL:?OPENBOARD_TARBALL_URL fehlt (env)}"
: "${EXPECTED_SHA256:?EXPECTED_SHA256 fehlt (env)}"

APP_USER="openboard"
APP_ROOT="/opt/openboard"
DATA_HOME="/var/lib/openboard"
DATA_DIR="${DATA_HOME}/data"
SERVICE="openboard-gui"
NOVNC_DIR="${NOVNC_DIR:-/usr/share/novnc}"
SCREEN="${SCREEN:-1280x800}"

apt_retry() {
    local n
    for n in 1 2 3 4 5; do
        if "$@"; then
            return 0
        fi
        echo "apt-Versuch ${n} fehlgeschlagen (evtl. Lock) – warte 10 s" >&2
        sleep 10
    done
    return 1
}

echo ">>> Pakete installieren (GTK 4, Xvfb, x11vnc, noVNC, openbox) ..."
apt_retry apt-get update -qq -o Acquire::Retries=3 >/dev/null
apt_retry apt-get install -y -qq -o Acquire::Retries=3 \
    ca-certificates curl xvfb x11vnc novnc websockify openbox x11-utils \
    dbus-x11 libgtk-4-1 fonts-dejavu-core procps python3 >/dev/null
apt-get check >/dev/null
for bin in Xvfb x11vnc websockify openbox xdpyinfo dbus-launch pgrep; do
    command -v "$bin" >/dev/null 2>&1 || die "$bin fehlt nach apt-Installation."
done
dpkg -s libgtk-4-1 >/dev/null 2>&1 || die "libgtk-4-1 fehlt nach apt-Installation."
echo "    Pakete OK (GTK 4: $(dpkg-query -W -f='${Version}' libgtk-4-1 2>/dev/null || echo '?'))"

if [ -z "${NOVNC_DIR:-}" ] || [ ! -f "${NOVNC_DIR}/vnc.html" ]; then
    NOVNC_DIR=$(dpkg -L novnc 2>/dev/null | grep -m1 '/vnc.html$' | xargs -r dirname)
fi
if [ -z "${NOVNC_DIR:-}" ] || [ ! -f "${NOVNC_DIR}/vnc.html" ]; then
    die "noVNC-Webroot nicht gefunden (Paket novnc installiert?)."
fi
echo "    noVNC-Webroot: ${NOVNC_DIR}"

echo ">>> Systemuser ${APP_USER} und Datenverzeichnis ..."
if ! id -u "$APP_USER" >/dev/null 2>&1; then
    useradd --system --create-home --home-dir "$DATA_HOME" --shell /usr/sbin/nologin "$APP_USER"
fi
mkdir -p "$APP_ROOT" "$DATA_DIR" "${DATA_HOME}/.run"
chown -R "${APP_USER}:${APP_USER}" "$DATA_HOME"
chmod 700 "$DATA_HOME" "$DATA_DIR" "${DATA_HOME}/.run"

echo ">>> OpenBoard ${OPENBOARD_VERSION} herunterladen ..."
rm -f /tmp/openboard.tar.gz
curl -fsSL --retry 3 --retry-delay 2 --max-time 180 "$OPENBOARD_TARBALL_URL" -o /tmp/openboard.tar.gz
GOT_SHA256=$(sha256sum /tmp/openboard.tar.gz | awk '{print $1}')
if [ "$GOT_SHA256" != "$EXPECTED_SHA256" ]; then
    rm -f /tmp/openboard.tar.gz
    die "SHA256-Prüfsumme stimmt nicht (erwartet ${EXPECTED_SHA256}, erhalten ${GOT_SHA256}). Download verworfen."
fi
echo "    SHA256 OK (${GOT_SHA256})."

echo ">>> Entpacken nach ${APP_ROOT} ..."
rm -rf "${APP_ROOT}.new"
mkdir -p "${APP_ROOT}.new"
tar -xzf /tmp/openboard.tar.gz -C "${APP_ROOT}.new" --strip-components=1
if [ ! -x "${APP_ROOT}.new/openboard" ]; then
    die "openboard-Executable fehlt im Tarball."
fi
rm -f "${APP_ROOT}.new/install.sh"
# Laufende Instanz stoppen, damit die neue Binary sauber ersetzt wird.
systemctl stop "$SERVICE" >/dev/null 2>&1 || true
rm -rf "$APP_ROOT"
mv "${APP_ROOT}.new" "$APP_ROOT"
chown -R "root:root" "$APP_ROOT"
chmod 0755 "$APP_ROOT" "$APP_ROOT/openboard"
chmod 0644 "$APP_ROOT"/*.png "$APP_ROOT"/*LICENSE* 2>/dev/null || true
printf '%s\n' "$OPENBOARD_VERSION" > "$APP_ROOT/VERSION"
chmod 0644 "$APP_ROOT/VERSION"
rm -f /tmp/openboard.tar.gz

echo ">>> CLI/MCP-Wrapper /usr/local/bin/openboard ..."
cat > /usr/local/bin/openboard <<'WRAPEOF'
#!/bin/sh
# OpenBoard CLI/MCP-Wrapper – nutzt standardmäßig den gemeinsamen Store des
# Containers und läuft als root als Dienstuser (gleiche Dateirechte für WAL).
# Ein explizites --store oder OPENBOARD_STORE bleibt unverändert.
REAL=/opt/openboard/openboard
DEFAULT_STORE=/var/lib/openboard/data/OpenBoard.sqlite
for a in "$@"; do
    if [ "$a" = "--store" ]; then
        exec "$REAL" "$@"
    fi
done
if [ -z "${OPENBOARD_STORE:-}" ]; then
    OPENBOARD_STORE="$DEFAULT_STORE"
    export OPENBOARD_STORE
fi
if [ "$(id -u)" = "0" ] && [ "$OPENBOARD_STORE" = "$DEFAULT_STORE" ] && [ -x /usr/sbin/runuser ]; then
    exec /usr/sbin/runuser -u openboard -- "$REAL" "$@"
fi
exec "$REAL" "$@"
WRAPEOF
chmod 0755 /usr/local/bin/openboard
# `pct exec` (lxc-attach) nutzt einen minimalen PATH ohne /usr/local/bin –
# darum zusaetzlich ein Symlink in /usr/bin.
ln -sf /usr/local/bin/openboard /usr/bin/openboard

echo ">>> S3-Sync-Connector (Upstream-Sample, optional) ..."
CONN_DIR="${APP_ROOT}/connectors/s3"
CONN_BASE="https://raw.githubusercontent.com/igorsyrbu/openboard/${OPENBOARD_VERSION}/samples/connector/s3"
rm -rf "${APP_ROOT}/connectors"
mkdir -p "${CONN_DIR}/bin"
if curl -fsSL --retry 2 --max-time 30 "${CONN_BASE}/connector.json" -o "${CONN_DIR}/connector.json" \
    && curl -fsSL --retry 2 --max-time 30 "${CONN_BASE}/bin/s3" -o "${CONN_DIR}/bin/s3"; then
    curl -fsSL --retry 2 --max-time 30 "${CONN_BASE}/README.md" -o "${CONN_DIR}/README.md" 2>/dev/null || true
    chmod 0755 "${CONN_DIR}/bin/s3"
    chmod 0644 "${CONN_DIR}/connector.json"
    [ -f "${CONN_DIR}/README.md" ] && chmod 0644 "${CONN_DIR}/README.md" || true
    chown -R root:root "${APP_ROOT}/connectors"
    if [ "${OPENBOARD_VERSION}" = "v0.3.0" ] && [ -n "${S3_CONNECTOR_JSON_SHA256:-}" ] \
        && [ -n "${S3_CONNECTOR_SCRIPT_SHA256:-}" ]; then
        GOT_JSON=$(sha256sum "${CONN_DIR}/connector.json" | awk '{print $1}')
        GOT_SCRIPT=$(sha256sum "${CONN_DIR}/bin/s3" | awk '{print $1}')
        if [ "${GOT_JSON}" != "${S3_CONNECTOR_JSON_SHA256}" ] || [ "${GOT_SCRIPT}" != "${S3_CONNECTOR_SCRIPT_SHA256}" ]; then
            rm -rf "${APP_ROOT}/connectors"
            die "S3-Sync-Connector: SHA256-Prüfsumme stimmt nicht – Download verworfen."
        fi
        echo "    SHA256 OK (connector.json, bin/s3)."
    elif [ "${OPENBOARD_VERSION}" = "v0.3.0" ]; then
        warn "S3-Sync-Connector: keine Prüfsumme übergeben – Integrität ungeprüft."
    else
        warn "S3-Sync-Connector: keine gepinnte Prüfsumme für ${OPENBOARD_VERSION} – Integrität ungeprüft."
    fi
    echo "    S3-Sync-Connector bereit: ${CONN_DIR}"
else
    rm -rf "${APP_ROOT}/connectors"
    warn "S3-Sync-Connector konnte nicht geladen werden (optional – Installation läuft weiter)."
fi

echo ">>> VNC-Passwort ..."
VNC_PASSFILE="${DATA_HOME}/.vncpass"
if [ -n "${VNC_PASSWORD:-}" ]; then
    umask 077
    x11vnc -storepasswd "$VNC_PASSWORD" "$VNC_PASSFILE" >/dev/null 2>&1 \
        || die "x11vnc-Passwortdatei konnte nicht erzeugt werden."
    umask 022
    chown "${APP_USER}:${APP_USER}" "$VNC_PASSFILE"
    chmod 600 "$VNC_PASSFILE"
    echo "    VNC-Passwort gesetzt."
elif [ -f "$VNC_PASSFILE" ]; then
    echo "    Vorhandenes VNC-Passwort bleibt erhalten."
else
    die "Kein VNC-Passwort vorhanden und VNC_PASSWORD leer – Neuinstallation abbrechen."
fi

echo ">>> GUI-Startskript (Xvfb + openbox + App + x11vnc + noVNC) ..."
mkdir -p "${APP_ROOT}/bin"
cat > "${APP_ROOT}/bin/openboard-gui.sh" <<'GUIEOF'
#!/usr/bin/env bash
# Startet die OpenBoard-GTK-App unter Xvfb und liefert den Bildschirm per
# noVNC (x11vnc + websockify) im Browser aus. Läuft als systemd-Service
# openboard-gui; beendet beim Stop alle Kinder.
set -uo pipefail
export HOME=/var/lib/openboard
export OPENBOARD_STORE=/var/lib/openboard/data/OpenBoard.sqlite
export XDG_RUNTIME_DIR=/var/lib/openboard/.run
export DISPLAY=:99
export GSK_RENDERER=cairo
export LANG=C.UTF-8
LOG="${HOME}/openboard-gui.log"
PIDS=()
cleanup() {
    local p
    for p in "${PIDS[@]:-}"; do
        kill "$p" 2>/dev/null || true
    done
    if [ -n "${DBUS_SESSION_BUS_PID:-}" ]; then
        kill "$DBUS_SESSION_BUS_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

: "${NOVNC_DIR:?NOVNC_DIR fehlt}"
: "${GUI_PORT:?GUI_PORT fehlt}"
GUI_SCREEN="${GUI_SCREEN:-1280x800}"

mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true

# Session-D-Bus für GIO/GTK (optional – Fehler sind nicht fatal).
if command -v dbus-launch >/dev/null 2>&1; then
    eval "$(dbus-launch --sh-syntax 2>/dev/null || true)"
fi

Xvfb :99 -screen 0 "${GUI_SCREEN}x24" -ac +extension GLX +render -noreset >>"$LOG" 2>&1 &
PIDS+=($!)
for _ in $(seq 1 30); do
    xdpyinfo -display :99 >/dev/null 2>&1 && break
    sleep 0.5
done
xdpyinfo -display :99 >/dev/null 2>&1 || { echo "Xvfb startet nicht:"; tail -n 20 "$LOG"; exit 1; }

command -v openbox >/dev/null 2>&1 && { openbox >>"$LOG" 2>&1 & PIDS+=($!); }

/opt/openboard/openboard >>"$LOG" 2>&1 &
PIDS+=($!)

x11vnc -display :99 -forever -shared -localhost -rfbauth /var/lib/openboard/.vncpass \
    -rfbport 5900 -quiet >>"$LOG" 2>&1 &
PIDS+=($!)
sleep 1

# websockify bleibt im Vordergrund – systemd überwacht genau diesen Prozess.
exec websockify --web="$NOVNC_DIR" "$GUI_PORT" 127.0.0.1:5900
GUIEOF
chmod 0755 "${APP_ROOT}/bin/openboard-gui.sh"

echo ">>> systemd-Service ${SERVICE} installieren ..."
cat > "/etc/systemd/system/${SERVICE}.service" <<UNITEOF
[Unit]
Description=OpenBoard - project board GUI in the browser (Xvfb + noVNC)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${APP_USER}
Group=${APP_USER}
Environment=NOVNC_DIR=${NOVNC_DIR}
Environment=GUI_PORT=${PORT}
Environment=GUI_SCREEN=${SCREEN}
ExecStart=${APP_ROOT}/bin/openboard-gui.sh
Restart=always
RestartSec=5
TimeoutStopSec=20

[Install]
WantedBy=multi-user.target
UNITEOF

echo ">>> systemd-Service openboard-connectors (Scheduler für S3-Sync & Co.) ..."
cat > /etc/systemd/system/openboard-connectors.service <<UNITEOF
[Unit]
Description=OpenBoard connectors scheduler (openboard connector serve)
After=network-online.target openboard-gui.service
Wants=network-online.target

[Service]
Type=simple
User=${APP_USER}
Group=${APP_USER}
Environment=OPENBOARD_STORE=${DATA_DIR}/OpenBoard.sqlite
ExecStart=/usr/local/bin/openboard connector serve
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNITEOF

systemctl daemon-reload
systemctl enable "$SERVICE" >/dev/null 2>&1 || true
systemctl enable openboard-connectors >/dev/null 2>&1 || true
systemctl restart "$SERVICE"
systemctl restart openboard-connectors

echo ">>> Prüfe noVNC auf Port ${PORT} ..."
NOVNC_OK=""
for _ in $(seq 1 30); do
    if curl -fsS -o /dev/null --max-time 2 "http://127.0.0.1:${PORT}/vnc.html" 2>/dev/null; then
        NOVNC_OK=1
        break
    fi
    sleep 1
done
if [ -n "$NOVNC_OK" ]; then
    echo "    noVNC antwortet auf Port ${PORT}."
else
    warn "noVNC antwortet (noch) nicht auf Port ${PORT}.
  Logs: journalctl -u ${SERVICE} -e && tail -n 30 ${DATA_HOME}/openboard-gui.log"
fi

echo ">>> Aufräumen ..."
echo ">>> Setup abgeschlossen."
INNEREOF
}

run_inner_setup() {
    CURRENT_STAGE="App-Installation"
    header "⚙️  Installiere OpenBoard im Container ${CT_ID}"
    write_inner_script
    pct push "$CT_ID" "$TMP_DIR/setup-inner.sh" /root/openboard-setup.sh
    # VNC_PASSWORD nur weitergeben, wenn gesetzt/ausdrücklich gewünscht – beim
    # Update bleibt das vorhandene Passwort sonst unverändert.
    pct exec "$CT_ID" -- env \
        PORT="$PORT" \
        SCREEN="$SCREEN" \
        OPENBOARD_VERSION="$OPENBOARD_TAG" \
        OPENBOARD_TARBALL_URL="$TARBALL_URL" \
        EXPECTED_SHA256="$EXPECTED_SHA256" \
        S3_CONNECTOR_JSON_SHA256="$S3_CONNECTOR_JSON_SHA256" \
        S3_CONNECTOR_SCRIPT_SHA256="$S3_CONNECTOR_SCRIPT_SHA256" \
        VNC_PASSWORD="${VNC_PASSWORD:-}" \
        bash -c 'set -o pipefail; bash /root/openboard-setup.sh 2>&1 | tee /var/log/openboard-setup.log'
}

# ── Verifikation ────────────────────────────────────────────────────────────
verify_installation() {
    CURRENT_STAGE="Verifikation"
    header "✅ Verifikation"
    local i svc_ok=0 http_ok=0 asset_ok=0 gui_ok=0 store_ok=0 cli_ok=0 conn_ok=0
    local code="" cli_out=""

    for ((i = 1; i <= 30; i++)); do
        if pct exec "$CT_ID" -- systemctl is-active --quiet openboard-gui 2>/dev/null; then
            svc_ok=1
            break
        fi
        sleep 1
    done
    if ((svc_ok)); then ok "Service openboard-gui läuft"; else err "Service openboard-gui ist NICHT aktiv"; fi

    for ((i = 1; i <= 15; i++)); do
        if pct exec "$CT_ID" -- systemctl is-active --quiet openboard-connectors 2>/dev/null; then
            conn_ok=1
            break
        fi
        sleep 1
    done
    if ((conn_ok)); then
        ok "Connector-Scheduler läuft (openboard-connectors)"
    else
        err "Connector-Scheduler (openboard-connectors) ist NICHT aktiv"
    fi

    for ((i = 1; i <= 45; i++)); do
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
            "http://${CT_IP}:${PORT}/vnc.html" 2>/dev/null || true)
        if [[ "$code" == "200" ]]; then
            http_ok=1
            break
        fi
        sleep 2
    done
    if ((http_ok)); then
        ok "noVNC antwortet: http://${CT_IP}:${PORT}/vnc.html (HTTP 200)"
    else
        err "noVNC antwortet nicht auf Port ${PORT} (letzter HTTP-Code: ${code:-000})"
    fi

    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
        "http://${CT_IP}:${PORT}/app/ui.js" 2>/dev/null || true)
    if [[ "$code" == "200" ]]; then
        asset_ok=1
        ok "noVNC-App-Assets erreichbar (/app/ui.js HTTP 200)"
    else
        err "noVNC-Asset /app/ui.js nicht erreichbar (HTTP ${code:-000})"
    fi

    for ((i = 1; i <= 15; i++)); do
        if pct exec "$CT_ID" -- pgrep -u openboard -x openboard >/dev/null 2>&1; then
            gui_ok=1
            break
        fi
        sleep 1
    done
    if ((gui_ok)); then
        ok "OpenBoard-GUI-Prozess läuft als Benutzer openboard"
    else
        err "OpenBoard-GUI-Prozess läuft nicht"
    fi

    for ((i = 1; i <= 20; i++)); do
        if pct exec "$CT_ID" -- test -f /var/lib/openboard/data/OpenBoard.sqlite 2>/dev/null; then
            store_ok=1
            break
        fi
        sleep 1
    done
    if ((store_ok)); then
        ok "Daten-Store angelegt: /var/lib/openboard/data/OpenBoard.sqlite"
    else
        err "Daten-Store fehlt (App nicht gestartet?)"
    fi

    cli_out=$(pct exec "$CT_ID" -- openboard projects 2>/dev/null || true)
    if [[ "$cli_out" == *"["* ]]; then
        cli_ok=1
        ok "CLI-Zugriff: openboard projects liefert JSON"
    else
        err "CLI-Zugriff: openboard projects liefert kein JSON"
    fi

    if ((!svc_ok || !conn_ok || !http_ok || !asset_ok || !gui_ok || !store_ok || !cli_ok)); then
        info "---- Diagnose ----"
        pct exec "$CT_ID" -- systemctl status openboard-gui openboard-connectors --no-pager -l 2>&1 | tail -n 40 || true
        pct exec "$CT_ID" -- journalctl -u openboard-gui -u openboard-connectors -n 60 --no-pager 2>&1 | tail -n 60 || true
        pct exec "$CT_ID" -- bash -c 'tail -n 40 /var/lib/openboard/openboard-gui.log 2>/dev/null || true' 2>&1 || true
        pct exec "$CT_ID" -- ss -ltnp 2>/dev/null || true
        pct exec "$CT_ID" -- bash -c 'pgrep -a -u openboard 2>/dev/null || true; ls -la /var/lib/openboard/data 2>/dev/null || true' 2>&1 || true
        if [[ -f "${LOG_FILE:-}" ]]; then
            info "Letzte Installer-Logzeilen (${LOG_FILE}):"
            tail -n 20 "$LOG_FILE" | sed 's/^/    /' || true
        fi
        die "Installation unvollständig – siehe Diagnose oben."
    fi
}

# ── Zusammenfassung ─────────────────────────────────────────────────────────
summary() {
    local rootfs="" storage_info="" disk_info="" ver="" url="" mcp_ssh=""
    rootfs=$(pct config "$CT_ID" 2>/dev/null | LC_ALL=C awk -F': ' '/^rootfs/ { print $2; exit }' || true)
    storage_info="${CT_STORAGE:-}"
    if [[ -z "$storage_info" && -n "$rootfs" ]]; then
        storage_info="${rootfs%%:*}"
    fi
    disk_info=$(printf '%s\n' "$rootfs" | sed -n 's/.*size=\([^,]*\).*/\1/p')
    [[ -n "$disk_info" ]] || disk_info="${CT_ROOTFS}G"
    ver=$(pct exec "$CT_ID" -- cat /opt/openboard/VERSION 2>/dev/null | tr -d '\r\n' || true)
    url="http://${CT_IP:-<CT-IP>}:${PORT}/vnc.html"
    mcp_ssh="ssh -T root@${CT_IP:-<CT-IP>} openboard mcp"

    printf '\n'
    header "📋  OpenBoard ist bereit!"

    echo -e "  ${GREEN}OpenBoard läuft als Desktop-App im Container und wird per noVNC im
  Browser ausgeliefert (Single-User-Fernsteuerung).${NC}"
    echo
    echo -e "  ${BOLD}🌐 Browser (noVNC – volle OpenBoard-GUI)${NC}"
    echo -e "     URL           : ${GREEN}${url}${NC}"
    if [[ -n "${VNC_PASSWORD:-}" ]]; then
        echo -e "     VNC-Passwort  : ${GREEN}${VNC_PASSWORD}${NC} (RFB-Limit 8 Zeichen – sicher aufbewahren)"
    else
        echo -e "     VNC-Passwort  : (unverändert – nur bei der Installation gesetzt/angezeigt)"
    fi
    echo
    echo -e "  ${BOLD}💻 CLI / MCP (gleicher Daten-Store)${NC}"
    echo -e "     im CT         : pct enter ${CT_ID}  →  openboard help | openboard projects | openboard mcp"
    echo -e "     MCP von außen : ${mcp_ssh}"
    echo
    echo -e "  ${BOLD}📦 Installation${NC}"
    echo -e "     Version       : ${ver:-${OPENBOARD_TAG:-unbekannt}}    Hostname: ${CT_HOSTNAME}    CTID: ${CT_ID}"
    echo -e "     Ressourcen    : ${CT_CORES} vCPU, ${CT_MEMORY} MB RAM, ${disk_info} Disk${storage_info:+ (${storage_info})}"
    echo -e "     Daten         : /var/lib/openboard/data/OpenBoard.sqlite (+ attachments/, Backups/)"
    if [[ -n "${CT_PASSWORD:-}" ]]; then
        echo -e "     Root-PW       : ${CT_PASSWORD} (einmalig angezeigt – danach ändern!)"
    fi
    echo
    echo -e "  ${BOLD}🔄 Desktop-App-Sync (optional, S3-Sync-Connector)${NC}"
    echo -e "     Connector     : /opt/openboard/connectors/s3 (Scheduler: openboard-connectors.service aktiv)"
    echo -e "     Einrichten    : pct exec ${CT_ID} -- openboard connector add /opt/openboard/connectors/s3 --yes"
    echo -e "                     danach endpoint/bucket/Keys/Passphrase setzen + enable s3 (siehe README)"
    echo
    echo -e "  ${BOLD}🧪 Demo-Daten (optional, fiktive Beispieldaten)${NC}"
    echo -e "     pct exec ${CT_ID} -- sh -c 'curl -fsSL https://raw.githubusercontent.com/igorsyrbu/openboard/main/samples/sample-data.json -o /tmp/openboard-sample.json && openboard import /tmp/openboard-sample.json'"
    echo
    printf '  Update    : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --update\n' "$CT_ID" "$RAW_URL"
    printf '  Status    : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --status\n' "$CT_ID" "$RAW_URL"
    printf '  Entfernen : CTID=%s bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --uninstall --yes\n' "$CT_ID" "$RAW_URL"
    printf '  Konsole   : pct enter %s\n' "$CT_ID"
}

# ── Update ──────────────────────────────────────────────────────────────────
update_script() {
    CURRENT_STAGE="Update"
    pct status "$CT_ID" &>/dev/null || {
        err "Container ${CT_ID} existiert nicht."
        exit 1
    }
    if ! container_running; then
        info "Container ${CT_ID} war gestoppt – starte ..."
        pct start "$CT_ID"
    fi
    wait_for_container
    resolve_version
    run_inner_setup
    verify_installation
    ok "Update auf ${OPENBOARD_TAG} abgeschlossen – Daten und VNC-Passwort bleiben erhalten."
}

status_script() {
    CURRENT_STAGE="Status"
    resolve_existing_ctid
    pct status "$CT_ID" &>/dev/null || {
        err "Container ${CT_ID} existiert nicht."
        exit 1
    }
    local state="stopped" ip="" svc="inactive" conn="inactive" http_code="000"
    local gui="aus" store="fehlt" cli="fehlt" ver=""
    if container_running; then
        state="running"
        pct exec "$CT_ID" -- systemctl is-active --quiet openboard-gui 2>/dev/null && svc="active" || true
        pct exec "$CT_ID" -- systemctl is-active --quiet openboard-connectors 2>/dev/null && conn="active" || true
        ip=$(pct exec "$CT_ID" -- hostname -I 2>/dev/null | tr ' ' '\n' | sed -n '1p') || true
        if [[ -n "$ip" ]]; then
            http_code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
                "http://${ip}:${PORT}/vnc.html" 2>/dev/null || true)
            [[ -n "$http_code" ]] || http_code="000"
        fi
        pct exec "$CT_ID" -- pgrep -u openboard -x openboard >/dev/null 2>&1 && gui="läuft" || true
        pct exec "$CT_ID" -- test -f /var/lib/openboard/data/OpenBoard.sqlite 2>/dev/null && store="vorhanden" || true
        pct exec "$CT_ID" -- test -x /usr/local/bin/openboard 2>/dev/null && cli="vorhanden" || true
        ver=$(pct exec "$CT_ID" -- cat /opt/openboard/VERSION 2>/dev/null | tr -d '\r\n' || true)
    fi
    printf '  Container : %s (%s)\n' "$CT_ID" "$CT_HOSTNAME"
    printf '  Zustand   : %s\n' "$state"
    printf '  Service   : %s (openboard-gui) · %s (openboard-connectors)\n' "$svc" "$conn"
    printf '  IP        : %s\n' "${ip:-<keine>}"
    printf '  noVNC     : HTTP %s → http://%s:%s/vnc.html\n' "$http_code" "${ip:-<ip>}" "$PORT"
    printf '  GUI       : %s · Store: %s · CLI: %s\n' "$gui" "$store" "$cli"
    printf '  Version   : %s\n' "${ver:-unbekannt}"
    [[ "$state" == "running" && "$svc" == "active" ]] || exit 1
}

uninstall_script() {
    CURRENT_STAGE="Uninstall"
    resolve_existing_ctid
    pct status "$CT_ID" &>/dev/null || {
        err "Container ${CT_ID} existiert nicht."
        exit 1
    }
    if ((!ASSUME_YES)); then
        if ((NON_INTERACTIVE)); then
            err "Uninstall im non-interactive Modus benötigt --yes."
            exit 1
        fi
        if ! ask_yes_no "Container ${CT_ID} (OpenBoard) inkl. Daten wirklich löschen?" n; then
            info "Abgebrochen."
            exit 0
        fi
    fi
    local i
    if container_running; then
        # Erst sauber herunterfahren (shutdown kennt --timeout), dann notfalls stop.
        pct shutdown "$CT_ID" --timeout 60 >/dev/null 2>&1 || true
        for ((i = 1; i <= 65; i++)); do
            container_running || break
            sleep 1
        done
        if container_running; then
            pct stop "$CT_ID" >/dev/null 2>&1 || true
            for ((i = 1; i <= 20; i++)); do
                container_running || break
                sleep 1
            done
        fi
    fi
    if container_running; then
        die "Container ${CT_ID} ließ sich nicht stoppen – bitte manuell prüfen: pct stop ${CT_ID}"
    fi
    pct destroy "$CT_ID" --purge
    ok "Container ${CT_ID} (OpenBoard) entfernt."
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
    parse_args "$@"
    require_root

    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
    : > "$LOG_FILE" 2>/dev/null || true
    chmod 600 "$LOG_FILE" 2>/dev/null || true
    exec > >(tee "$LOG_FILE") 2>&1

    TMP_DIR=$(mktemp -d)
    trap cleanup EXIT
    trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

    info "OpenBoard-Installer ${INSTALLER_VERSION} (Log: ${LOG_FILE})"

    case "$ACTION" in
        update)
            resolve_existing_ctid
            validate_options || exit 1
            update_script
            summary
            exit 0
            ;;
        status)
            status_script
            exit 0
            ;;
        uninstall)
            uninstall_script
            exit 0
            ;;
    esac

    local arch
    arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
    if [[ "$arch" != "amd64" ]]; then
        die "OpenBoard-Linux-Releases existieren nur für x86_64 (Host-Architektur: ${arch})."
    fi

    # Idempotenz: bestehenden eigenen CT über Hostname finden; sonst nächste freie ID.
    local found="" ex_host=""
    if [[ -z "$CT_ID" ]]; then
        found=$(find_ct_by_hostname "$CT_HOSTNAME")
        if [[ -n "$found" ]]; then
            CT_ID="$found"
        else
            CT_ID=$(next_free_id)
        fi
    fi

    if pct status "$CT_ID" &>/dev/null || qm status "$CT_ID" &>/dev/null; then
        ex_host=$(pct config "$CT_ID" 2>/dev/null | LC_ALL=C awk -F': ' '/^hostname/ { print $2; exit }' || true)
        if [[ "$ex_host" == "$CT_HOSTNAME" ]]; then
            warn "Container ${CT_ID} (${CT_HOSTNAME}) existiert bereits."
            if ask_yes_no "Update von OpenBoard in ${CT_ID} durchführen?" y; then
                validate_options || exit 1
                update_script
                summary
                exit 0
            fi
            info "Kein Update gewünscht – beende. (Neu anlegen: zuerst --uninstall --yes)"
            exit 0
        fi
        die "ID ${CT_ID} ist bereits belegt (CT/VM mit anderem Hostname). Andere --id wählen oder ID leer lassen."
    fi

    # Interaktive Abfragen (Defaults in Klammern).
    if ((!NON_INTERACTIVE)); then
        local input=""
        ask "Container-ID" "$CT_ID" input
        while ! validate_ctid "$input"; do
            ask "Container-ID" "$CT_ID" input
        done
        CT_ID="$input"

        ask "CPU-Kerne" "$CT_CORES" CT_CORES
        ask "RAM in MB" "$CT_MEMORY" CT_MEMORY
        ask "Disk in GB" "$CT_ROOTFS" CT_ROOTFS

        if ask_yes_no "Unprivileged Container (empfohlen)?" y; then
            UNPRIV=1
        else
            UNPRIV=0
            warn "Privileged Container: mehr Rechte im Host-Kernel. Nur wenn die App es zwingend braucht."
        fi

        ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
        if [[ -n "$STATIC_IP" ]]; then
            ask "Gateway" "$GATEWAY" GATEWAY
        fi
        ask "noVNC-Port" "$PORT" PORT
        ask_password "Root-Passwort für Container ${CT_ID}" CT_PASSWORD
        [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_password)
        ask_vnc_password
    fi

    [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_password)
    if [[ -z "$VNC_PASSWORD" ]]; then
        VNC_PASSWORD=$(gen_vnc_password)
        warn "Kein VNC-Passwort angegeben – Zufallspasswort (8 Zeichen) generiert; wird in der Zusammenfassung angezeigt."
    fi

    validate_options || exit 1
    resolve_version
    select_storage
    select_template
    validate_ctid "$CT_ID" || exit 1
    create_container
    wait_for_container
    run_inner_setup
    verify_installation
    summary
}

main "$@"
