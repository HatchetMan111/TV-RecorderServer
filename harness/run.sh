#!/usr/bin/env bash
# shellcheck disable=SC2329  # Trap-/Assertions-Helfer werden indirekt aufgerufen
# =============================================================================
#  🧪 TVRecorder-Proxmox – Mock-Harness
#  Testet install/tvrecorder.sh End-to-End gegen eine gemockte Proxmox-Umgebung:
#   - `unshare -rm` + `setpriv` mappt den Harness-User auf root (EUID-Prüfung)
#   - pct/pvesh/pveam/pvesm/wget/curl/apt-get/docker/systemctl als Mocks
#   - Inner-Script läuft ECHT gegen einen Mock-Root (Pfade umgeschrieben)
#   - prüft CT-Erstellung, Compose/.env, M3U/EPG-Vorladen, Docker-Pull/Up,
#     Health-Warte, --recordings-path, Update/Status/Uninstall, Fehlerpfade,
#     Download-Pfad (GitHub + jsDelivr-Fallback)
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/tvrecorder.sh"
INNER="$ROOT/install/tvrecorder-inner.sh"
COMPOSE="$ROOT/deploy/docker-compose.yml"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }
[[ -f "$INNER" ]] || { echo "✘ Inner-Script nicht gefunden: $INNER"; exit 1; }
[[ -f "$COMPOSE" ]] || { echo "✘ Compose-Datei nicht gefunden: $COMPOSE"; exit 1; }
command -v unshare >/dev/null 2>&1 || { echo "✘ unshare fehlt (util-linux)"; exit 1; }

MK=$(mktemp -d /tmp/tvr-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
    if [[ "$KEEP" == "1" ]]; then
        echo "(Behalten: $MK)"
    else
        rm -rf "$MK"
    fi
}
trap cleanup EXIT

HS="$MK/state"
HOSTBIN="$MK/bin-host"
INNERBIN="$MK/bin-inner"
CASES="$MK/cases"
MOCKROOT="$MK/mockroot"
mkdir -p "$HS" "$HOSTBIN" "$INNERBIN" "$CASES" "$MOCKROOT" "$MK/repo/install" "$MK/repo/deploy"
cp "$INNER" "$MK/repo/install/tvrecorder-inner.sh"
cp "$COMPOSE" "$MK/repo/deploy/docker-compose.yml"

CT_IP="10.120.5.42"
echo "$CT_IP" > "$HS/ct_ip"
: > "$HS/ct_list"
echo "x86_64" > "$HS/host_arch"

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""; N=0
pass() { PASSED=$((PASSED+1)); echo "  ✔ $CUR_NAME – $1"; }
fail() { FAILED=$((FAILED+1)); echo "  ✘ $CUR_NAME – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }

t() { N=$((N+1)); CUR_NAME="$1"; CUR_DIR=$(mktemp -d "$CASES/case.$(printf %02d $N).XXXXXX"); }

assert_exit() {
    local want="$1" got="$2"
    if [[ "$got" == "$want" ]]; then pass "exit=$got (erwartet $want)"; else fail "exit=$got, erwartet $want"; fi
}
assert_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"
    else fail "Ausgabe enthält NICHT: $1"; fi
}
assert_out_re() {
    if /bin/grep -qE -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe matcht: $1"
    else fail "Ausgabe matcht NICHT: $1"; fi
}
assert_no_out() {
    if /bin/grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (sollte nicht): $1"
    else pass "Ausgabe enthält nicht: $1"; fi
}
assert_file() {
    if [[ -f "$1" ]]; then pass "Datei: ${1#"$MOCKROOT"}"; else fail "Datei fehlt: ${1#"$MOCKROOT"}"; fi
}
assert_dir() {
    if [[ -d "$1" ]]; then pass "Verzeichnis: ${1#"$MOCKROOT"}"; else fail "Verzeichnis fehlt: ${1#"$MOCKROOT"}"; fi
}
assert_no_file() {
    if [[ -f "$1" ]]; then fail "Datei existiert (sollte nicht): ${1#"$MOCKROOT"}"; else pass "Datei fehlt (korrekt): ${1#"$MOCKROOT"}"; fi
}
assert_fcontains() {
    if [[ -f "$1" ]] && /bin/grep -qF -- "$2" "$1"; then pass "${1#"$MOCKROOT"} enthält: $2"
    else fail "${1#"$MOCKROOT"} enthält NICHT: $2"; fi
}
assert_fregex() {
    if [[ -f "$1" ]] && /bin/grep -qE -- "$2" "$1"; then pass "${1#"$MOCKROOT"} matcht: $2"
    else fail "${1#"$MOCKROOT"} matcht NICHT: $2"; fi
}
assert_calls() { # COUNT needle im Host-Call-Log
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"; else fail "Calls <$want: $needle (ist $got)"; fi
}
assert_calls_eq() { # EXACT needle im Host-Call-Log
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -eq "$want" ]]; then pass "Calls =$want: $needle"; else fail "Calls ≠$want: $needle (ist $got)"; fi
}
assert_docker() { # COUNT needle im Docker-Call-Log
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/docker_calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Docker-Calls ≥$want: $needle (ist $got)"; else fail "Docker-Calls <$want: $needle (ist $got)"; fi
}
assert_docker_eq() {
    local want="$1" needle="$2" got
    got=$(/bin/grep -cF -- "$needle" "$HS/docker_calls.log" 2>/dev/null || true)
    if [[ "$got" -eq "$want" ]]; then pass "Docker-Calls =$want: $needle"; else fail "Docker-Calls ≠$want: $needle (ist $got)"; fi
}

