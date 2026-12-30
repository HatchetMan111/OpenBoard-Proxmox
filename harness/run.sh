#!/usr/bin/env bash
# =============================================================================
#  📋 OpenBoard-Proxmox – Mock-Harness
#  Testet install/openboard.sh gegen eine gemockte Proxmox- und
#  Container-Umgebung (Fake-Binaries für Host + CT, echter innerer Setup-Lauf
#  in einem Mock-Root unter $MK).
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
#  Env:   HARNESS_VERBOSE=1 (mehr Details), HARNESS_KEEP=1 (Temp behalten)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/openboard.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }

MK=$(mktemp -d /tmp/openboard-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
    if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi
}
trap cleanup EXIT

HS="$MK/state"
HOSTBIN="$MK/bin-host"
MOCKS="$MK/mocks-inner"
CASES="$MK/cases"
CT_IP="10.120.5.42"
VERBOSE="${HARNESS_VERBOSE:-0}"
mkdir -p "$HS/templates" "$HOSTBIN" "$MOCKS" "$CASES" "$MK/etc/systemd/system" \
         "$MK/opt" "$MK/var/lib" "$MK/var/log" "$MK/root" "$MK/tmp" "$MK/usr/bin" \
         "$MK/usr/local/bin" "$MK/usr/sbin" "$MK/usr/share/novnc" "$MK/fixtures" \
         "$MK/fixture-src/OpenBoard" "$MK/logs"

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""; CASE_N=0
pass() { PASSED=$((PASSED + 1)); echo "  ✔ $CUR_NAME – $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $CUR_NAME – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }
t()    { CASE_N=$((CASE_N + 1)); CUR_NAME="$1"; CUR_DIR="$CASES/case.$(printf %02d "$CASE_N")"; mkdir -p "$CUR_DIR"; printf '%s\n' "$1" > "$CUR_DIR/name"; }

assert_exit() {
    local want="$1" got="$2"
    if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"
    else fail "exit=$got, erwartet $want"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_nonzero() {
    local got="$1"
    if [[ "$got" != "0" ]]; then pass "exit=$got (≠0, erwartet)"
    else fail "exit=0, Fehler erwartet"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"
    else fail "Ausgabe enthält NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_no_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"
    else pass "Ausgabe enthält nicht: $1"; fi
}
assert_out_re() {
    if /bin/grep -qE -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe matcht: $1"
    else fail "Ausgabe matcht NICHT: $1"; [[ "$VERBOSE" == "1" ]] && dump_case; fi
}
assert_file() {
    if [[ -f "$1" ]]; then pass "Datei: ${1#"$MK"}"
    else fail "Datei fehlt: ${1#"$MK"}"; fi
}
assert_no_file() {
    if [[ ! -e "$1" ]]; then pass "Datei fehlt (korrekt): ${1#"$MK"}"
    else fail "Datei existiert (sollte nicht): ${1#"$MK"}"; fi
}
assert_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält: $2"
    else fail "$(basename "$1") enthält NICHT: $2"; fi
}
assert_no_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then fail "$(basename "$1") enthält (sollte nicht): $2"
    else pass "$(basename "$1") enthält nicht (korrekt): $2"; fi
}
assert_calls() {
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"
    else fail "Calls <$want: $needle (ist $got)"; fi
}
assert_no_calls() {
    local needle="$1" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -eq 0 ]]; then pass "Calls 0: $needle"
    else fail "Calls >0 (unerwartet): $needle (ist $got)"; fi
}
assert_perm() {
    local file="$1" want="$2" got
    got=$(stat -c '%a' "$file" 2>/dev/null || true)
    if [[ "$got" == "$want" ]]; then pass "Rechte $(basename "$file") = $got"
    else fail "Rechte $(basename "$file") = ${got:-fehlt}, erwartet $want"; fi
}
assert_nonempty_var() {
    local name="$1" val="$2"
    if [[ -n "$val" ]]; then pass "$name gesetzt (${#val} Zeichen)"
    else fail "$name ist leer"; fi
}
dump_case() {
    echo "---- out.log ($CUR_NAME) ----"; tail -n 120 "$CUR_DIR/out.log" 2>/dev/null
    echo "---- calls.log ----"; tail -n 80 "$HS/calls.log" 2>/dev/null
}

# ── Fixture-Tarball (offizielles Release-Format: OpenBoard/…) ───────────────
cat > "$MK/fixture-src/OpenBoard/openboard" <<'EOF'
#!/bin/sh
# Mock-openboard (Fixture) – gibt für die CLI-Tests plausibles JSON aus.
case "${1:-}" in
    projects) echo '[]' ;;
    help) echo 'OpenBoard mock help' ;;
    import) echo '{"imported": true}' ;;
    mcp) echo '{"mcp": "mock"}' ;;
    *) echo "openboard mock: $*" ;;
esac
EOF
chmod +x "$MK/fixture-src/OpenBoard/openboard"
printf 'MIT License (Fixture)\n' > "$MK/fixture-src/OpenBoard/LICENSE"
printf 'Inter font license (Fixture)\n' > "$MK/fixture-src/OpenBoard/Inter-LICENSE.txt"
printf 'PNGDATA' > "$MK/fixture-src/OpenBoard/openboard.png"
printf '#!/bin/sh\necho install stub\n' > "$MK/fixture-src/OpenBoard/install.sh"
tar -czf "$MK/fixtures/OpenBoard-linux-x86_64.tar.gz" -C "$MK/fixture-src" OpenBoard
FIXTURE_SHA=$(sha256sum "$MK/fixtures/OpenBoard-linux-x86_64.tar.gz" | awk '{print $1}')

# S3-Connector-Fixtures (echte Upstream-Dateien v0.3.0, MIT)
mkdir -p "$MK/fixtures/s3/bin"
cp "$HERE/fixtures/s3/connector.json" "$MK/fixtures/s3/connector.json"
cp "$HERE/fixtures/s3/bin/s3" "$MK/fixtures/s3/bin/s3"
cp "$HERE/fixtures/s3/README.md" "$MK/fixtures/s3/README.md"
chmod 755 "$MK/fixtures/s3/bin/s3"

# noVNC-Webroot-Fixture
printf '<!doctype html><title>noVNC</title>\n' > "$MK/usr/share/novnc/vnc.html"
mkdir -p "$MK/usr/share/novnc/app"
printf '// noVNC ui.js fixture\n' > "$MK/usr/share/novnc/app/ui.js"

# ── Installer unter Test (require_root gestubbt) ────────────────────────────
sed 's/^require_root() {$/require_root() { return 0  # MOCK/' "$SCRIPT" > "$MK/install-under-test.sh"
UNDER_TEST="$MK/install-under-test.sh"

# ── Host-Mocks ──────────────────────────────────────────────────────────────
cat > "$HOSTBIN/mock-sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$HOSTBIN/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
if [[ "${1:-}" == "get" && "${2:-}" == "/cluster/nextid" ]]; then
    printf '"%s"\n' "$(cat "$HS/nextid" 2>/dev/null || echo 150)"
    exit 0
fi
exit 0
EOF

cat > "$HOSTBIN/mock-qm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "qm $*" >> "$HS/calls.log"
case "${1:-}" in
    list)
        printf '      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID\n'
        cat "$HS/qm_list" 2>/dev/null
        exit 0 ;;
    status)
        if /bin/grep -qE "^[[:space:]]*${2:-}[[:space:]]" "$HS/qm_list" 2>/dev/null; then
            echo "status: stopped"; exit 0
        fi
        exit 2 ;;
    *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
cat "$HS/pvesm_rows"
EOF

cat > "$HOSTBIN/mock-pveam" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
case "${1:-}" in
    update) exit 0 ;;
    available) cat "$HS/pveam_available"; exit 0 ;;
    list)
        for f in "$HS/templates"/*; do
            [[ -e "$f" ]] || continue
            printf 'local:vztmpl/%s  3.10MB\n' "$(basename "$f")"
        done
        exit 0 ;;
    download)
        [[ -f "$HS/download_fail" ]] && exit 1
        touch "$HS/templates/$(basename "${*: -1}")"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
if [[ "${1:-}" == "--print-architecture" ]]; then
    cat "$HARNESS_STATE/arch" 2>/dev/null || echo amd64
fi
exit 0
EOF

cat > "$HOSTBIN/mock-pct" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"; id="${2:-}"
shift || true; shift || true

case "$cmd" in
    list)
        printf 'VMID       Status     Lock         Name\n'
        cat "$HS/ct_list_extra" 2>/dev/null || true
        for f in "$HS"/ct_*.status; do
            [[ -e "$f" ]] || continue
            cid="${f##*/ct_}"; cid="${cid%.status}"
            printf '%s        %s                 %s\n' "$cid" "$(cat "$f")" \
                "$(cat "$HS/ct_${cid}.hostname" 2>/dev/null || echo ct-$cid)"
        done
        exit 0 ;;
    status)
        f="$HS/ct_${id}.status"
        [[ -f "$f" ]] || exit 2
        echo "status: $(cat "$f")"; exit 0 ;;
    config)
        [[ -f "$HS/ct_${id}.status" ]] || exit 2
        echo "hostname: $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
        echo "cores: $(cat "$HS/ct_${id}.cores" 2>/dev/null || echo 2)"
        echo "memory: $(cat "$HS/ct_${id}.memory" 2>/dev/null || echo 2048)"
        echo "swap: $(cat "$HS/ct_${id}.swap" 2>/dev/null || echo 2048)"
        echo "onboot: $(cat "$HS/ct_${id}.onboot" 2>/dev/null || echo 0)"
        echo "unprivileged: $(cat "$HS/ct_${id}.unpriv" 2>/dev/null || echo 1)"
        echo "features: $(cat "$HS/ct_${id}.features" 2>/dev/null || echo nesting=1,keyctl=1)"
        echo "rootfs: $(cat "$HS/ct_${id}.rootfs" 2>/dev/null || echo local-lvm:vm-$id-disk-0,size=4G)"
        echo "net0: $(cat "$HS/ct_${id}.net0" 2>/dev/null || echo eth0)"
        echo "description: $(cat "$HS/ct_${id}.description" 2>/dev/null || echo openboard)"
        exit 0 ;;
    set)
        prev=""
        for a in "$@"; do
            case "$prev" in
                --onboot)
                    [[ -f "$HS/set_onboot_fail" ]] || echo "$a" > "$HS/ct_${id}.onboot" ;;
                --memory) echo "$a" > "$HS/ct_${id}.memory" ;;
                --cores) echo "$a" > "$HS/ct_${id}.cores" ;;
            esac
            prev="$a"
        done
        exit 0 ;;
    create)
        if [[ -f "$HS/create_fail" ]]; then echo "mock: pct create fehlgeschlagen" >&2; exit 255; fi
        tmpl="$1"; shift
        tmpl_base="${tmpl##*/}"
        if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
            echo "mock: Template $tmpl nicht vorhanden" >&2; exit 2
        fi
        hostname="ct-$id"; rootfs="local-lvm:vm-$id-disk-0,size=4G"; cores=2; memory=2048
        swap=2048; net0=""; unpriv=1; features=""; desc=""; startflag=0
        prev=""
        for a in "$@"; do
            case "$prev" in
                --hostname) hostname="$a" ;;
                --cores) cores="$a" ;;
                --memory) memory="$a" ;;
                --swap) swap="$a" ;;
                --rootfs) st="${a%%:*}"; sz="${a##*:}"; rootfs="${st}:vm-${id}-disk-0,size=${sz}G" ;;
                --net0) net0="$a" ;;
                --unprivileged) unpriv="$a" ;;
                --features) features="$a" ;;
                --description) desc="$a" ;;
                --start) startflag="$a" ;;
            esac
            prev="$a"
        done
        { echo "TEMPLATE=$tmpl"; printf 'ARGS=%s\n' "$*"; } > "$HS/ct_${id}.create"
        echo "$hostname" > "$HS/ct_${id}.hostname"
        echo "$cores" > "$HS/ct_${id}.cores"
        echo "$memory" > "$HS/ct_${id}.memory"
        echo "$swap" > "$HS/ct_${id}.swap"
        echo "$rootfs" > "$HS/ct_${id}.rootfs"
        echo "$net0" > "$HS/ct_${id}.net0"
        echo "$unpriv" > "$HS/ct_${id}.unpriv"
        echo "$features" > "$HS/ct_${id}.features"
        echo "$desc" > "$HS/ct_${id}.description"
        echo "0" > "$HS/ct_${id}.onboot"
        if [[ "$startflag" == "1" ]]; then
            echo "running" > "$HS/ct_${id}.status"
        else
            echo "stopped" > "$HS/ct_${id}.status"
        fi
        if [[ "$net0" =~ ip=([0-9.]+)/ ]]; then
            echo "${BASH_REMATCH[1]}" > "$HS/ct_ip"
        fi
        c=$(cat "$HS/create_count" 2>/dev/null || echo 0); echo $((c + 1)) > "$HS/create_count"
        exit 0 ;;
    start)
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        echo "running" > "$HS/ct_${id}.status"; exit 0 ;;
    stop|shutdown)
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        [[ -f "$HS/stop_fail" ]] && exit 0
        echo "stopped" > "$HS/ct_${id}.status"; exit 0 ;;
    destroy)
        rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}".hostname \
              "$HS/ct_${id}".onboot "$HS/ct_${id}".cores "$HS/ct_${id}".memory \
              "$HS/ct_${id}".swap "$HS/ct_${id}".rootfs "$HS/ct_${id}".net0 \
              "$HS/ct_${id}".unpriv "$HS/ct_${id}".features "$HS/ct_${id}".description
        echo "destroy $id $*" >> "$HS/destroy.log"
        exit 0 ;;
    push)
        src="${1:-}"; dst="${2:-}"
        case "$dst" in
            "$MK"/*) : ;;
            /root/*) dst="$MK/root/${dst#/root/}" ;;
            /tmp/*) dst="$MK/tmp/${dst#/tmp/}" ;;
        esac
        mkdir -p "$(dirname "$dst")"
        cp "$src" "$dst"
        # Pfade im Inner-Skript auf den Mock-Root umschreiben (wie bei exec).
        sed -i \
            -e "s|/tmp/|$MK/tmp/|g" \
            -e "s|/var/lib/openboard|$MK/var/lib/openboard|g" \
            -e "s|/opt/openboard|$MK/opt/openboard|g" \
            -e "s|/etc/systemd/system|$MK/etc/systemd/system|g" \
            -e "s|/usr/local/bin|$MK/usr/local/bin|g" \
            -e "s|/usr/bin/openboard|$MK/usr/bin/openboard|g" \
            -e "s|/usr/share/novnc|$MK/usr/share/novnc|g" \
            -e "s|/usr/sbin/runuser|$MK/usr/sbin/runuser|g" \
            -e "s|/var/log/|$MK/var/log/|g" \
            -e "s|/root/|$MK/root/|g" "$dst"
        exit 0 ;;
    exec)
        [[ "${1:-}" == "--" ]] && shift
        if [[ ! -f "$HS/ct_${id}.status" || "$(cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
            echo "mock: CT $id läuft nicht" >&2
            echo "pct exec $id (ABGELEHNT – CT gestoppt)" >> "$HS/calls.log"
            exit 255
        fi
        if [[ -f "$HS/exec_fail" ]]; then echo "mock: exec erzwingt Fehler" >&2; exit 255; fi
        rewrite_path() {
            local a="$1"
            case "$a" in "$MK"/*|"$MK") printf '%s' "$a"; return ;; esac
            a="${a//\/tmp\//$MK/tmp/}"
            a="${a//\/var\/lib\/openboard/$MK/var/lib/openboard}"
            a="${a//\/opt\/openboard/$MK/opt/openboard}"
            a="${a//\/etc\/systemd\/system/$MK/etc/systemd/system}"
            a="${a//\/usr\/local\/bin/$MK/usr/local/bin}"
            a="${a//\/usr\/bin\/openboard/$MK/usr/bin/openboard}"
            a="${a//\/usr\/share\/novnc/$MK/usr/share/novnc}"
            a="${a//\/usr\/sbin\/runuser/$MK/usr/sbin/runuser}"
            a="${a//\/var\/log\//$MK/var/log/}"
            a="${a//\/root\//$MK/root/}"
            printf '%s' "$a"
        }
        newargs=()
        for a in "$@"; do newargs+=("$(rewrite_path "$a")"); done
        exec env -i PATH="$MK/mocks-inner:$MK/usr/local/bin:$MK/usr/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
            HARNESS_STATE="$HS" MKROOT="$MK" HOME=/root TERM=dumb LANG=C.UTF-8 "${newargs[@]}"
        ;;
    *) exit 0 ;;
esac
EOF

cat > "$HOSTBIN/mock-curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="$(dirname "$HS")"
orig="$*"
url=""; outfile=""; writefmt=""
while (( $# > 0 )); do
    case "$1" in
        -o|--output) outfile="${2:-}"; shift 2 ;;
        -w|--write-out) writefmt="${2:-}"; shift 2 ;;
        --max-time|-m|--connect-timeout|--retry|--retry-delay|-H|--header|-X|--request)
            shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
echo "curl $orig" >> "$HS/calls.log" 2>/dev/null || true
emit_body() {
    if [[ -n "$outfile" ]]; then
        [[ "$outfile" != "/dev/null" ]] && printf '%s' "$1" > "$outfile"
    else
        printf '%s' "$1"
    fi
}
emit_code() { if [[ "$writefmt" == *http_code* ]]; then printf '%s' "$1"; fi; }

case "$url" in
    https://api.github.com/repos/igorsyrbu/openboard/releases/latest)
        if [[ -f "$HS/api_fail" ]]; then emit_code 000; exit 22; fi
        tag=$(cat "$HS/latest_tag" 2>/dev/null || echo v0.3.0)
        digest=$(cat "$HS/fixture_digest" 2>/dev/null || echo "sha256:0")
        if [[ -f "$HS/api_no_digest" ]]; then
            emit_body "{\"tag_name\":\"${tag}\",\"assets\":[{\"name\":\"OpenBoard-linux-x86_64.tar.gz\"}]}"
        else
            emit_body "{\"tag_name\":\"${tag}\",\"assets\":[{\"name\":\"OpenBoard-linux-x86_64.tar.gz\",\"digest\":\"${digest}\"}]}"
        fi
        emit_code 200
        exit 0 ;;
    https://api.github.com/repos/igorsyrbu/openboard/releases/tags/*)
        if [[ -f "$HS/api_fail" ]]; then emit_code 000; exit 22; fi
        tag="${url##*/}"
        ver="${tag#v}"
        digest=$(cat "$HS/fixture_digest" 2>/dev/null || echo "sha256:0")
        body="{\"tag_name\":\"${tag}\",\"assets\":[{\"name\":\"OpenBoard-${ver}-linux-x86_64.tar.gz\",\"digest\":\"${digest}\"},{\"name\":\"OpenBoard-linux-x86_64.tar.gz\",\"digest\":\"${digest}\"}]}"
        emit_body "$body"
        emit_code 200
        exit 0 ;;