reset_state() { # frischer CT-Zustand für den nächsten Case
    : > "$HS/ct_list"; : > "$HS/calls.log"; : > "$HS/docker_calls.log"
    rm -f "$HS"/ct_*.status "$HS"/ct_*.create "$HS"/ct_*.hostname "$HS"/ct_*.dhcp "$HS"/ct_*.mp0
    rm -f "$HS"/*_fail "$HS"/*_down "$HS"/inner_nomarker "$HS"/stack_up "$HS"/enabled_units \
          "$HS"/docker_active "$HS"/template_downloaded "$HS"/pveam_empty "$HS"/nextid \
          "$HS"/no_thin "$HS"/pvesm_fail "$HS"/raw_fail "$HS"/epg_doh_only
    rm -rf "$HS/templates" "${MOCKROOT:?}"/*
    mkdir -p "$MOCKROOT/etc/systemd/system" "$MOCKROOT/var/log" "$MOCKROOT/root" "$MOCKROOT/opt"
    printf 'VERSION_CODENAME=trixie\n' > "$MOCKROOT/etc/os-release"
    # nacktes Debian im Container: weder curl noch docker in der Inner-Fakebin
    rm -f "$INNERBIN/curl" "$INNERBIN/docker"
    echo "x86_64" > "$HS/host_arch"
}

# ── Mock-Umgebung bauen (env -i: Profil-Funktionen wie grep→ugrep meiden) ──
realbin() {
    local p b="$1"
    p=$(env -i /bin/sh -c "command -v $b" 2>/dev/null || true)
    if [[ -z "$p" || "$p" != /* ]]; then
        for p in "/usr/bin/$b" "/bin/$b" "/usr/sbin/$b" "/sbin/$b"; do
            [[ -x "$p" ]] && break
            p=""
        done
    fi
    if [[ -z "$p" ]]; then
        echo "✘ real binary fehlt: $b" >&2; exit 1
    fi
    printf '%s\n' "$p"
}
link_real() {
    local dest="$1"; shift
    local b
    for b in "$@"; do ln -sf "$(realbin "$b")" "$dest/$b"; done
}
link_real "$HOSTBIN" bash sh env awk sed grep cut head tail tr od mktemp tee openssl \
    seq cat mv cp rm mkdir chmod dirname basename sort uniq readlink date printf ls touch \
    stat id hostname tar sleep wc dpkg python3
link_real "$INNERBIN" bash sh env awk sed grep cut head tail tr od seq cat mv cp rm \
    mkdir chmod dirname basename sort uniq printf ls touch readlink stat uname \
    tee wc ln base64 tar sleep python3 dpkg test

# ══════════════════════════ Mock-Binaries ══════════════════════════════════
cat > "$MK/mock-sleep" <<'EOF'
#!/usr/bin/env bash
# Kein echtes Warten: die Warte-Schleifen des Installers zählen Versuche.
exit 0
EOF

cat > "$MK/mock-hostname" <<'EOF'
#!/usr/bin/env bash
# hostname-Mock: -I liefert die CT-IP, sonst den Hostnamen.
set -u
HS="${HARNESS_STATE:-}"
if [[ "${1:-}" == "-I" ]]; then
    /bin/cat "${HS:+$HS/}ct_ip" 2>/dev/null || echo "10.120.5.42"
    exit 0
fi
echo "tvrecorder"
exit 0
EOF

cat > "$MK/mock-getent" <<'EOF'
#!/usr/bin/env bash
# DNS-Mock: ok | fail
set -u
HS="${HARNESS_STATE:?}"
if [[ -f "$HS/getent_fail" ]]; then exit 2; fi
exit 0
EOF

cat > "$MK/mock-dpkg" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:-}"
case "${1:-}" in
    --print-architecture)
        arch=$(/bin/cat "$HS/host_arch" 2>/dev/null || echo x86_64)
        case "$arch" in aarch64|arm64) echo "arm64" ;; *) echo "amd64" ;; esac
        exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$MK/mock-chown" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "chown $*" >> "$HS/calls.log" 2>/dev/null || true
exit 0
EOF

cat > "$MK/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
# pvesh-Mock: nächste freie ID (Fixture nextid), sonst 214.
set -u
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
if [[ -s "$HS/nextid" ]]; then /bin/cat "$HS/nextid"; else echo 214; fi
exit 0
EOF

cat > "$MK/mock-pct" <<'EOF'
#!/usr/bin/env bash
# pct-Mock: State in $HARNESS_STATE, Mock-Root = $MKROOT
set -u
HS="${HARNESS_STATE:?HARNESS_STATE fehlt}"
MKROOT="${MKROOT:?MKROOT fehlt}"
MKROOT_HARNESS="$(dirname "$MKROOT")"
INNERBIN="${HARNESS_MK:-$MKROOT_HARNESS}/bin-inner"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"
case "$cmd" in
    list)
        printf 'VMID       Status     Lock Name\n'
        [[ -s "$HS/ct_list" ]] && /bin/cat "$HS/ct_list"
        exit 0 ;;
    status)
        id="${2:-}"
        f="$HS/ct_${id}.status"
        [[ -f "$f" ]] || exit 2
        echo "status: $(/bin/cat "$f")"; exit 0 ;;
    config)
        id="${2:-}"
        [[ -f "$HS/ct_${id}.status" ]] || exit 2
        echo "hostname: $(/bin/cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
        if [[ -f "$HS/ct_${id}.dhcp" ]]; then echo "net0: name=eth0,bridge=vmbr0,ip=dhcp"; fi
        if [[ -f "$HS/ct_${id}.mp0" ]]; then echo "mp0: $(/bin/cat "$HS/ct_${id}.mp0")"; fi
        exit 0 ;;
    create)
        id="${2:-}"
        if [[ -f "$HS/create_fail" ]]; then echo "mock: create fehlgeschlagen" >&2; exit 255; fi
        tmpl="$3"
        tmpl_base="${tmpl##*/}"
        if [[ ! -f "$HS/templates/$tmpl_base" ]]; then
            echo "mock: Template $tmpl nicht vorhanden" >&2; exit 2
        fi
        hostname="ct-$id"; prev=""
        for a in "$@"; do
            if [[ "$prev" == "--hostname" ]]; then hostname="$a"; fi
            prev="$a"
        done
        { echo "TEMPLATE=$tmpl"; echo "ARGS=$*"; } > "$HS/ct_${id}.create"
        echo "$hostname" > "$HS/ct_${id}.hostname"
        if /bin/grep -q 'ip=dhcp' <<< "$*"; then touch "$HS/ct_${id}.dhcp"; fi
        echo "$id stopped $hostname" >> "$HS/ct_list"
        echo "stopped" > "$HS/ct_${id}.status"
        exit 0 ;;
    start)
        id="${2:-}"
        [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
        echo "running" > "$HS/ct_${id}.status"
        /bin/sed -i "s|^$id .*|$id running $(/bin/cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
        exit 0 ;;
    stop)
        id="${2:-}"
        [[ -f "$HS/ct_${id}.status" ]] || exit 2
        echo "stopped" > "$HS/ct_${id}.status"
        /bin/sed -i "s|^$id .*|$id stopped $(/bin/cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)|" "$HS/ct_list"
        exit 0 ;;
    destroy)
        id="${2:-}"
        /bin/sed -i "/^$id /d" "$HS/ct_list"
        /bin/rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}".hostname "$HS/ct_${id}".dhcp "$HS/ct_${id}".mp0
        exit 0 ;;
    set)
        id="${2:-}"; shift 2
        if [[ "${1:-}" == "-mp0" && -n "${2:-}" ]]; then
            echo "$2" > "$HS/ct_${id}.mp0"
        fi
        exit 0 ;;
    push)
        src="$3"; dst="$4"
        /bin/mkdir -p "$MKROOT$(dirname "$dst")"
        /bin/sed -e "s|/opt/tvrecorder|$MKROOT/opt/tvrecorder|g" \
                 -e "s|/etc/|$MKROOT/etc/|g" \
                 -e "s|/root/|$MKROOT/root/|g" \
                 -e "s|/var/log/|$MKROOT/var/log/|g" "$src" > "$MKROOT$dst"
        exit 0 ;;
    exec)
        id="${2:-}"; shift 2
        [[ "${1:-}" == "--" ]] && shift
        if [[ ! -f "$HS/ct_${id}.status" || "$(/bin/cat "$HS/ct_${id}.status" 2>/dev/null)" != "running" ]]; then
            echo "mock: CT $id läuft nicht" >&2
            echo "pct exec $id (ABGELEHNT – CT gestoppt)" >> "$HS/calls.log"
            exit 255
        fi
        if [[ -f "$HS/exec_fail" ]]; then echo "mock: exec erzwingt Fehler" >&2; exit 255; fi
        envs=()
        if [[ "${1:-}" == "env" ]]; then
            shift
            while [[ $# -gt 0 && "${1:-}" == *=* ]]; do envs+=("$1"); shift; done
        fi
        rewrite_path() {
            local a="$1"
            a="${a//\/opt\/tvrecorder/$MKROOT/opt/tvrecorder}"
            a="${a//\/etc\//$MKROOT/etc/}"
            a="${a//\/root\//$MKROOT/root/}"
            a="${a//\/var\/log\//$MKROOT/var/log/}"
            printf '%s' "$a"
        }
        newargs=()
        for a in "$@"; do newargs+=("$(rewrite_path "$a")"); done
        newenvs=()
        for a in ${envs[@]+"${envs[@]}"}; do
            k="${a%%=*}"; v="${a#*=}"
            case "$v" in
                /opt/tvrecorder*|/root/*|/etc/*|/var/log/*) v="$MKROOT$v" ;;
            esac
            newenvs+=("$k=$v")
        done
        if [[ "${HARNESS_DEBUG:-0}" == "1" ]]; then
            { echo "=== pct exec $id: $*"; echo "PATH=$INNERBIN"; } >> "$HS/debug.log"
        fi
        exec env -i PATH="$INNERBIN" \
            HARNESS_STATE="$HS" MKROOT="$MKROOT" HARNESS_MK="$MKROOT_HARNESS" \
            HOME="$MKROOT/root" TERM=dumb LANG=C.UTF-8 LC_ALL=C.UTF-8 \
            ${newenvs[@]+"${newenvs[@]}"} \
            "${newargs[@]}"
        ;;
    *) exit 0 ;;
esac
EOF

cat > "$MK/mock-pveam" <<'EOF'
#!/usr/bin/env bash
# pveam-Mock: Templates aus $HS/templates; available listet amd64 + arm64.
set -u
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
case "${1:-}" in
    list)
        if [[ -d "$HS/templates" ]]; then
            for f in "$HS"/templates/*.tar.zst; do
                [[ -e "$f" ]] || continue
                echo "vztmpl/$(basename "$f")  123456789"
            done
        fi
        exit 0 ;;
    available)
        if [[ ! -f "$HS/pveam_empty" ]]; then
            echo "system          debian-13-standard_13.6-1_amd64.tar.zst  123456789"
            echo "system          debian-13-standard_13.9-1_arm64.tar.zst  123456789"
        fi
        exit 0 ;;
    download)
        [[ -f "$HS/pveam_empty" ]] && exit 1
        name="${3:-}"
        /bin/mkdir -p "$HS/templates"
        /bin/touch "$HS/templates/$name"
        exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$MK/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
# pvesm-Mock: local = dir (klein), local-lvm = lvmthin (groß), zfs = zfspool.
set -u
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
if [[ -f "$HS/pvesm_fail" ]]; then exit 1; fi
if [[ -f "$HS/no_thin" ]]; then
    printf 'Name            Type     Status           Total            Used       Available        %%\n'
    printf 'local           dir      active        20971520         3145728        17825792   15.00%%\n'
else
    printf 'Name            Type     Status           Total            Used       Available        %%\n'
    printf 'local           dir      active        20971520         3145728        17825792   15.00%%\n'
    printf 'local-lvm    lvmthin     active       164626432        10485760       154140672    6.37%%\n'
    printf 'zfs          zfspool     active       209715200        52428800       157286400   25.00%%\n'
fi
exit 0
EOF

cat > "$MK/mock-curl" <<'EOF'
#!/usr/bin/env bash
# curl-Mock: Docker-GPG, M3U/EPG-Vorladen und Health-Checks.
set -u
HS="${HARNESS_STATE:?}"
outfile=""; url=""; prev=""
for a in "$@"; do
    [[ "$prev" == "-o" ]] && outfile="$a"
    case "$a" in http://*|https://*) url="$a" ;; esac
    prev="$a"
done
echo "curl $*" >> "$HS/calls.log" 2>/dev/null || true

case " $* " in
    *" -w "*)
        code="200"
        if [[ -f "$HS/health_down" ]]; then code="000"; fi
        if [[ "$url" == */health ]]; then
            [[ -f "$HS/jellyfin_down" ]] && code="000"
        else
            [[ -f "$HS/dispatcharr_down" ]] && code="000"
        fi
        echo "$code"
        [[ "$code" == "000" ]] && exit 7
        exit 0 ;;