esac
if [[ "$url" =~ ^http://[0-9A-Za-z.-]+:[0-9]+(/.*)?$ ]]; then
    code=$(cat "$HS/novnc_code" 2>/dev/null || echo 200)
    code="${code//[$'\r\n']/}"
    if [[ "$code" == "000" ]]; then emit_code 000; exit 7; fi
    emit_body '<!-- noVNC mock -->'
    emit_code "$code"
    exit 0
fi
echo "curl mock: unerwartete URL: ${url:-<leer>}" >&2
exit 22
EOF

# ── Inner-Container-Mocks ───────────────────────────────────────────────────
cat > "$MOCKS/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

cat > "$MOCKS/apt-get" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "apt-get $*" >> "$HS/calls.log"
sub=""
while (( $# > 0 )); do
    case "$1" in
        -o|-t|--target-release) shift 2 ;;
        -*) shift ;;
        update|install|check) sub="$1"; shift ;;
        *) [[ -z "$sub" ]] || echo "$1" >> "$HS/installed_pkgs"; shift ;;
    esac
done
if [[ "$sub" == "update" && -f "$HS/apt_update_fail" ]]; then exit 100; fi
exit 0
EOF

cat > "$MOCKS/dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="${MKROOT:-$(dirname "$HS")}"
case "${1:-}" in
    --print-architecture) echo amd64; exit 0 ;;
    -s)
        if /bin/grep -qx -- "${2:-}" "$HS/installed_pkgs" 2>/dev/null; then exit 0; fi
        exit 1 ;;
    -L)
        if [[ "${2:-}" == "novnc" ]]; then
            echo "."
            echo "./usr"
            echo "./usr/share"
            echo "./usr/share/novnc/vnc.html"
            echo "./usr/share/novnc/app/ui.js"
            exit 0
        fi
        exit 1 ;;
esac
exit 0
EOF

cat > "$MOCKS/dpkg-query" <<'EOF'
#!/usr/bin/env bash
echo "4.18.0-1"
exit 0
EOF

cat > "$MOCKS/curl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="${MKROOT:-$(dirname "$HS")}"
url=""; outfile=""
while (( $# > 0 )); do
    case "$1" in
        -o|--output) outfile="${2:-}"; shift 2 ;;
        --retry|--retry-delay|--max-time|-m|-H|--header) shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
echo "inner-curl $url" >> "$HS/calls.log"
case "$url" in
    http://127.0.0.1:*)
        code=$(cat "$HS/novnc_code" 2>/dev/null || echo 200)
        [[ "$code" == "000" ]] && exit 7
        exit 0 ;;
    https://github.com/igorsyrbu/openboard/releases/download/*)
        [[ -f "$HS/inner_download_fail" ]] && exit 22
        if [[ -n "$outfile" ]]; then
            cp "$MK/fixtures/OpenBoard-linux-x86_64.tar.gz" "$outfile"
        fi
        exit 0 ;;
    https://raw.githubusercontent.com/igorsyrbu/openboard/*/samples/connector/s3/*)
        [[ -f "$HS/s3_download_fail" ]] && exit 22
        rel="${url#*samples/connector/s3/}"
        if [[ -f "$HS/s3_corrupt" && "$rel" == "connector.json" ]]; then
            printf '{"id":"s3","name":"corrupt"}\n' > "${outfile:-/dev/null}"
            exit 0
        fi
        if [[ -n "$outfile" && -f "$MK/fixtures/s3/$rel" ]]; then
            cp "$MK/fixtures/s3/$rel" "$outfile"
            exit 0
        fi
        exit 22 ;;
esac
echo "inner-curl mock: unerwartete URL: ${url:-<leer>}" >&2
exit 22
EOF

cat > "$MOCKS/id" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
case "${1:-}" in
    -u)
        if [[ -n "${2:-}" ]]; then
            if [[ "$2" == "openboard" && -f "$HS/user_openboard" ]]; then echo 999; exit 0; fi
            echo "id: '$2': no such user" >&2; exit 1
        fi
        echo 1000; exit 0 ;;
esac
exit 0
EOF

cat > "$MOCKS/useradd" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "useradd $*" >> "$HS/calls.log"
touch "$HS/user_openboard"
exit 0
EOF

cat > "$MOCKS/chown" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "chown $*" >> "$HS/calls.log"
exit 0
EOF

cat > "$MOCKS/x11vnc" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "x11vnc $*" >> "$HS/calls.log"
if [[ "${1:-}" == "-storepasswd" ]]; then
    pw="${2:-}"; file="${3:-}"
    [[ -n "$file" ]] || exit 1
    umask 077
    printf 'RFB:%s\n' "$pw" > "$file"
    exit 0
fi
exit 0
EOF

for stub in Xvfb websockify openbox xdpyinfo dbus-launch journalctl pct; do
    cat > "$MOCKS/$stub" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
done

cat > "$MOCKS/ip" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
ipaddr=$(cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42)
if [[ "${1:-}" == "-4" ]]; then
    echo "2: eth0    inet ${ipaddr}/24 brd 10.120.5.255 scope global eth0"
    exit 0
fi
echo "1: lo: <LOOPBACK,UP,LOWER_UP> inet 127.0.0.1/8"
echo "2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> inet ${ipaddr}/24"
exit 0
EOF

cat > "$MOCKS/hostname" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ "${1:-}" == "-I" ]]; then
    cat "$HS/ct_ip" 2>/dev/null || echo 10.120.5.42
else
    echo openboard
fi
exit 0
EOF

cat > "$MOCKS/systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MK="${MKROOT:-$(dirname "$HS")}"
echo "systemctl $*" >> "$HS/calls.log"
sub="${1:-}"; shift || true
quiet=0; svc=""
for a in "$@"; do
    case "$a" in
        --quiet|-q) quiet=1 ;;
        --now|--no-pager|-l) ;;
        -*) ;;
        *) [[ -z "$svc" ]] && svc="$a" ;;
    esac
done
svc="${svc%.service}"
start_unit() {
    [[ -n "$svc" ]] || return 0
    if [[ "$svc" == "openboard-gui" ]]; then
        if [[ -f "$HS/svc_fail" ]]; then
            echo "mock: systemctl start openboard-gui fehlgeschlagen" >&2
            return 1
        fi
        touch "$HS/gui_running"
        mkdir -p "$MK/var/lib/openboard/data"
        touch "$MK/var/lib/openboard/data/OpenBoard.sqlite"
    fi
    touch "$HS/svc_${svc}.active"
}
stop_unit() {
    [[ -n "$svc" ]] || return 0
    rm -f "$HS/svc_${svc}.active"
    if [[ "$svc" == "openboard-gui" ]]; then rm -f "$HS/gui_running"; fi
}
case "$sub" in
    daemon-reload) exit 0 ;;
    enable) echo "$svc" >> "$HS/enabled_units"; exit 0 ;;
    start) start_unit; exit $? ;;
    stop) stop_unit; exit 0 ;;
    restart) stop_unit; start_unit; echo "restart $svc" >> "$HS/restarts.log"; exit $? ;;
    is-active)
        if [[ -f "$HS/svc_${svc}.active" ]]; then
            ((quiet)) || echo "active"; exit 0
        fi
        ((quiet)) || echo "inactive"; exit 3 ;;
    is-enabled) exit 0 ;;
    status) echo "mock: ${svc:-unknown} active (mock)"; exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$MOCKS/pgrep" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
if [[ -f "$HS/pgrep_fail" ]]; then exit 1; fi
if [[ -f "$HS/gui_running" ]]; then
    case " $* " in
        *" -a "*) echo "4242 /opt/openboard/openboard" ;;
    esac
    exit 0
fi
exit 1
EOF

cat > "$MOCKS/ss" <<'EOF'
#!/usr/bin/env bash
echo "State  Recv-Q Send-Q Local Address:Port Peer Address:Port"
exit 0
EOF