esac

case "$url" in
    *download.docker.com/linux/debian/gpg)
        [[ -f "$HS/docker_gpg_fail" ]] && exit 22
        printf -- '-----BEGIN PGP PUBLIC KEY BLOCK-----\nmock\n-----END PGP PUBLIC KEY BLOCK-----\n' > "$outfile"
        exit 0 ;;
    *iptv-org.github.io*)
        [[ -f "$HS/m3u_fail" ]] && exit 22
        printf '#EXTM3U\n#EXTINF:-1 tvg-id="DasErste.de",Das Erste\nhttp://example.invalid/ard.m3u8\n' > "$outfile"
        exit 0 ;;
    *epgshare01.online*)
        if [[ "$*" == *"--doh-url"* ]]; then
            [[ -f "$HS/epg_fail" || -f "$HS/epg_doh_fail" ]] && exit 22
            printf 'MOCK-EPG-GZIP' > "$outfile"
            exit 0
        fi
        [[ -f "$HS/epg_fail" || -f "$HS/epg_doh_only" ]] && exit 22
        printf 'MOCK-EPG-GZIP' > "$outfile"
        exit 0 ;;
    *Free-TV/IPTV*)
        [[ -f "$HS/freetv_fail" ]] && exit 22
        printf '#EXTM3U\n#EXTINF:-1 tvg-id="ABC.au" group-title="Australia",ABC\nhttp://example.invalid/abc.m3u8\n' > "$outfile"
        exit 0 ;;
    http://*|https://*)
        if [[ -n "$outfile" ]]; then
            printf 'MOCK-CUSTOM %s\n' "$url" > "$outfile"
        fi
        exit 0 ;;
esac
exit 0
EOF

cat > "$MK/mock-wget" <<'EOF'
#!/usr/bin/env bash
# wget-Mock: liefert Inner-Script/Compose aus $MK/repo (GitHub/raw + jsDelivr).
set -u
HS="${HARNESS_STATE:?}"
MK="${HARNESS_MK:-$(dirname "$HS")}"
outfile=""; url=""; prev=""
for a in "$@"; do
    if [[ "$prev" == "-O" || "$prev" == "-qLO" || "$prev" == "-qO" ]]; then outfile="$a"; fi
    case "$a" in http://*|https://*) url="$a" ;; esac
    prev="$a"
done
echo "wget $*" >> "$HS/calls.log" 2>/dev/null || true
[[ -f "$HS/wget_fail" ]] && { echo "mock-wget: Fehler erzwungen" >&2; exit 4; }
if [[ -f "$HS/raw_fail" && "$url" == *raw.githubusercontent.com* ]]; then
    echo "mock-wget: raw blockiert" >&2; exit 8
fi
[[ -n "$outfile" ]] || { echo "mock-wget: kein -O Ziel" >&2; exit 1; }
case "$url" in
    *"/install/tvrecorder-inner.sh")
        if [[ -f "$HS/inner_nomarker" ]]; then echo "kein marker" > "$outfile"; exit 0; fi
        /bin/cp "$MK/repo/install/tvrecorder-inner.sh" "$outfile"; exit 0 ;;
    *"/deploy/docker-compose.yml")
        if [[ -f "$HS/compose_fail" ]]; then echo "kaputt" > "$outfile"; exit 0; fi
        /bin/cp "$MK/repo/deploy/docker-compose.yml" "$outfile"; exit 0 ;;
esac
echo "mock-wget: unbekannte URL $url" >&2; exit 8
EOF

cat > "$MK/mock-aptget" <<'EOF'
#!/usr/bin/env bash
# apt-Mock: "installiert" curl/docker in die Inner-Fakebin (Bootstrap).
set -u
HS="${HARNESS_STATE:?}"
MK="${HARNESS_MK:-$(dirname "$HS")}"
echo "apt-get $*" >> "$HS/calls.log"
[[ "${1:-}" == "update" && -f "$HS/apt_update_fail" ]] && { echo "mock: apt update fehlgeschlagen" >&2; exit 100; }
if [[ "${1:-}" == "install" ]]; then
    for a in "$@"; do
        if [[ "$a" == "curl" ]]; then
            ln -sf "$MK/mock-curl" "$MK/bin-inner/curl"
        fi
        if [[ "$a" == "docker-ce" || "$a" == "docker-ce-cli" ]]; then
            if [[ -f "$HS/docker_install_fail" ]]; then
                echo "mock: Docker-Paket-Installation fehlgeschlagen" >&2; exit 100
            fi
            ln -sf "$MK/mock-docker" "$MK/bin-inner/docker"
        fi
    done
fi
exit 0
EOF

cat > "$MK/mock-docker" <<'EOF'
#!/usr/bin/env bash
# docker-Mock: compose config/pull/up/ps/logs + info/version.
set -u
HS="${HARNESS_STATE:?}"
echo "docker $*" >> "$HS/docker_calls.log"
sub="${1:-}"
case "$sub" in
    --version|-v) echo "Docker version 27.5.1, build mock"; exit 0 ;;
    info)
        [[ -f "$HS/docker_info_fail" ]] && exit 1
        exit 0 ;;
    compose)
        shift
        cf=""
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --project-directory|--file|-f) cf="${2:-}"; shift 2 ;;
                *) break ;;
            esac
        done
        c="${1:-}"
        case "$c" in
            version) echo "Docker Compose version v2.39.2"; exit 0 ;;
            config)
                [[ -f "$HS/docker_config_fail" ]] && exit 1
                if [[ -n "$cf" && -f "$cf" ]]; then
                    python3 -c "import sys, yaml; yaml.safe_load(open(sys.argv[1]))" "$cf"
                    exit $?
                fi
                exit 0 ;;
            pull)
                [[ -f "$HS/pull_fail" ]] && { echo "mock: pull fehlgeschlagen" >&2; exit 1; }
                exit 0 ;;
            up)
                [[ -f "$HS/up_fail" ]] && { echo "mock: up fehlgeschlagen" >&2; exit 1; }
                /bin/touch "$HS/stack_up"; exit 0 ;;
            stop|down) /bin/rm -f "$HS/stack_up"; exit 0 ;;
            ps)
                [[ -f "$HS/ps_empty" ]] && exit 0
                if [[ -f "$HS/stack_up" ]]; then
                    d="running"; [[ -f "$HS/dispatcharr_down" ]] && d="exited"
                    j="running"; [[ -f "$HS/jellyfin_down" ]] && j="exited"
                    printf 'dispatcharr %s\njellyfin %s\n' "$d" "$j"
                fi
                exit 0 ;;
            logs) echo "[mock] compose log line"; exit 0 ;;
            *) exit 0 ;;
        esac ;;
    ps)
        echo "dispatcharr running"; echo "jellyfin running"; exit 0 ;;
    logs) echo "[mock] docker log line"; exit 0 ;;
    *) exit 0 ;;
esac
EOF

cat > "$MK/mock-systemctl" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
MKROOT="${MKROOT:?}"
echo "systemctl $*" >> "$HS/calls.log"
unitdir="$MKROOT/etc/systemd/system"
sub="${1:-}"
case "$sub" in
    daemon-reload) exit 0 ;;
    enable)
        name="${2:-}"; [[ "$name" == --* ]] && name="${3:-}"
        case "$name" in
            tvrecorder-stack.service)
                [[ -f "$unitdir/tvrecorder-stack.service" ]] || { echo "mock: Unit fehlt" >&2; exit 1; }
                echo "$name" >> "$HS/enabled_units" ;;
        esac
        exit 0 ;;
    start)
        case "${2:-}" in
            docker) /bin/touch "$HS/docker_active" ;;
            tvrecorder-stack.service) /bin/touch "$HS/stack_active" ;;
        esac
        exit 0 ;;
    stop|restart) exit 0 ;;
    is-active)
        svc="${3:-${2:-}}"
        [[ "$svc" == "docker" && -f "$HS/docker_active" ]] && exit 0
        exit 3 ;;
    is-enabled)
        svc="${3:-${2:-}}"
        [[ -n "$svc" && -f "$HS/enabled_units" ]] && /bin/grep -qx "$svc" "$HS/enabled_units" && exit 0
        exit 1 ;;
    status) echo "mock: ${2:-} status"; exit 0 ;;
    *) exit 0 ;;
esac
EOF

# ── Runner: fährt den Installer in der gemockten Umgebung ──────────────────
cat > "$MK/mock-runner.sh" <<'EOF'
#!/usr/bin/env bash
set -u
export PATH="${HARNESS_PATH:-$HOSTBIN}"
if [[ "${HARNESS_REALROOT:-0}" != "1" ]] && [[ "$EUID" != "0" ]]; then
    exec /usr/bin/unshare -rm /usr/bin/setpriv --reuid 0 --regid 0 --keep-groups \
        "$HOSTBIN/bash" "$0" "$@"
fi
exec "$HOSTBIN/bash" "$SCRIPT" "$@"
EOF
cat > "$MK/mock-oneliner-runner.sh" <<'EOF'
#!/usr/bin/env bash
set -u
export PATH="${HARNESS_PATH:-$HOSTBIN}"
if [[ "${HARNESS_REALROOT:-0}" != "1" ]] && [[ "$EUID" != "0" ]]; then
    exec /usr/bin/unshare -rm /usr/bin/setpriv --reuid 0 --regid 0 --keep-groups \
        "$HOSTBIN/bash" "$0" "$@"
fi
exec "$HOSTBIN/bash" -c 'if [[ "$0" == -* ]]; then set -- "$0" "$@"; fi; exec "$0" "$@"' \
    "$SCRIPT" "$@"
EOF
chmod +x "$MK"/mock-*

enable_inner_bins() { # für Status-Cases ohne Install: curl/docker in Inner-Fakebin
    ln -sf "$MK/mock-curl"   "$INNERBIN/curl"
    ln -sf "$MK/mock-docker" "$INNERBIN/docker"
}

# Mocks NACH link_real setzen: sonst überschreibt link_real die Symlinks.
ln -sf "$MK/mock-pct"       "$HOSTBIN/pct"
ln -sf "$MK/mock-pvesh"     "$HOSTBIN/pvesh"
ln -sf "$MK/mock-pveam"     "$HOSTBIN/pveam"
ln -sf "$MK/mock-pvesm"     "$HOSTBIN/pvesm"
ln -sf "$MK/mock-wget"      "$HOSTBIN/wget"
ln -sf "$MK/mock-hostname"  "$HOSTBIN/hostname"
ln -sf "$MK/mock-dpkg"      "$HOSTBIN/dpkg"
ln -sf "$MK/mock-chown"     "$HOSTBIN/chown"
ln -sf "$MK/mock-sleep"     "$HOSTBIN/sleep"
ln -sf "$(realbin timeout)" "$HOSTBIN/timeout"

ln -sf "$MK/mock-hostname"  "$INNERBIN/hostname"
ln -sf "$MK/mock-getent"    "$INNERBIN/getent"
ln -sf "$MK/mock-dpkg"      "$INNERBIN/dpkg"
ln -sf "$MK/mock-aptget"    "$INNERBIN/apt-get"
ln -sf "$MK/mock-systemctl" "$INNERBIN/systemctl"
ln -sf "$MK/mock-sleep"     "$INNERBIN/sleep"
ln -sf "$(realbin timeout)" "$INNERBIN/timeout"

run_case() { # UMGEBUNGSVAR=… … -- args…  → setzt CUR_DIR/out.log + Exit-Code
    local out="$CUR_DIR/out.log" rc=0
    env -i \
        HARNESS_STATE="$HS" MKROOT="$MOCKROOT" SCRIPT="$SCRIPT" \
        HOSTBIN="$HOSTBIN" INNERBIN="$INNERBIN" \
        PATH="$HOSTBIN" HOME="$MOCKROOT/root" TERM=dumb \
        HARNESS_DEBUG="${HARNESS_DEBUG:-0}" HARNESS_CASE="${HARNESS_CASE:-0}" \
        "$@" > "$out" 2>&1 || rc=$?
    LAST_RC=$rc
}

# ══════════════════════════════ Cases ══════════════════════════════════════

t "Hilfe & Unbekanntes"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --help
assert_exit 0 "$LAST_RC"
assert_out "TVRecorder-Proxmox – One-Click-Installer"
assert_out "--jellyfin-port"
assert_out "--recordings-path"
assert_out "--countries"
assert_out "--free-tv-countries"
assert_out "--free-tv-world"
assert_out "--m3u-url"
assert_out "--epg-url"
assert_out "--m3u-codes"
run_case timeout 60 "$MK/mock-runner.sh" --bogus
assert_exit 1 "$LAST_RC"
assert_out "Unbekannte Option: --bogus"

t "Ungültige Argumente"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --port 99999
assert_exit 1 "$LAST_RC"; assert_out "Ungültiger Port"
run_case timeout 60 "$MK/mock-runner.sh" --port 9191 --jellyfin-port 9191
assert_exit 1 "$LAST_RC"; assert_out "dürfen nicht identisch sein"
run_case timeout 60 "$MK/mock-runner.sh" --memory 1024
assert_exit 1 "$LAST_RC"; assert_out "mindestens 2048 MB"
run_case timeout 60 "$MK/mock-runner.sh" --rootfs 4
assert_exit 1 "$LAST_RC"; assert_out "mindestens 12 GB"
run_case timeout 60 "$MK/mock-runner.sh" --hostname "schlecht name"
assert_exit 1 "$LAST_RC"; assert_out "Ungültiger Hostname"
run_case timeout 60 "$MK/mock-runner.sh" --id 42
assert_exit 1 "$LAST_RC"; assert_out "Ungültige CT-ID"
run_case timeout 60 "$MK/mock-runner.sh" --ip 10.0.0.999
assert_exit 1 "$LAST_RC"; assert_out "Oktett ungültig"
run_case timeout 60 "$MK/mock-runner.sh" --ip 10.0.0.5/33
assert_exit 1 "$LAST_RC"; assert_out "IP-Präfix"
run_case timeout 60 "$MK/mock-runner.sh" --recordings-path relativ/pfad
assert_exit 1 "$LAST_RC"; assert_out "absoluter Host-Pfad"
run_case timeout 60 "$MK/mock-runner.sh" --recordings-path /srv/../etc
assert_exit 1 "$LAST_RC"; assert_out "kein '..'"
run_case timeout 60 "$MK/mock-runner.sh" --tz "Europe/Berlin;rm"
assert_exit 1 "$LAST_RC"; assert_out "Ungültige Zeitzone"
run_case timeout 60 "$MK/mock-runner.sh" --swap abc
assert_exit 1 "$LAST_RC"; assert_out "Ungültiger numerischer Wert"
run_case timeout 60 "$MK/mock-runner.sh" --countries deu
assert_exit 1 "$LAST_RC"; assert_out "Ungültiger Ländercode: 'deu'"
run_case timeout 60 "$MK/mock-runner.sh" --countries world,de
assert_exit 1 "$LAST_RC"; assert_out "Ungültiger Ländercode: 'world'"
run_case timeout 60 "$MK/mock-runner.sh" --countries ""
assert_exit 1 "$LAST_RC"; assert_out "Leere Länderliste"
run_case timeout 60 "$MK/mock-runner.sh" --m3u-url ftp://example.test/list.m3u
assert_exit 1 "$LAST_RC"; assert_out "Ungültige M3U-URL Nr. 1"
run_case timeout 60 "$MK/mock-runner.sh" --m3u-url ""
assert_exit 1 "$LAST_RC"; assert_out "Ungültige M3U-URL Nr. 1"
run_case timeout 60 "$MK/mock-runner.sh" --epg-url "https://example.test/a b.xml"
assert_exit 1 "$LAST_RC"; assert_out "Ungültige EPG-URL Nr. 1"
run_case timeout 60 "$MK/mock-runner.sh" --free-tv-countries ""
assert_exit 1 "$LAST_RC"; assert_out "Leere Free-TV-Länderliste"
run_case timeout 60 "$MK/mock-runner.sh" --free-tv-countries "../etc"
assert_exit 1 "$LAST_RC"; assert_out "Ungültiger Free-TV-Ländercode"
run_case timeout 60 "$MK/mock-runner.sh" --free-tv-countries "de,au;rm"
assert_exit 1 "$LAST_RC"; assert_out "Ungültiger Free-TV-Ländercode"
run_case timeout 60 "$MK/mock-runner.sh" --m3u-codes ""
assert_exit 1 "$LAST_RC"; assert_out "Leere m3u.codes-Liste"
run_case timeout 60 "$MK/mock-runner.sh" --m3u-codes foo
assert_exit 1 "$LAST_RC"; assert_out "Ungültige m3u.codes-Liste: 'foo'"
run_case timeout 60 "$MK/mock-runner.sh" --m3u-codes all,world
assert_exit 1 "$LAST_RC"; assert_out "'all' bitte allein angeben"