chmod +x "$HOSTBIN"/* "$MOCKS"/*

# Mock-Binaries unter den echten Kommandonamen im PATH bereitstellen
ln -sf "$HOSTBIN/mock-curl"  "$HOSTBIN/curl"
ln -sf "$HOSTBIN/mock-pct"   "$HOSTBIN/pct"
ln -sf "$HOSTBIN/mock-qm"    "$HOSTBIN/qm"
ln -sf "$HOSTBIN/mock-pvesh" "$HOSTBIN/pvesh"
ln -sf "$HOSTBIN/mock-pveam" "$HOSTBIN/pveam"
ln -sf "$HOSTBIN/mock-pvesm" "$HOSTBIN/pvesm"
ln -sf "$HOSTBIN/mock-dpkg"  "$HOSTBIN/dpkg"
ln -sf "$HOSTBIN/mock-sleep" "$HOSTBIN/sleep"

# ── Zustand zurücksetzen ────────────────────────────────────────────────────
write_default_pvesm() {
    cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        22400000        48726168   31.49%
local-lvm     lvmthin     active       165195776        22000000       143195776   13.32%
EOF
}

reset_state() {
    find "$HS" -maxdepth 1 \( -name 'ct_*' -o -name 'svc_*' -o -name '*.log' -o -name 'installed_pkgs' \
        -o -name 'user_openboard' -o -name 'gui_running' -o -name 'create_count' -o -name 'ct_ip' \
        -o -name 'enabled_units' -o -name 'restarts.log' -o -name 'destroy.log' \
        -o -name 'api_fail' -o -name 'api_no_digest' -o -name 'download_fail' -o -name 'inner_download_fail' -o -name 'create_fail' \
        -o -name 'set_onboot_fail' -o -name 'svc_fail' -o -name 'pgrep_fail' -o -name 'exec_fail' \
        -o -name 'stop_fail' -o -name 's3_download_fail' -o -name 's3_corrupt' -o -name 'apt_update_fail' -o -name 'novnc_code' -o -name 'latest_tag' -o -name 'nextid' \
        -o -name 'arch' -o -name 'qm_list' -o -name 'ct_list_extra' \) -delete 2>/dev/null || true
    cat > "$HS/pveam_available" <<'EOF'
system          debian-12-standard_12.12-1_amd64.tar.zst
system          debian-13-standard_13.6-1_amd64.tar.zst
system          debian-13-standard_13.6-1_arm64.tar.zst
system          ubuntu-24.04-standard_24.04-2_amd64.tar.zst
EOF
    printf 'sha256:%s\n' "$FIXTURE_SHA" > "$HS/fixture_digest"
    rm -rf "$HS/templates" "$MK/opt/openboard" "$MK/opt/openboard.new" "$MK/var/lib/openboard" "$MK/usr/local/bin/openboard" \
        "$MK/etc/systemd/system/openboard-gui.service" "$MK/usr/sbin/runuser" \
        "$MK/root/openboard-setup.sh" "$MK/var/log/openboard-setup.log" 2>/dev/null || true
    mkdir -p "$HS/templates" "$MK/etc/systemd/system" "$MK/var/lib" "$MK/usr/local/bin"
    echo "10.120.5.42" > "$HS/ct_ip"
    write_default_pvesm
}

run_install() { # Argumente an den Installer; Ausgabe in $CUR_DIR/out.log, rc in RC
    local out rc
    out=$(env PATH="$HOSTBIN:$PATH" HARNESS_STATE="$HS" \
        OPENBOARD_LOG_FILE="$MK/logs/installer.log" \
        bash "$UNDER_TEST" "$@" 2>&1)
    rc=$?
    printf '%s\n' "$out" > "$CUR_DIR/out.log"
    RC=$rc
}

# ═══════════════════════════════════════════════════════════════════════════
#  Tests
# ═══════════════════════════════════════════════════════════════════════════

# ── 1) CLI-Grundlagen ───────────────────────────────────────────────────────
t "help"
reset_state
run_install --help
assert_exit 0 "$RC"
assert_out "--non-interactive"
assert_out "--vnc-password"
assert_out "--update"
assert_out "--uninstall"

t "unbekannte Option"
reset_state
run_install --gibtwirklichnicht
assert_exit 1 "$RC"
assert_out "Unbekannte Option"
assert_out "--gibtwirklichnicht"

t "fehlender Wert"
reset_state
run_install --port
assert_nonzero "$RC"
assert_out "Wert fehlt für --port"

t "ungültiger Port (80)"
reset_state
run_install --non-interactive --port 80
assert_nonzero "$RC"
assert_out "Port muss zwischen 1024 und 65535"

t "ungültiger Port (5900 reserviert)"
reset_state
run_install --non-interactive --port 5900
assert_nonzero "$RC"
assert_out "5900"

t "ungültiger Port (Text)"
reset_state
run_install --non-interactive --port abc
assert_nonzero "$RC"
assert_out "Port muss numerisch sein"

t "ungültige CPU"
reset_state
run_install --non-interactive --cores 0
assert_nonzero "$RC"
assert_out "CPU-Kerne"

t "ungültiger RAM"
reset_state
run_install --non-interactive --memory 128
assert_nonzero "$RC"
assert_out "RAM muss"

t "ungültige Disk"
reset_state
run_install --non-interactive --rootfs 1
assert_nonzero "$RC"
assert_out "Disk muss"

t "ungültiger Hostname"
reset_state
run_install --non-interactive --hostname "Bad_Host"
assert_nonzero "$RC"
assert_out "Hostname"

t "ungültige VNC-Passwortlänge (kurz)"
reset_state
run_install --non-interactive --vnc-password abc
assert_nonzero "$RC"
assert_out "6–8 Zeichen"

t "ungültige VNC-Passwortlänge (lang)"
reset_state
run_install --non-interactive --vnc-password "VielZuLangesPasswort"
assert_nonzero "$RC"
assert_out "6–8 Zeichen"

t "ungültiges VNC-Passwort (Leerzeichen)"
reset_state
run_install --non-interactive --vnc-password "abc defg"
assert_nonzero "$RC"
assert_out "keine Leerzeichen"

t "ungültiger Screen"
reset_state
run_install --non-interactive --screen "gross"
assert_nonzero "$RC"
assert_out "Screen muss"

t "ungültige Version"
reset_state
run_install --non-interactive --version "nope/../x"
assert_nonzero "$RC"
assert_out "Ungültige Version"

t "ungültige statische IP"
reset_state
run_install --non-interactive --ip "10.0.0.5"
assert_nonzero "$RC"
assert_out "Statische IP muss CIDR sein"

# ── 2) Erfolgreicher Installationslauf (healthy thin) ──────────────────────
t "install (healthy thin, non-interactive)"
reset_state
run_install --non-interactive --id 240
assert_exit 0 "$RC"
assert_out "Storage automatisch gewählt: local-lvm (Thin-Pool"
assert_out "Template: local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
assert_out "Container 240 erstellt und gestartet (onboot=1)"
assert_out "Service openboard-gui läuft"
assert_out "Connector-Scheduler läuft (openboard-connectors)"
assert_out "noVNC antwortet: http://10.120.5.42:8090/vnc.html (HTTP 200)"
assert_out "noVNC-App-Assets erreichbar (/app/ui.js HTTP 200)"
assert_out "OpenBoard-GUI-Prozess läuft als Benutzer openboard"
assert_out "Daten-Store angelegt"
assert_out "CLI-Zugriff: openboard projects liefert JSON"
assert_out "S3-Sync-Connector bereit: $MK/opt/openboard/connectors/s3"
assert_out "SHA256 OK (connector.json, bin/s3)"
assert_out "openboard connector add /opt/openboard/connectors/s3 --yes"
assert_out "OpenBoard ist bereit!"
assert_out "http://10.120.5.42:8090/vnc.html"
assert_out "ssh -T root@10.120.5.42 openboard mcp"
assert_out "raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh"
assert_out "/var/lib/openboard/data/OpenBoard.sqlite"
# Summaries enthalten die echte RAW_URL (nie $0)
assert_out "-- --update"
assert_out "-- --status"
assert_out "-- --uninstall --yes"
# pct create Argumente
create_log="$HS/ct_240.create"
assert_fcontains "$create_log" "--hostname openboard"
assert_fcontains "$create_log" "--cores 2"
assert_fcontains "$create_log" "--memory 2048"
assert_fcontains "$create_log" "--swap 2048"
assert_fcontains "$create_log" "--rootfs local-lvm:4"
assert_fcontains "$create_log" "--unprivileged 1"
assert_fcontains "$create_log" "--features nesting=1,keyctl=1"
assert_fcontains "$create_log" "--onboot 1"
assert_fcontains "$create_log" "--start 1"
assert_fcontains "$create_log" "--net0 name=eth0,bridge=vmbr0,ip=dhcp"
assert_fcontains "$create_log" "--description OpenBoard - https://github.com/igorsyrbu/openboard"
assert_fcontains "$create_log" "TEMPLATE=local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
assert_fcontains "$create_log" "--password "
[[ "$(cat "$HS/ct_240.onboot")" == "1" ]] && pass "onboot-State = 1" || fail "onboot-State = $(cat "$HS/ct_240.onboot" 2>/dev/null)"
# Kein arm64-Template, kein Debian-12
if /bin/grep -q "arm64" "$HS/calls.log"; then fail "arm64-Template angefasst"; else pass "kein arm64-Template"; fi
if /bin/grep -q "debian-12-standard" "$HS/calls.log"; then fail "Debian-12-Template angefasst"; else pass "kein Debian-12-Template"; fi
# VNC-Passwort in Summary (generiert, 8 Zeichen)
vnc_pw=$(/bin/grep -oE 'VNC-Passwort  : [^ ]+' "$CUR_DIR/out.log" | head -n1 | awk '{print $3}')
assert_nonempty_var "VNC-Passwort (Summary)" "$vnc_pw"
[[ ${#vnc_pw} -eq 8 ]] && pass "VNC-Passwort 8 Zeichen (RFB)" || fail "VNC-Passwort Länge ${#vnc_pw}: ${vnc_pw}"
root_pw=$(/bin/grep -oE 'Root-PW       : [^ ]+' "$CUR_DIR/out.log" | head -n1 | awk '{print $3}')
assert_nonempty_var "Root-PW (Summary)" "$root_pw"

# ── 3) Inner-Setup: Dateien, Rechte, Inhalte ───────────────────────────────
t "inner setup files"
assert_file "$MK/opt/openboard/openboard"
assert_file "$MK/opt/openboard/LICENSE"
assert_file "$MK/opt/openboard/Inter-LICENSE.txt"
assert_file "$MK/opt/openboard/openboard.png"
assert_no_file "$MK/opt/openboard/install.sh"
assert_file "$MK/opt/openboard/VERSION"
assert_fcontains "$MK/opt/openboard/VERSION" "v0.3.0"
assert_perm "$MK/opt/openboard/openboard" "755"
assert_file "$MK/usr/local/bin/openboard"
assert_perm "$MK/usr/local/bin/openboard" "755"
assert_fcontains "$MK/usr/local/bin/openboard" "DEFAULT_STORE=$MK/var/lib/openboard/data/OpenBoard.sqlite"
assert_fcontains "$MK/usr/local/bin/openboard" "runuser -u openboard"
assert_fcontains "$MK/usr/local/bin/openboard" "OPENBOARD_STORE"
if [[ -L "$MK/usr/bin/openboard" ]]; then pass "/usr/bin/openboard ist Symlink (pct-exec-PATH)"; else fail "/usr/bin/openboard Symlink fehlt"; fi
assert_file "$MK/opt/openboard/bin/openboard-gui.sh"
assert_perm "$MK/opt/openboard/bin/openboard-gui.sh" "755"
assert_fcontains "$MK/opt/openboard/bin/openboard-gui.sh" "Xvfb :99 -screen 0 \"\${GUI_SCREEN}x24\""
assert_fcontains "$MK/opt/openboard/bin/openboard-gui.sh" "openbox"
assert_fcontains "$MK/opt/openboard/bin/openboard-gui.sh" "x11vnc -display :99 -forever -shared -localhost -rfbauth $MK/var/lib/openboard/.vncpass"
assert_fcontains "$MK/opt/openboard/bin/openboard-gui.sh" "exec websockify --web=\"\$NOVNC_DIR\" \"\$GUI_PORT\" 127.0.0.1:5900"
assert_fcontains "$MK/opt/openboard/bin/openboard-gui.sh" "export OPENBOARD_STORE=$MK/var/lib/openboard/data/OpenBoard.sqlite"
assert_fcontains "$MK/opt/openboard/bin/openboard-gui.sh" "export GSK_RENDERER=cairo"
assert_file "$MK/var/lib/openboard/.vncpass"
assert_perm "$MK/var/lib/openboard/.vncpass" "600"
assert_fcontains "$MK/var/lib/openboard/.vncpass" "RFB:"
assert_file "$MK/etc/systemd/system/openboard-gui.service"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "User=openboard"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "Group=openboard"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "Environment=NOVNC_DIR=$MK/usr/share/novnc"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "Environment=GUI_PORT=8090"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "Environment=GUI_SCREEN=1280x800"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "ExecStart=$MK/opt/openboard/bin/openboard-gui.sh"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "Restart=always"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "RestartSec=5"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "After=network-online.target"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "Wants=network-online.target"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "WantedBy=multi-user.target"
assert_file "$MK/etc/systemd/system/openboard-connectors.service"
assert_fcontains "$MK/etc/systemd/system/openboard-connectors.service" "User=openboard"
assert_fcontains "$MK/etc/systemd/system/openboard-connectors.service" "Group=openboard"
assert_fcontains "$MK/etc/systemd/system/openboard-connectors.service" "Environment=OPENBOARD_STORE=$MK/var/lib/openboard/data/OpenBoard.sqlite"
assert_fcontains "$MK/etc/systemd/system/openboard-connectors.service" "ExecStart=$MK/usr/local/bin/openboard connector serve"
assert_fcontains "$MK/etc/systemd/system/openboard-connectors.service" "Restart=always"
assert_fcontains "$MK/etc/systemd/system/openboard-connectors.service" "After=network-online.target openboard-gui.service"
assert_fcontains "$MK/etc/systemd/system/openboard-connectors.service" "WantedBy=multi-user.target"
assert_file "$MK/opt/openboard/connectors/s3/connector.json"
assert_fcontains "$MK/opt/openboard/connectors/s3/connector.json" "\"id\": \"s3\""
assert_file "$MK/opt/openboard/connectors/s3/bin/s3"
assert_perm "$MK/opt/openboard/connectors/s3/bin/s3" "755"
assert_file "$MK/opt/openboard/connectors/s3/README.md"
assert_file "$MK/var/log/openboard-setup.log"
assert_fcontains "$MK/var/log/openboard-setup.log" "SHA256 OK"
assert_fcontains "$MK/var/log/openboard-setup.log" "Setup abgeschlossen"
if /bin/grep -qx "libgtk-4-1" "$HS/installed_pkgs" && /bin/grep -qx "xvfb" "$HS/installed_pkgs" \
    && /bin/grep -qx "x11vnc" "$HS/installed_pkgs" && /bin/grep -qx "novnc" "$HS/installed_pkgs" \
    && /bin/grep -qx "websockify" "$HS/installed_pkgs" && /bin/grep -qx "openbox" "$HS/installed_pkgs" \
    && /bin/grep -qx "dbus-x11" "$HS/installed_pkgs" && /bin/grep -qx "procps" "$HS/installed_pkgs" \
    && /bin/grep -qx "python3" "$HS/installed_pkgs"; then
    pass "apt-Pakete (libgtk-4-1 xvfb x11vnc novnc websockify openbox dbus-x11 procps python3)"
else
    fail "apt-Pakete unvollständig: $(tr '\n' ' ' < "$HS/installed_pkgs" 2>/dev/null)"
fi
assert_calls 1 "useradd --system --create-home --home-dir $MK/var/lib/openboard"
assert_calls 1 "systemctl daemon-reload"
assert_calls 1 "systemctl enable openboard-gui"
assert_calls 1 "systemctl restart openboard-gui"
assert_calls 1 "systemctl enable openboard-connectors"
assert_calls 1 "systemctl restart openboard-connectors"
assert_calls 1 "x11vnc -storepasswd"
assert_perm "$MK/var/lib/openboard/data" "700"
assert_no_file "$MK/tmp/openboard.tar.gz"

# CLI-Wrapper funktional (mock-root): openboard projects → JSON
cli_out=$(env PATH="$MOCKS:$MK/usr/local/bin:$PATH" HARNESS_STATE="$HS" MKROOT="$MK" \
    "$MK/usr/local/bin/openboard" projects 2>&1 || true)
if [[ "$cli_out" == *"[]"* ]]; then pass "CLI-Wrapper: openboard projects → []"; else fail "CLI-Wrapper-Ausgabe: $cli_out"; fi

# GUI-Skript Syntaxcheck
bash -n "$MK/opt/openboard/bin/openboard-gui.sh" && pass "GUI-Skript bash -n OK" || fail "GUI-Skript Syntaxfehler"

# ── 4) Storage-Szenarien ────────────────────────────────────────────────────
t "storage fallback auf dir (thin zu voll)"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        60000000        11126168   84.36%
local-lvm     lvmthin     active       165195776       152000000        13195776   92.02%
EOF
run_install --non-interactive --id 241
assert_exit 0 "$RC"
assert_out "Storage automatisch gewählt: local (10.6 GB frei)"
assert_fcontains "$HS/ct_241.create" "--rootfs local:4"

t "storage alles voll -> Abbruch vor pct create"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        68000000         3126168   95.60%
local-lvm     lvmthin     active       165195776       152000000        13195776   92.02%
EOF
run_install --non-interactive --id 242
assert_exit 1 "$RC"
assert_out "Kein Storage hat genug freien Platz"
assert_no_file "$HS/ct_242.create"

t "storage explizit vorgegeben"
reset_state
run_install --non-interactive --id 243 --storage local-lvm
assert_exit 0 "$RC"
assert_out "Storage 'local-lvm' explizit vorgegeben"
assert_fcontains "$HS/ct_243.create" "--rootfs local-lvm:4"

t "storage explizit unbekannt"
reset_state
run_install --non-interactive --id 243 --storage gibtEsNicht
assert_nonzero "$RC"
assert_out "existiert nicht"

t "storage inaktiv wird übersprungen"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     inactive      71126168        22400000        48726168   31.49%
local-lvm     lvmthin     active       165195776        22000000       143195776   13.32%
EOF
run_install --non-interactive --id 244
assert_exit 0 "$RC"
assert_out "Storage automatisch gewählt: local-lvm"
assert_fcontains "$HS/ct_244.create" "--rootfs local-lvm:4"

t "storage PVE-9 KiB-Format"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        22400000        48726168   31.49%
local-lvm     lvmthin     active       165195776        22000000       143195776   13.32%
EOF
run_install --non-interactive --id 245
assert_exit 0 "$RC"
assert_out "local-lvm (Thin-Pool, 136.6 GB frei)"

t "storage Bytes-Format (ältere PVE)"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total     Used     Available     %
local             dir     active  72882350000  22000000000  50882350000  30.18%
local-lvm     lvmthin     active 170000000000  22000000000 148000000000  12.94%
EOF
run_install --non-interactive --id 246
assert_exit 0 "$RC"
assert_out "Storage automatisch gewählt: local-lvm (Thin-Pool, 137.8 GB frei)"

t "storage Reserve-Regel: thin fast voll, dir knapp genug"
reset_state
cat > "$HS/pvesm_rows" <<'EOF'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        71126168        66000000         5126168   93.00%
local-lvm     lvmthin     active       165195776       150000000        15195776   90.80%
EOF
run_install --non-interactive --id 247
assert_exit 0 "$RC"
assert_out "Storage automatisch gewählt: local (4.9 GB frei)"

# ── 5) Template-Szenarien ───────────────────────────────────────────────────
t "template arch-filter (arm64-Host bricht ab)"
reset_state
echo arm64 > "$HS/arch"
run_install --non-interactive --id 248
assert_exit 1 "$RC"
assert_out "nur für x86_64"
assert_no_file "$HS/ct_248.create"

t "template download fehlgeschlagen"
reset_state
touch "$HS/download_fail"
run_install --non-interactive --id 249
assert_exit 1 "$RC"
assert_out "wurde nicht in 'local' gefunden"
assert_no_file "$HS/ct_249.create"

# ── 6) ID-Kollisionen, One-Liner-Formen ────────────────────────────────────
t "S3-Connector Download fehlgeschlagen -> Warnung, Installation läuft weiter"
reset_state
touch "$HS/s3_download_fail"
run_install --non-interactive --id 2491
assert_exit 0 "$RC"
assert_out "S3-Sync-Connector konnte nicht geladen werden"
assert_no_file "$MK/opt/openboard/connectors/s3/connector.json"
assert_file "$MK/opt/openboard/openboard"
assert_out "Connector-Scheduler läuft (openboard-connectors)"

t "S3-Connector SHA-Mismatch (v0.3.0) -> Abbruch"
reset_state
touch "$HS/s3_corrupt"
run_install --non-interactive --id 2492
assert_exit 1 "$RC"
assert_out "S3-Sync-Connector: SHA256-Prüfsumme stimmt nicht"
assert_no_file "$MK/opt/openboard/connectors/s3/connector.json"

t "S3-Connector neuere Version: keine gepinnte Prüfsumme -> Warnung, ok"
reset_state
echo v0.5.0 > "$HS/latest_tag"
run_install --non-interactive --id 2493
assert_exit 0 "$RC"
assert_out "keine gepinnte Prüfsumme für v0.5.0"
assert_file "$MK/opt/openboard/connectors/s3/connector.json"

t "ID-Kollision mit VM"
reset_state
cat > "$HS/qm_list" <<'EOF'
       150 VerkaufBareInstanz   stopped    4096              32.00 0
EOF
echo 150 > "$HS/nextid"
run_install --non-interactive
assert_exit 0 "$RC"
if [[ -f "$HS/ct_151.create" ]]; then pass "ID 150 (VM) übersprungen → 151"; else fail "kein ct_151.create (150 belegt durch VM)"; fi

t "ID-Kollision mit fremdem CT (anderer Hostname) -> Abbruch"
reset_state
echo "running" > "$HS/ct_150.status"
echo "rybbit" > "$HS/ct_150.hostname"
echo 150 > "$HS/nextid"
run_install --non-interactive --id 150
assert_exit 1 "$RC"
assert_out "ist bereits belegt"
assert_no_calls "pct create 150"

t "one-liner mit --"
reset_state
code=$(cat "$UNDER_TEST")
run_install_bc() {
    local out rc
    out=$(env PATH="$HOSTBIN:$PATH" HARNESS_STATE="$HS" OPENBOARD_LOG_FILE="$MK/logs/installer.log" \
        bash -c "$code" "$@" 2>&1)
    rc=$?
    printf '%s\n' "$out" > "$CUR_DIR/out.log"
    RC=$rc
}
run_install_bc -- --non-interactive --id 250
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_250.create" "--hostname openboard"

t "one-liner ohne Trenner (\$0=--non-interactive)"
reset_state
run_install_bc --non-interactive --id 251
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_251.create" "--hostname openboard"

t "one-liner \$0-Fallback (--id als \$0)"
reset_state
run_install_bc --id 252 --non-interactive
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_252.create" "--hostname openboard"

t "one-liner mit überzähligem Anführungszeichen"
reset_state
run_install_bc -- --non-interactive --id 253 '"'
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_253.create" "--hostname openboard"

t "Optionen mit = (--port=9090 --id=254)"
reset_state
run_install --non-interactive --id=254 --port=9090
assert_exit 0 "$RC"
assert_out "http://10.120.5.42:9090/vnc.html"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "Environment=GUI_PORT=9090"
assert_fcontains "$MK/var/log/openboard-setup.log" "noVNC antwortet auf Port 9090"

t "Custom-Optionen: hostname/cores/memory/rootfs/ip/gateway/screen/port/vnc"
reset_state
run_install --non-interactive --id 255 --hostname board --cores 4 --memory 3072 --rootfs 6 \
    --ip 10.20.30.40/24 --gateway 10.20.30.1 --screen 1600x1000 --port 9091 --vnc-password "Ab12Cd34"
assert_exit 0 "$RC"
c="$HS/ct_255.create"
assert_fcontains "$c" "--hostname board"
assert_fcontains "$c" "--cores 4"
assert_fcontains "$c" "--memory 3072"
assert_fcontains "$c" "--rootfs local-lvm:6"
assert_fcontains "$c" "--net0 name=eth0,bridge=vmbr0,ip=10.20.30.40/24,gw=10.20.30.1"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "Environment=GUI_PORT=9091"
assert_fcontains "$MK/etc/systemd/system/openboard-gui.service" "Environment=GUI_SCREEN=1600x1000"
assert_fcontains "$MK/var/log/openboard-setup.log" "noVNC antwortet auf Port 9091"
assert_out "VNC-Passwort  : Ab12Cd34"
assert_fcontains "$MK/var/lib/openboard/.vncpass" "RFB:Ab12Cd34"
assert_out "http://10.20.30.40:9091/vnc.html"
assert_out "4 vCPU, 3072 MB RAM, 6G Disk"

t "Env-Variablen (CTID CPU RAM DISK PORT VNC_PASSWORD)"
reset_state
out=$(env PATH="$HOSTBIN:$PATH" HARNESS_STATE="$HS" OPENBOARD_LOG_FILE="$MK/logs/installer.log" \
    CTID=256 CPU=2 RAM=1536 DISK=5 PORT=9092 VNC_PASSWORD="EnvPass1" \
    bash "$UNDER_TEST" --non-interactive 2>&1)
RC=$?
printf '%s\n' "$out" > "$CUR_DIR/out.log"
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_256.create" "--memory 1536"
assert_fcontains "$HS/ct_256.create" "--rootfs local-lvm:5"
assert_out "http://10.120.5.42:9092/vnc.html"
assert_out "VNC-Passwort  : EnvPass1"

# ── 7) Version/Checksumme ───────────────────────────────────────────────────
t "latest mit API-digest"
reset_state
echo v0.9.9 > "$HS/latest_tag"
run_install --non-interactive --id 260
assert_exit 0 "$RC"
assert_out "Version: v0.9.9"
assert_out "releases/download/v0.9.9/OpenBoard-linux-x86_64.tar.gz"
assert_fcontains "$MK/opt/openboard/VERSION" "v0.9.9"

t "Version pinnen (--version 0.3.0)"
reset_state
run_install --non-interactive --id 261 --version 0.3.0
assert_exit 0 "$RC"
assert_out "Version: v0.3.0"
assert_out "releases/download/v0.3.0/OpenBoard-0.3.0-linux-x86_64.tar.gz"
assert_calls 1 "releases/tags/v0.3.0"

t "SHA256-Mismatch bricht ab, nichts installiert"
reset_state
echo "sha256:0000000000000000000000000000000000000000000000000000000000000000" > "$HS/fixture_digest"
run_install --non-interactive --id 262
assert_exit 1 "$RC"
assert_out "SHA256-Prüfsumme stimmt nicht"
assert_no_file "$MK/opt/openboard/openboard"
assert_no_file "$HS/svc_openboard-gui.active"

t "API nicht erreichbar -> Fallback v0.3.0 + gepinnter SHA (Mismatch mit Fixture)"
reset_state
touch "$HS/api_fail"
run_install --non-interactive --id 263
assert_exit 1 "$RC"
assert_out "Fallback v0.3.0"
assert_out "SHA256-Prüfsumme stimmt nicht"
assert_no_file "$MK/opt/openboard/openboard"

t "API ohne digest, latest -> Fallback v0.3.0 (gepinnter SHA)"
reset_state
touch "$HS/api_no_digest"
echo v0.3.0 > "$HS/latest_tag"
run_install --non-interactive --id 264
assert_exit 1 "$RC"
assert_out "Version: v0.3.0"
assert_out "SHA256-Prüfsumme stimmt nicht"

t "gepinnte unbekannte Version ohne API -> Abbruch ohne Download"
reset_state
touch "$HS/api_fail"
run_install --non-interactive --id 265 --version 1.2.3
assert_exit 1 "$RC"
assert_out "Keine SHA256-Prüfsumme"
assert_no_calls "https://github.com/igorsyrbu/openboard/releases/download/v1.2.3"

t "Download fehlgeschlagen"
reset_state
touch "$HS/inner_download_fail"
run_install --non-interactive --id 266
assert_nonzero "$RC"
assert_out "Setup-Fehler"
assert_no_file "$MK/opt/openboard/openboard"

# ── 8) Fehlerketten / Verifikationsfehler ───────────────────────────────────
t "pct create schlägt fehl -> ERR-Trap mit Phase"
reset_state
touch "$HS/create_fail"
run_install --non-interactive --id 270
assert_nonzero "$RC"
assert_out "Installationsfehler"
assert_out "Exit-Code"
assert_out "Phase: Container-Erstellung"

t "onboot wird nicht gesetzt -> Abbruch"
reset_state
touch "$HS/set_onboot_fail"
run_install --non-interactive --id 271
assert_exit 1 "$RC"
assert_out "onboot konnte nicht auf 1 gesetzt werden"

t "Service startet nicht -> Diagnose"
reset_state
mkdir -p "$MK/var/lib/openboard/data" "$MK/usr/share/novnc"
echo 000 > "$HS/novnc_code"
run_install --non-interactive --id 272
assert_exit 1 "$RC"
assert_out "Diagnose"
assert_out "Installation unvollständig"

t "HTTP-Code 503 -> Verifikation scheitert"
reset_state
echo 503 > "$HS/novnc_code"
run_install --non-interactive --id 273
assert_exit 1 "$RC"
assert_out "noVNC antwortet nicht auf Port 8090 (letzter HTTP-Code: 503)"

t "GUI-Prozess fehlt -> Verifikation scheitert"
reset_state
touch "$HS/pgrep_fail"
run_install --non-interactive --id 274
assert_exit 1 "$RC"
assert_out "OpenBoard-GUI-Prozess läuft nicht"

t "apt update fehlgeschlagen -> Fehlerkette"
reset_state
touch "$HS/apt_update_fail"
run_install --non-interactive --id 275
assert_nonzero "$RC"
assert_out "apt-Versuch 1 fehlgeschlagen"
assert_out "apt-Versuch 5 fehlgeschlagen"
assert_out "Setup-Fehler"

# ── 9) Update ───────────────────────────────────────────────────────────────
t "update auf bestehendem CT (Daten + VNC-Passwort bleiben)"
reset_state
run_install --non-interactive --id 280 --vnc-password "OldPass1"
assert_exit 0 "$RC"
pass_before=$(cat "$MK/var/lib/openboard/.vncpass")
mkdir -p "$MK/var/lib/openboard/data/attachments"
printf '{"sentinel":true}\n' > "$MK/var/lib/openboard/data/OpenBoard.sqlite"
printf 'datei' > "$MK/var/lib/openboard/data/attachments/a.txt"
echo v0.4.0 > "$HS/latest_tag"
run_install --update
assert_exit 0 "$RC"
assert_out "Version: v0.4.0"
assert_out "Update auf v0.4.0 abgeschlossen"
assert_fcontains "$MK/var/lib/openboard/data/OpenBoard.sqlite" "sentinel"
assert_file "$MK/var/lib/openboard/data/attachments/a.txt"
assert_fcontains "$MK/opt/openboard/VERSION" "v0.4.0"
assert_file "$MK/opt/openboard/connectors/s3/connector.json"
assert_file "$MK/etc/systemd/system/openboard-connectors.service"
[[ "$(cat "$MK/var/lib/openboard/.vncpass")" == "$pass_before" ]] && pass "VNC-Passwort unverändert" || fail "VNC-Passwort geändert"
assert_out "VNC-Passwort  : (unverändert"

t "update mit neuem VNC-Passwort (--vnc-password)"
reset_state
run_install --non-interactive --id 281 --vnc-password "FirstPw1"
assert_exit 0 "$RC"
run_install --update --vnc-password "NewPw234"
assert_exit 0 "$RC"
assert_fcontains "$MK/var/lib/openboard/.vncpass" "RFB:NewPw234"
assert_out "VNC-Passwort  : NewPw234"

t "update startet gestoppten CT"
reset_state
run_install --non-interactive --id 282
assert_exit 0 "$RC"
echo stopped > "$HS/ct_282.status"
run_install --update
assert_exit 0 "$RC"
assert_out "war gestoppt"
[[ "$(cat "$HS/ct_282.status")" == "running" ]] && pass "CT nach Update running" || fail "CT status $(cat "$HS/ct_282.status")"

t "update auf nicht existierendem CT"
reset_state
run_install --update --id 283
assert_exit 1 "$RC"
assert_out "existiert nicht"

t "update findet CT über Hostname"
reset_state
run_install --non-interactive --id 284
assert_exit 0 "$RC"
run_install --update
assert_exit 0 "$RC"
assert_out "Container 284 (openboard) automatisch gefunden"

t "existierender eigener CT + Install-Aufruf -> Update (non-interactive)"
reset_state
run_install --non-interactive --id 285
assert_exit 0 "$RC"
rm -f "$HS/create_count"
run_install --non-interactive
assert_exit 0 "$RC"
assert_out "existiert bereits"
[[ ! -f "$HS/create_count" ]] && pass "kein zweites pct create" || fail "pct create erneut aufgerufen: $(cat "$HS/create_count")"

# ── 10) Status ──────────────────────────────────────────────────────────────
t "status (laufend)"
reset_state
run_install --non-interactive --id 290
assert_exit 0 "$RC"
run_install --status --id 290
assert_exit 0 "$RC"
assert_out "Zustand   : running"
assert_out "Service   : active (openboard-gui) · active (openboard-connectors)"
assert_out "HTTP 200 → http://10.120.5.42:8090/vnc.html"
assert_out "GUI       : läuft · Store: vorhanden · CLI: vorhanden"
assert_out "Version   : v0.3.0"

t "status findet CT über Hostname"
reset_state
run_install --non-interactive --id 291
assert_exit 0 "$RC"
run_install --status
assert_exit 0 "$RC"
assert_out "Container 291 (openboard) automatisch gefunden"

t "status ohne CT -> Fehler"
reset_state
run_install --status --non-interactive
assert_exit 1 "$RC"
assert_out "Kein Container 'openboard' gefunden"

t "status Service inaktiv -> exit 1"
reset_state
run_install --non-interactive --id 292
assert_exit 0 "$RC"
rm -f "$HS/svc_openboard-gui.active"
run_install --status --id 292
assert_exit 1 "$RC"
assert_out "Service   : inactive"

# ── 11) Uninstall ───────────────────────────────────────────────────────────
t "uninstall non-interactive ohne --yes -> Abbruch"
reset_state
run_install --non-interactive --id 300
assert_exit 0 "$RC"
run_install --uninstall --non-interactive --id 300
assert_exit 1 "$RC"
assert_out "benötigt --yes"
assert_file "$HS/ct_300.status"

t "uninstall mit --yes"
reset_state
run_install --non-interactive --id 301
assert_exit 0 "$RC"
run_install --uninstall --yes --id 301
assert_exit 0 "$RC"
assert_out "Container 301 (OpenBoard) entfernt"
assert_no_file "$HS/ct_301.status"
assert_fcontains "$HS/destroy.log" "destroy 301 --purge"

t "uninstall: CT lässt sich nicht stoppen -> Fehler statt destroy"
reset_state
run_install --non-interactive --id 305
assert_exit 0 "$RC"
touch "$HS/stop_fail"
run_install --uninstall --yes --id 305
assert_exit 1 "$RC"
assert_out "ließ sich nicht stoppen"
assert_no_file "$HS/destroy.log"

t "uninstall findet CT über Hostname"
reset_state
run_install --non-interactive --id 302
assert_exit 0 "$RC"
run_install --uninstall --yes
assert_exit 0 "$RC"
assert_no_file "$HS/ct_302.status"

t "uninstall auf nicht existierendem CT"
reset_state
run_install --uninstall --yes --id 303
assert_exit 1 "$RC"
assert_out "existiert nicht"

# ── 12) Debug / Logging ─────────────────────────────────────────────────────
t "debug-Trace"
reset_state
run_install --non-interactive --id 310 --debug
assert_exit 0 "$RC"
assert_out_re "\+ (curl|pct|pvesm|pveam)"

t "Logdatei wird geschrieben"
reset_state
rm -f "$MK/logs/installer.log"
run_install --non-interactive --id 311
assert_exit 0 "$RC"
assert_file "$MK/logs/installer.log"

# ── 13) Interaktive Prompts (per stdin) ─────────────────────────────────────
t "interaktiv: Defaults + Passwörter"
reset_state
out=$(printf '\n\n\n\nj\n\n\n\nVncPass1\nVncPass1\n' | env PATH="$HOSTBIN:$PATH" HARNESS_STATE="$HS" \
    OPENBOARD_LOG_FILE="$MK/logs/installer.log" bash "$UNDER_TEST" 2>&1)
RC=$?
printf '%s\n' "$out" > "$CUR_DIR/out.log"
assert_exit 0 "$RC"
assert_out "VNC-Passwort  : VncPass1"
assert_fcontains "$MK/var/lib/openboard/.vncpass" "RFB:VncPass1"

# ── 14) Host-Arch / Template-Arch Filter ────────────────────────────────────
t "arch-filter: nur amd64-Template, kein arm64"
reset_state
run_install --non-interactive --id 320
assert_exit 0 "$RC"
assert_fcontains "$HS/ct_320.create" "debian-13-standard_13.6-1_amd64.tar.zst"

# ── 15) Zusammenfassung / RAW_URL ───────────────────────────────────────────
t "summary nutzt RAW_URL statt \$0"
reset_state
run_install --non-interactive --id 330
assert_exit 0 "$RC"
if /bin/grep -q '\$0' "$CUR_DIR/out.log"; then fail "Summary enthält \$0"; else pass "Summary ohne \$0"; fi
assert_out "wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenBoard-Proxmox/main/install/openboard.sh"

# ── 16) Shell-Hygiene ───────────────────────────────────────────────────────
t "bash -n + shellcheck"
if bash -n "$SCRIPT" 2>/dev/null; then pass "bash -n Installer OK"; else fail "bash -n Installer"; fi
if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck -S warning "$SCRIPT" >/dev/null 2>&1; then pass "shellcheck Installer clean"; else fail "shellcheck Installer"; fi
else
    pass "shellcheck nicht installiert (übersprungen)"
fi
if bash -n "$MK/root/openboard-setup.sh" 2>/dev/null; then pass "bash -n Inner-Script OK (letzter Lauf)"; else
    # nach reset_state ggf. kein Inner-Script – neu erzeugen über Installationslauf
    reset_state; run_install --non-interactive --id 331 >/dev/null 2>&1 || true
    if bash -n "$MK/root/openboard-setup.sh" 2>/dev/null; then pass "bash -n Inner-Script OK"; else fail "bash -n Inner-Script"; fi
fi

# ═══════════════════════════════════════════════════════════════════════════
echo
echo "══════════════════════════════════════════════"
echo "  PASSED: $PASSED   FAILED: $FAILED   CASES: $CASE_N"
echo "══════════════════════════════════════════════"
if ((FAILED > 0)); then
    echo "ERGEBNIS: FEHLGESCHLAGEN"
    exit 1
fi
echo "ERGEBNIS: ALLE CASES GRÜN"