t "Ohne Proxmox (pct fehlt)"
reset_state
mkdir -p "$MK/nopctbin"
for f in "$HOSTBIN"/*; do
    b=$(basename "$f")
    case "$b" in pct|pvesh|pveam|pvesm) continue ;; esac
    ln -sf "$f" "$MK/nopctbin/$b"
done
run_case timeout 60 env HARNESS_PATH="$MK/nopctbin" "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "Fehlende Proxmox-Werkzeuge: pct"

t "Installation (Happy Path)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 0 "$LAST_RC"
assert_out "Erstelle Container 214 (Storage: local-lvm"
assert_out "Container 214 läuft"
assert_out "Docker CE installiert"
assert_out "Docker-Daemon bereit"
assert_out "M3U vorgeladen: /data/m3us/iptv-org-de.m3u"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_DE1.xml.gz"
assert_out "Docker-Images geladen"
assert_out "Container gestartet (dispatcharr, jellyfin)"
assert_out "Container dispatcharr + jellyfin laufen"
assert_out "Dispatcharr antwortet im Container (HTTP 200 auf Port 9191)"
assert_out "Jellyfin antwortet im Container (HTTP 200 auf Port 8096/health)"
assert_out "systemd-Unit tvrecorder-stack.service aktiviert (Autostart)"
assert_out "INSTALLATION ERFOLGREICH"
assert_out "http://10.120.5.42:9191"
assert_out "http://10.120.5.42:8096"
# CT-Erstellung
assert_calls 1 "pct create 214"
assert_calls 1 "pct start 214"
assert_calls 1 "pvesh get /cluster/nextid"
assert_fcontains "$HS/ct_214.create" "TEMPLATE=local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
assert_fcontains "$HS/ct_214.create" "--hostname tvrecorder"
assert_fcontains "$HS/ct_214.create" "--cores 4"
assert_fcontains "$HS/ct_214.create" "--memory 4096"
assert_fcontains "$HS/ct_214.create" "--swap 1024"
assert_fcontains "$HS/ct_214.create" "--rootfs local-lvm:20"
assert_fcontains "$HS/ct_214.create" "bridge=vmbr0,ip=dhcp"
assert_fcontains "$HS/ct_214.create" "--features nesting=1,keyctl=1"
assert_fcontains "$HS/ct_214.create" "--unprivileged 1"
assert_fcontains "$HS/ct_214.create" "--onboot 1"
# Compose + .env + Daten
assert_fcontains "$MOCKROOT/opt/tvrecorder/docker-compose.yml" "ghcr.io/dispatcharr/dispatcharr:latest"
assert_fcontains "$MOCKROOT/opt/tvrecorder/docker-compose.yml" "jellyfin/jellyfin:latest"
assert_fcontains "$MOCKROOT/opt/tvrecorder/docker-compose.yml" "./recordings:/data/recordings"
assert_fcontains "$MOCKROOT/opt/tvrecorder/docker-compose.yml" "./data/jellyfin/config:/config"
assert_fcontains "$MOCKROOT/opt/tvrecorder/docker-compose.yml" "DISPATCHARR_ENV: aio"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^DISPATCHARR_PORT=9191$"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^JELLYFIN_PORT=8096$"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^TZ=Europe/Berlin$"
assert_dir "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us"
assert_dir "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs"
assert_dir "$MOCKROOT/opt/tvrecorder/data/jellyfin/config"
assert_dir "$MOCKROOT/opt/tvrecorder/data/jellyfin/cache"
assert_dir "$MOCKROOT/opt/tvrecorder/recordings"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-de.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_file "$MOCKROOT/etc/systemd/system/tvrecorder-stack.service"
assert_fcontains "$MOCKROOT/etc/systemd/system/tvrecorder-stack.service" "ExecStart=/usr/bin/docker compose"
assert_fcontains "$HS/enabled_units" "tvrecorder-stack.service"
assert_file "$MOCKROOT/var/log/tvrecorder-setup.log"
assert_docker 1 "compose"
assert_docker 1 "pull"
assert_docker 1 "up -d"

t "Eigene Werte (--id/--port/--jellyfin-port/--ip/--tz…) "
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --id 230 --port 9192 --jellyfin-port 8097 \
    --memory 8192 --cores 6 --swap 2048 --rootfs 40 --ip 10.120.5.55/24 \
    --bridge vmbr1 --tz UTC --hostname tvrec
assert_exit 0 "$LAST_RC"
assert_out "Erstelle Container 230"
assert_out "http://10.120.5.42:9192"
assert_out "http://10.120.5.42:8097"
assert_fcontains "$HS/ct_230.create" "--hostname tvrec"
assert_fcontains "$HS/ct_230.create" "--cores 6"
assert_fcontains "$HS/ct_230.create" "--memory 8192"
assert_fcontains "$HS/ct_230.create" "--swap 2048"
assert_fcontains "$HS/ct_230.create" "--rootfs local-lvm:40"
assert_fcontains "$HS/ct_230.create" "bridge=vmbr1,ip=10.120.5.55/24"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^DISPATCHARR_PORT=9192$"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^JELLYFIN_PORT=8097$"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^TZ=UTC$"
assert_calls_eq 0 "pct create 214"

t "--recordings-path (Host-Pfad → mp0, bleibt beim Uninstall)"
reset_state
RECPATH="$MK/recs-extern"
run_case timeout 60 "$MK/mock-runner.sh" --recordings-path "$RECPATH"
assert_exit 0 "$LAST_RC"
assert_out "Hänge Aufnahme-Pfad ein"
assert_dir "$RECPATH"
assert_calls 1 "pct set 214 -mp0 ${RECPATH},mp=/opt/tvrecorder/recordings"
assert_fcontains "$HS/ct_214.mp0" "${RECPATH},mp=/opt/tvrecorder/recordings"
assert_fcontains "$HS/calls.log" "chown 100000:100000 $RECPATH"
# zweiter Lauf: --uninstall --yes → Container weg, Host-Pfad bleibt
run_case timeout 60 "$MK/mock-runner.sh" --uninstall --yes
assert_exit 0 "$LAST_RC"
assert_out "Externer Aufnahme-Pfad bleibt erhalten: $RECPATH"
assert_dir "$RECPATH"

t "Update (bestehender CT, .env + Daten bleiben)"
reset_state
echo "214 running tvrecorder" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
mkdir -p "$MOCKROOT/opt/tvrecorder/data/dispatcharr"
printf 'DISPATCHARR_PORT=9195\nJELLYFIN_PORT=8097\nTZ=Europe/Vienna\n' > "$MOCKROOT/opt/tvrecorder/.env"
echo "bleibt" > "$MOCKROOT/opt/tvrecorder/data/dispatcharr/aufnahme-bleibt.txt"
run_case timeout 60 "$MK/mock-runner.sh" --update
assert_exit 0 "$LAST_RC"
assert_out "Update abgeschlossen"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^DISPATCHARR_PORT=9195$"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^JELLYFIN_PORT=8097$"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^TZ=Europe/Vienna$"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/aufnahme-bleibt.txt"
assert_calls_eq 0 "pct create"
assert_docker 1 "pull"
assert_docker 1 "up -d"

t "Update ohne Container"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --update
assert_exit 1 "$LAST_RC"
assert_out "Kein Container mit Hostname 'tvrecorder' gefunden"

t "Update findet gestoppten CT und startet ihn"
reset_state
echo "214 stopped tvrecorder" >> "$HS/ct_list"; echo "stopped" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
run_case timeout 60 "$MK/mock-runner.sh" --update
assert_exit 0 "$LAST_RC"
assert_out "läuft nicht (Status: stopped) – starte ihn"
assert_calls 1 "pct start 214"

t "Auto-Update bei vorhandenem Container"
reset_state
echo "214 running tvrecorder" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
mkdir -p "$MOCKROOT/opt/tvrecorder"
printf 'DISPATCHARR_PORT=9196\nJELLYFIN_PORT=8096\nTZ=Europe/Berlin\n' > "$MOCKROOT/opt/tvrecorder/.env"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 0 "$LAST_RC"
assert_out "existiert bereits (214) – Update-Modus"
assert_calls_eq 0 "pct create"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^DISPATCHARR_PORT=9196$"

t "Status (läuft)"
reset_state
enable_inner_bins
echo "214 running tvrecorder" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
mkdir -p "$MOCKROOT/opt/tvrecorder"
printf 'DISPATCHARR_PORT=9191\nJELLYFIN_PORT=8096\nTZ=Europe/Berlin\n' > "$MOCKROOT/opt/tvrecorder/.env"
touch "$HS/stack_up"
run_case timeout 60 "$MK/mock-runner.sh" --status
assert_exit 0 "$LAST_RC"
assert_out "Container:   214 (tvrecorder)"
assert_out "Status:      running"
assert_out "Dispatcharr: http://10.120.5.42:9191  (HTTP 200)"
assert_out "Jellyfin:    http://10.120.5.42:8096  (HTTP 200)"
assert_out "Quellen:     iptv-org=de, free-tv=keine, m3u-codes=keine, eigene M3U: 0, eigene EPG: 0"
assert_out "dispatcharr running"
assert_out "jellyfin running"

t "Status (CT gestoppt)"
reset_state
echo "214 stopped tvrecorder" >> "$HS/ct_list"; echo "stopped" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
run_case timeout 60 "$MK/mock-runner.sh" --status
assert_exit 0 "$LAST_RC"
assert_out "Container 214 ist nicht gestartet (stopped)."

t "Status (unbekannt)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --status
assert_exit 0 "$LAST_RC"
assert_out "Kein Container mit Hostname 'tvrecorder' gefunden"

t "Status (Jellyfin nicht erreichbar)"
reset_state
enable_inner_bins
echo "214 running tvrecorder" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
touch "$HS/stack_up" "$HS/jellyfin_down"
run_case timeout 60 "$MK/mock-runner.sh" --status
assert_exit 0 "$LAST_RC"
assert_out "Jellyfin:    http://10.120.5.42:8096  (HTTP 000)"

t "Uninstall (--yes)"
reset_state
echo "214 running tvrecorder" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
run_case timeout 60 "$MK/mock-runner.sh" --uninstall --yes
assert_exit 0 "$LAST_RC"
assert_out "Container 214 entfernt"
assert_calls 1 "pct destroy 214 --purge"

t "Uninstall (ohne Container)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --uninstall --yes
assert_exit 0 "$LAST_RC"
assert_out "nichts zu tun"

t "Download-Pfad (GitHub/raw)"
reset_state
run_case timeout 60 env TVRECORDER_FORCE_DOWNLOAD=1 "$MK/mock-runner.sh"
assert_exit 0 "$LAST_RC"
assert_out "INSTALLATION ERFOLGREICH"
assert_calls 1 "wget"
assert_calls 1 "raw.githubusercontent.com/HatchetMan111/TV-RecorderServer/main/install/tvrecorder-inner.sh"
assert_calls 1 "raw.githubusercontent.com/HatchetMan111/TV-RecorderServer/main/deploy/docker-compose.yml"
assert_file "$MOCKROOT/opt/tvrecorder/docker-compose.yml"

t "Download-Pfad (raw blockiert → jsDelivr-Fallback)"
reset_state
touch "$HS/raw_fail"
run_case timeout 60 env TVRECORDER_FORCE_DOWNLOAD=1 "$MK/mock-runner.sh"
assert_exit 0 "$LAST_RC"
assert_out "INSTALLATION ERFOLGREICH"
assert_calls 1 "cdn.jsdelivr.net/gh/HatchetMan111/TV-RecorderServer@main/install/tvrecorder-inner.sh"
assert_calls 1 "cdn.jsdelivr.net/gh/HatchetMan111/TV-RecorderServer@main/deploy/docker-compose.yml"

t "Download-Fehler / Marker / falsche Compose"
reset_state
touch "$HS/wget_fail"
run_case timeout 60 env TVRECORDER_FORCE_DOWNLOAD=1 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "Konnte tvrecorder-inner.sh nicht von GitHub laden"
reset_state
touch "$HS/inner_nomarker"
run_case timeout 60 env TVRECORDER_FORCE_DOWNLOAD=1 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "ohne Versions-Marker"
reset_state
touch "$HS/compose_fail"
run_case timeout 60 env TVRECORDER_FORCE_DOWNLOAD=1 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "ohne dispatcharr-Eintrag"

t "Arch-Falle (arm64-Template auf arm64-Host)"
reset_state
echo "aarch64" > "$HS/host_arch"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 0 "$LAST_RC"
assert_fcontains "$HS/ct_214.create" "TEMPLATE=local:vztmpl/debian-13-standard_13.9-1_arm64.tar.zst"

t "Kein Template vorhanden (pveam leer)"
reset_state
touch "$HS/pveam_empty"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "Kein debian-12/13-standard-Template für amd64 gefunden"

t "Pull scheitert nach 3 Versuchen"
reset_state
touch "$HS/pull_fail"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "docker compose pull fehlgeschlagen (Versuch 3/3)"
assert_out "docker compose pull nach 3 Versuchen fehlgeschlagen"
assert_out "Container 214 wurde NICHT gelöscht"

t "Compose-Config scheitert"
reset_state
touch "$HS/docker_config_fail"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "docker compose config meldet Fehler"

t "Docker-Installation scheitert"
reset_state
touch "$HS/docker_install_fail"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "Docker-Pakete lassen sich nicht installieren"

t "Health kommt nicht hoch (Dispatcharr)"
reset_state
touch "$HS/dispatcharr_down"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "Inneres Skript fehlgeschlagen"
assert_out "Dispatcharr antwortet nicht auf Port 9191 (letzter HTTP-Code: 000)"

t "Health kommt nicht hoch (Jellyfin)"
reset_state
touch "$HS/jellyfin_down"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 1 "$LAST_RC"
assert_out "Jellyfin antwortet nicht auf Port 8096/health (letzter HTTP-Code: 000)"

t "M3U/EPG nicht ladbar → Warnung, Setup läuft weiter"
reset_state
touch "$HS/m3u_fail" "$HS/epg_fail"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 0 "$LAST_RC"
assert_out "M3U (iptv-org DE) nicht ladbar"
assert_out "EPG (epgshare DE1) nicht ladbar"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-de.m3u"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-de.m3u.tmp"
assert_out "INSTALLATION ERFOLGREICH"

t "EPG per DoH-Fallback (System-DNS blockiert)"
reset_state
touch "$HS/epg_doh_only"
run_case timeout 60 "$MK/mock-runner.sh"
assert_exit 0 "$LAST_RC"
assert_out "System-DNS blockiert – EPG per DoH-Fallback geladen"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_DE1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"

t "Mehrere Länder (--countries DE, at,de,ch)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries "DE, at,de,ch"
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/iptv-org-de.m3u"
assert_out "M3U vorgeladen: /data/m3us/iptv-org-at.m3u"
assert_out "M3U vorgeladen: /data/m3us/iptv-org-ch.m3u"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_DE1.xml.gz"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_AT1.xml.gz"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_CH1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-de.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-at.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-ch.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_AT1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_CH1.xml.gz"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^IPTV_COUNTRIES=de,at,ch$"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.preseed-manifest" "m3us/iptv-org-at.m3u"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.preseed-manifest" "epgs/epg_ripper_CH1.xml.gz"
assert_calls 1 "pct create 214"

t "EPG-Sonderkürzel (gb→UK1, us→US2)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries gb,us
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/iptv-org-gb.m3u"
assert_out "M3U vorgeladen: /data/m3us/iptv-org-us.m3u"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_UK1.xml.gz"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_US2.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_UK1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_US2.xml.gz"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"

t "Weltliste (--countries world)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries world
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/iptv-org-world.m3u"
assert_out "Weltliste geladen"
assert_out "kein automatisches EPG"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-world.m3u"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-de.m3u"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^IPTV_COUNTRIES=world$"

t "Keine iptv-org-Vorbelegung (--countries none)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none
assert_exit 0 "$LAST_RC"
assert_out "iptv-org-Vorbelegung deaktiviert"
assert_out "Keine M3U-/EPG-Dateien vorgeladen"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-de.m3u"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^IPTV_COUNTRIES=none$"

t "Eigene M3U-/EPG-URLs (mehrfach, ohne URL-Leak)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none \
    --m3u-url https://custom.example/list1.m3u \
    --m3u-url https://custom.example/list2.m3u \
    --epg-url https://custom.example/epg.xml.gz
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/custom-m3u-1.m3u"
assert_out "M3U vorgeladen: /data/m3us/custom-m3u-2.m3u"
assert_out "EPG vorgeladen: /data/epgs/custom-epg-1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/custom-m3u-1.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/custom-m3u-2.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/custom-epg-1.xml.gz"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.env" "CUSTOM_M3U_URLS=https://custom.example/list1.m3u|https://custom.example/list2.m3u"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.env" "CUSTOM_EPG_URLS=https://custom.example/epg.xml.gz"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.preseed-manifest" "epgs/custom-epg-1.xml.gz"
assert_no_out "https://custom.example"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-de.m3u"

t "Unbekanntes Land → M3U ja, EPG-Warnung"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries xx
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/iptv-org-xx.m3u"
assert_out "Kein automatisches EPG für Land 'xx' bekannt"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-xx.m3u"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_XX1.xml.gz"

t "Free-TV/IPTV Deutschland nativ (--free-tv-countries de)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none --free-tv-countries de
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/freetv-de.m3u"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_DE1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-de.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-de.m3u"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^FREE_TV_COUNTRIES=de$"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^IPTV_COUNTRIES=none$"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.preseed-manifest" "m3us/freetv-de.m3u"
assert_calls 1 "playlists/playlist_germany.m3u8"

t "Free-TV/IPTV Australien (--free-tv-countries au)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none --free-tv-countries au
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/freetv-au.m3u"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_AU1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-au.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_AU1.xml.gz"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-de.m3u"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^FREE_TV_COUNTRIES=au$"
assert_calls 1 "playlists/playlist_australia.m3u8"

t "Free-TV/IPTV Slugs + Dedupe (germany,australia,de,au)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none --free-tv-countries "germany,australia,de,au"
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/freetv-de.m3u"
assert_out "M3U vorgeladen: /data/m3us/freetv-au.m3u"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_DE1.xml.gz"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_AU1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-de.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-au.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_AU1.xml.gz"
assert_calls_eq 1 "playlists/playlist_germany.m3u8"
assert_calls_eq 1 "playlists/playlist_australia.m3u8"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.preseed-manifest" "m3us/freetv-au.m3u"

t "Free-TV/IPTV Weltliste (--free-tv-countries world)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none --free-tv-countries world
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/freetv-world.m3u"
assert_out "Free-TV-Weltliste geladen"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-world.m3u"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^FREE_TV_COUNTRIES=world$"
assert_calls 1 "Free-TV/IPTV/master/playlist.m3u8"

t "Free-TV/IPTV Weltliste zusätzlich (--free-tv-world)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none --free-tv-countries de,au --free-tv-world
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/freetv-de.m3u"
assert_out "M3U vorgeladen: /data/m3us/freetv-au.m3u"
assert_out "M3U vorgeladen: /data/m3us/freetv-world.m3u"
assert_out "Free-TV-Weltliste geladen"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-de.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-au.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-world.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_AU1.xml.gz"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^FREE_TV_COUNTRIES=de,au$"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^FREE_TV_WORLD=1$"
assert_calls_eq 1 "Free-TV/IPTV/master/playlist.m3u8"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.preseed-manifest" "m3us/freetv-world.m3u"

t "Free-TV/IPTV Weltliste allein (--free-tv-world)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none --free-tv-world
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/freetv-world.m3u"
assert_out "Free-TV-Weltliste geladen"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-world.m3u"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-de.m3u"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^FREE_TV_WORLD=1$"
assert_calls_eq 1 "Free-TV/IPTV/master/playlist.m3u8"

t "Free-TV/IPTV world + --free-tv-world lädt Weltliste nur einmal"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none --free-tv-countries world --free-tv-world
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/freetv-world.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-world.m3u"
assert_calls_eq 1 "Free-TV/IPTV/master/playlist.m3u8"

t "Free-TV/IPTV nicht ladbar → Warnung, Setup läuft weiter"
reset_state
touch "$HS/freetv_fail"
run_case timeout 60 "$MK/mock-runner.sh" --countries none --free-tv-countries au
assert_exit 0 "$LAST_RC"
assert_out "M3U (free-tv AU) nicht ladbar"
assert_out "INSTALLATION ERFOLGREICH"
assert_no_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-au.m3u"

t "m3u.codes nativ (--m3u-codes world)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none --m3u-codes world
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/m3ucodes-world.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/m3ucodes-world.m3u"
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^M3U_CODES=world$"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.preseed-manifest" "m3us/m3ucodes-world.m3u"
assert_calls_eq 1 "m3u.codes/playlists/world.m3u"

t "m3u.codes nativ (--m3u-codes all)"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --countries none --m3u-codes all
assert_exit 0 "$LAST_RC"
for n in world spanish brazil arabic football foot; do
    assert_out "M3U vorgeladen: /data/m3us/m3ucodes-${n}.m3u"
    assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/m3ucodes-${n}.m3u"
    assert_fcontains "$MOCKROOT/opt/tvrecorder/.preseed-manifest" "m3us/m3ucodes-${n}.m3u"
done
assert_fregex "$MOCKROOT/opt/tvrecorder/.env" "^M3U_CODES=world,spanish,brazil,arabic,football,foot$"
assert_calls_eq 1 "m3u.codes/playlists/football.m3u"

t "m3u.codes deaktivieren (--m3u-codes none) räumt Dateien auf"
reset_state
echo "214 running tvrecorder" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
BASE="$MOCKROOT/opt/tvrecorder"
mkdir -p "$BASE/data/dispatcharr/m3us"
printf 'DISPATCHARR_PORT=9191\nJELLYFIN_PORT=8096\nTZ=Europe/Berlin\nIPTV_COUNTRIES=none\nM3U_CODES=world,football\n' > "$BASE/.env"
echo old > "$BASE/data/dispatcharr/m3us/m3ucodes-world.m3u"
echo old > "$BASE/data/dispatcharr/m3us/m3ucodes-football.m3u"
printf 'm3us/m3ucodes-world.m3u\nm3us/m3ucodes-football.m3u\n' > "$BASE/.preseed-manifest"
run_case timeout 60 "$MK/mock-runner.sh" --update --m3u-codes none
assert_exit 0 "$LAST_RC"
assert_out "Alte vorgeladene Datei entfernt: /data/m3us/m3ucodes-world.m3u"
assert_no_file "$BASE/data/dispatcharr/m3us/m3ucodes-world.m3u"
assert_no_file "$BASE/data/dispatcharr/m3us/m3ucodes-football.m3u"
assert_fregex "$BASE/.env" "^M3U_CODES=$"

t "Update übernimmt gespeicherte Quellen aus .env"
reset_state
echo "214 running tvrecorder" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
mkdir -p "$MOCKROOT/opt/tvrecorder"
cat > "$MOCKROOT/opt/tvrecorder/.env" <<'EOF'
DISPATCHARR_PORT=9191
JELLYFIN_PORT=8096
TZ=Europe/Berlin
IPTV_COUNTRIES=de,at
FREE_TV_COUNTRIES=au
FREE_TV_WORLD=1
M3U_CODES=football
CUSTOM_M3U_URLS=https://custom.example/persist.m3u
CUSTOM_EPG_URLS=https://custom.example/guide.xml.gz
EOF
run_case timeout 60 "$MK/mock-runner.sh" --update
assert_exit 0 "$LAST_RC"
assert_out "M3U vorgeladen: /data/m3us/iptv-org-de.m3u"
assert_out "M3U vorgeladen: /data/m3us/iptv-org-at.m3u"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_DE1.xml.gz"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_AT1.xml.gz"
assert_out "M3U vorgeladen: /data/m3us/freetv-au.m3u"
assert_out "EPG vorgeladen: /data/epgs/epg_ripper_AU1.xml.gz"
assert_out "M3U vorgeladen: /data/m3us/freetv-world.m3u"
assert_out "M3U vorgeladen: /data/m3us/m3ucodes-football.m3u"
assert_out "M3U vorgeladen: /data/m3us/custom-m3u-1.m3u"
assert_out "EPG vorgeladen: /data/epgs/custom-epg-1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/iptv-org-at.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_AT1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-au.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/epg_ripper_AU1.xml.gz"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/freetv-world.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/m3ucodes-football.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/m3us/custom-m3u-1.m3u"
assert_file "$MOCKROOT/opt/tvrecorder/data/dispatcharr/epgs/custom-epg-1.xml.gz"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.env" "IPTV_COUNTRIES=de,at"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.env" "FREE_TV_COUNTRIES=au"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.env" "FREE_TV_WORLD=1"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.env" "M3U_CODES=football"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.env" "CUSTOM_M3U_URLS=https://custom.example/persist.m3u"
assert_fcontains "$MOCKROOT/opt/tvrecorder/.env" "CUSTOM_EPG_URLS=https://custom.example/guide.xml.gz"
assert_calls_eq 0 "pct create"

t "Quellenwechsel + Manifest-Cleanup (Aufnahmen/fremde Dateien bleiben)"
reset_state
echo "214 running tvrecorder" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
BASE="$MOCKROOT/opt/tvrecorder"
mkdir -p "$BASE/data/dispatcharr/m3us" "$BASE/data/dispatcharr/epgs" "$BASE/recordings"
printf 'DISPATCHARR_PORT=9191\nJELLYFIN_PORT=8096\nTZ=Europe/Berlin\nIPTV_COUNTRIES=de,at\n' > "$BASE/.env"
echo old > "$BASE/data/dispatcharr/m3us/iptv-org-de.m3u"
echo old > "$BASE/data/dispatcharr/m3us/iptv-org-at.m3u"
echo old > "$BASE/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
echo old > "$BASE/data/dispatcharr/epgs/epg_ripper_AT1.xml.gz"
echo fremd > "$BASE/data/dispatcharr/m3us/meine-liste.m3u"
echo bleibt > "$BASE/data/dispatcharr/aufnahme-bleibt.txt"
echo video > "$BASE/recordings/aufnahme.ts"
printf 'm3us/iptv-org-de.m3u\nm3us/iptv-org-at.m3u\nepgs/epg_ripper_DE1.xml.gz\nepgs/epg_ripper_AT1.xml.gz\n' > "$BASE/.preseed-manifest"
run_case timeout 60 "$MK/mock-runner.sh" --update --countries it
assert_exit 0 "$LAST_RC"
assert_out "Alte vorgeladene Datei entfernt: /data/m3us/iptv-org-de.m3u"
assert_out "Alte vorgeladene Datei entfernt: /data/epgs/epg_ripper_DE1.xml.gz"
assert_no_file "$BASE/data/dispatcharr/m3us/iptv-org-de.m3u"
assert_no_file "$BASE/data/dispatcharr/m3us/iptv-org-at.m3u"
assert_no_file "$BASE/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_no_file "$BASE/data/dispatcharr/epgs/epg_ripper_AT1.xml.gz"
assert_file "$BASE/data/dispatcharr/m3us/iptv-org-it.m3u"
assert_file "$BASE/data/dispatcharr/epgs/epg_ripper_IT1.xml.gz"
assert_file "$BASE/data/dispatcharr/m3us/meine-liste.m3u"
assert_file "$BASE/data/dispatcharr/aufnahme-bleibt.txt"
assert_file "$BASE/recordings/aufnahme.ts"
assert_fcontains "$BASE/.preseed-manifest" "m3us/iptv-org-it.m3u"
assert_fcontains "$BASE/.preseed-manifest" "epgs/epg_ripper_IT1.xml.gz"
if /bin/grep -qE 'iptv-org-(de|at)|epg_ripper_(DE1|AT1)' "$BASE/.preseed-manifest"; then
    fail "Manifest enthält alte Quellen"
else
    pass "Manifest ohne alte Quellen"
fi
assert_fcontains "$BASE/.env" "IPTV_COUNTRIES=it"
assert_calls_eq 0 "pct create"

t "Free-TV Quellenwechsel räumt alte Dateien auf"
reset_state
echo "214 running tvrecorder" >> "$HS/ct_list"; echo "running" > "$HS/ct_214.status"; echo "tvrecorder" > "$HS/ct_214.hostname"
BASE="$MOCKROOT/opt/tvrecorder"
mkdir -p "$BASE/data/dispatcharr/m3us" "$BASE/data/dispatcharr/epgs"
printf 'DISPATCHARR_PORT=9191\nJELLYFIN_PORT=8096\nTZ=Europe/Berlin\nIPTV_COUNTRIES=none\nFREE_TV_COUNTRIES=de,au\n' > "$BASE/.env"
echo old > "$BASE/data/dispatcharr/m3us/freetv-de.m3u"
echo old > "$BASE/data/dispatcharr/m3us/freetv-au.m3u"
echo old > "$BASE/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
echo old > "$BASE/data/dispatcharr/epgs/epg_ripper_AU1.xml.gz"
printf 'm3us/freetv-de.m3u\nm3us/freetv-au.m3u\nepgs/epg_ripper_DE1.xml.gz\nepgs/epg_ripper_AU1.xml.gz\n' > "$BASE/.preseed-manifest"
run_case timeout 60 "$MK/mock-runner.sh" --update --free-tv-countries au
assert_exit 0 "$LAST_RC"
assert_out "Alte vorgeladene Datei entfernt: /data/m3us/freetv-de.m3u"
assert_out "Alte vorgeladene Datei entfernt: /data/epgs/epg_ripper_DE1.xml.gz"
assert_no_file "$BASE/data/dispatcharr/m3us/freetv-de.m3u"
assert_no_file "$BASE/data/dispatcharr/epgs/epg_ripper_DE1.xml.gz"
assert_file "$BASE/data/dispatcharr/m3us/freetv-au.m3u"
assert_file "$BASE/data/dispatcharr/epgs/epg_ripper_AU1.xml.gz"
assert_fcontains "$BASE/.env" "FREE_TV_COUNTRIES=au"
if /bin/grep -qE 'freetv-de|epg_ripper_DE1' "$BASE/.preseed-manifest"; then
    fail "Manifest enthält alte Free-TV-Quellen"
else
    pass "Manifest ohne alte Free-TV-Quellen"
fi

t "Einzeiler-Form ( $0-Fallback & -- Trenner )"
reset_state
run_case timeout 60 "$MK/mock-oneliner-runner.sh" -- --status
assert_exit 0 "$LAST_RC"
assert_out "Kein Container mit Hostname 'tvrecorder' gefunden"

t "Debug-Modus ( bash -x )"
reset_state
run_case timeout 60 "$MK/mock-runner.sh" --debug --status
assert_exit 0 "$LAST_RC"
assert_out "+ "
assert_out "Kein Container mit Hostname 'tvrecorder' gefunden"

t "Compose-Datei (statisch)"
python3 - "$COMPOSE" <<'PY' > "$CUR_DIR/out.log" 2>&1
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
assert d.get("name") == "tvrecorder"
s = d["services"]
assert set(s) == {"dispatcharr", "jellyfin"}
assert s["dispatcharr"]["image"] == "ghcr.io/dispatcharr/dispatcharr:latest"
assert s["dispatcharr"]["environment"]["DISPATCHARR_ENV"] == "aio"
assert "./recordings:/data/recordings" in s["dispatcharr"]["volumes"]
assert s["jellyfin"]["image"] == "jellyfin/jellyfin:latest"
assert "./data/jellyfin/config:/config" in s["jellyfin"]["volumes"]
assert "./recordings:/media/recordings:ro" in s["jellyfin"]["volumes"]
print("compose-ok")
PY
assert_exit 0 "$?"
assert_out "compose-ok"

echo ""
if [[ $FAILED -eq 0 ]]; then
    echo "✅ Alle $PASSED Assertions grün."
else
    echo "❌ $FAILED von $((PASSED+FAILED)) Assertions rot."
fi
exit $(( FAILED > 0 ? 1 : 0 ))
