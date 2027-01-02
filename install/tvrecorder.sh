#!/usr/bin/env bash
# =============================================================================
#  📺 TVRecorder-Proxmox – One-Click-Installer (Proxmox VE)
#  https://github.com/HatchetMan111/TV-RecorderServer
#
#  Selbst gehosteter TV-Recorder-Stack als Proxmox-LXC:
#    • Dispatcharr (AIO) – IPTV-Proxy, M3U/Xtream, XMLTV-EPG, DVR mit
#      Einzel-/Wiederholungs-/Serienaufnahmen, Comskip, Catch-up,
#      HDHomeRun-Emulation (Port 9191)
#    • Jellyfin – Player/Frontend, Aufnahmen-Bibliothek (Port 8096)
#
#  Architektur im Container: Docker CE (offizielles Debian-Repo) +
#  docker compose mit dispatcharr + jellyfin; Daten/Aufnahmen unter
#  /opt/tvrecorder (Aufnahmen optional auf einen Host-Pfad gemountet).
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TV-RecorderServer/main/install/tvrecorder.sh)"
#
#  Mit Optionen (direkt hinter dem schließenden Anführungszeichen):
#    ... " --id 250 --memory 4096 --cores 4 --recordings-path /srv/tvaufnahmen
#
#  Update / Status / Deinstall / Debug:
#    ... " --update | --status | --uninstall | --debug
#
#  Hinweis: Öffentlich-rechtliche Sender, freie FAST-Sender und eigene
#  M3U/Xtream-Playlists funktionieren. RTL/ProSieben/SAT.1 nur über einen
#  eigenen legalen Provider (Waipu/Zattoo sind DRM-geschützt und nicht
#  nutzbar), Netflix/Amazon-Prime werden nicht unterstützt.
#  Die Web-UIs (Dispatcharr/Jellyfin) haben kein TLS – nicht direkt ins
#  Internet stellen; Admin-Konten werden beim ersten Aufruf angelegt.
# =============================================================================

set -Eeuo pipefail

# ⚠️ PRÜFUNG: Muss AUF DEM PROXMOX-HOST laufen, nicht im Container!
if [ -f /run/systemd/container ] || [ -f /.dockerenv ] || grep -q "container=lxc" /proc/1/environ 2>/dev/null; then
    echo "✗ FEHLER: Dieser Installer muss AUF DEM PROXMOX-HOST laufen, NICHT im Container!" >&2
    echo "  Du bist gerade in einem Container (LXC/Docker)." >&2
    echo "  Führe den Installer auf dem Proxmox-Host aus." >&2
    exit 1
fi

# ── Defaults ────────────────────────────────────────────────────────────────
APP_NAME="tvrecorder"
CT_HOSTNAME="tvrecorder"
REPO_OWNER="HatchetMan111"
REPO_NAME="TV-RecorderServer"
REPO_BRANCH="main"
RAW_URL="https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}/install/tvrecorder.sh"
ONE_LINER="bash -c \"\$(wget -qLO - ${RAW_URL})\""
APP_DIR="/opt/tvrecorder"
DEFAULT_PORT=9191
DEFAULT_JELLYFIN_PORT=8096
DEFAULT_CORES=4
DEFAULT_RAM=4096
DEFAULT_SWAP=1024
DEFAULT_DISK=20
DEFAULT_COUNTRIES="de"
TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-local}"

CT_ID=""
CT_STORAGE=""
CT_BRIDGE="vmbr0"
CT_IP=""
CT_TEMPLATE=""
RECORDINGS_PATH=""
WEB_PORT="$DEFAULT_PORT"
JELLYFIN_PORT="$DEFAULT_JELLYFIN_PORT"
PORT_SET=0
JELLYFIN_PORT_SET=0
IPTV_COUNTRIES="$DEFAULT_COUNTRIES"
COUNTRIES_SET=0
FREE_TV_COUNTRIES=""
FREE_TV_SET=0
FREE_TV_WORLD=0
M3U_CODES=""
M3U_CODES_SET=0
M3U_CODES_OFF=0
CUSTOM_M3U_URLS=()
CUSTOM_M3U_SET=0
CUSTOM_EPG_URLS=()
CUSTOM_EPG_SET=0
TZ_NAME="${TZ:-Europe/Berlin}"
TZ_SET=0
MODE="install"
DEBUG=0
ASSUME_YES=0

CT_CORES="${CT_CORES:-$DEFAULT_CORES}"
CT_MEMORY="${CT_MEMORY:-$DEFAULT_RAM}"
CT_SWAP="${CT_SWAP:-$DEFAULT_SWAP}"
CT_ROOTFS="${CT_ROOTFS:-$DEFAULT_DISK}"
UNPRIVILEGED="${UNPRIVILEGED:-1}"
STAGE_DIR=""

if [ -t 1 ]; then
  C_RESET=$'\033[0m'; C_INFO=$'\033[34m'; C_OK=$'\033[32m'
  C_WARN=$'\033[33m'; C_ERR=$'\033[31m'; C_BOLD=$'\033[1m'
else
  C_RESET=""; C_INFO=""; C_OK=""; C_WARN=""; C_ERR=""; C_BOLD=""
fi

msg_info() { echo "${C_INFO}ℹ${C_RESET} $*"; }
msg_ok()   { echo "${C_OK}✓${C_RESET} $*"; }
# Warnungen/Fehler IMMER auf stderr – sonst verschmutzen sie $(...)-Captures
# (z. B. existing="$(find_ct_by_hostname)" / storage="$(pick_storage)").
msg_warn() { echo "${C_WARN}!${C_RESET} $*" >&2; }
msg_error(){ echo "${C_ERR}✗${C_RESET} $*" >&2; }
die()      { msg_error "$*"; exit 1; }

header() {
  echo "${C_BOLD}${C_INFO}╭────────────────────────────────────────────────────────────╮${C_RESET}"
  echo "${C_BOLD}${C_INFO}│ 📺  TVRecorder-Proxmox – Proxmox VE Installer              │${C_RESET}"
  echo "${C_BOLD}${C_INFO}│     Dispatcharr (Live-TV/EPG/DVR) + Jellyfin               │${C_RESET}"
  echo "${C_BOLD}${C_INFO}╰────────────────────────────────────────────────────────────╯${C_RESET}"
  echo
}

on_error() {
  local ec=$1 line=$2 cmd=$3
  trap - ERR
  msg_error "Installationsfehler – Exit-Code ${ec} in Zeile ${line}"
  msg_error "Fehlgeschlagener Befehl: ${cmd}"
  if [ -n "${CT_ID:-}" ] && pct status "$CT_ID" &>/dev/null; then
    msg_info "Container-Logs (Setup + Stack):"
    pct exec "$CT_ID" -- sh -c '
        tail -n 30 /var/log/tvrecorder-setup.log 2>/dev/null
        echo "--- docker compose ps -a ---"
        docker compose -f /opt/tvrecorder/docker-compose.yml ps -a 2>/dev/null
        echo "--- docker compose logs (letzte 40) ---"
        docker compose -f /opt/tvrecorder/docker-compose.yml logs --tail 40 2>/dev/null
        echo "--- systemctl status docker ---"
        systemctl status docker --no-pager 2>/dev/null | head -n 10
    ' 2>/dev/null | sed 's/^/    /' >&2 || true
    msg_info "Container ${CT_ID} wurde NICHT gelöscht – Inspektion: pct enter ${CT_ID}"
    msg_info "Aufräumen: pct stop ${CT_ID} && pct destroy ${CT_ID} --purge"
  fi
  msg_info "Neu ausführen mit vollem bash -x-Trace:  ${ONE_LINER} --debug"
  exit "$ec"
}

usage() {
  cat <<EOF
📺 TVRecorder-Proxmox – One-Click-Installer (Proxmox VE)

Installiert Dispatcharr (AIO: IPTV-Proxy, EPG, DVR) + Jellyfin als Docker-Stack
in einem Debian-13-LXC. Web-UI:      http://<CT-IP>:9191  (Dispatcharr)
                                      http://<CT-IP>:8096  (Jellyfin)

Aufruf (auf dem Proxmox-Host als root):
  ${ONE_LINER}
  ${ONE_LINER} --id 250 --recordings-path /srv/tvaufnahmen

Optionen:
  --id <ctid>            Container-ID (Standard: nächste freie)
  --hostname <name>      Hostname (Standard: ${CT_HOSTNAME})
  --storage <name>       Storage für Rootfs (Standard: automatisch, lvmthin bevorzugt)
  --cores <n>            CPU-Kerne (Standard: ${DEFAULT_CORES})
  --memory <mb>          RAM in MB, mind. 2048 (Standard: ${DEFAULT_RAM})
  --swap <mb>            Swap in MB (Standard: ${DEFAULT_SWAP})
  --rootfs <gb>          Rootfs-Größe in GB, mind. 12 (Standard: ${DEFAULT_DISK})
  --bridge <name>        Netzwerk-Bridge (Standard: ${CT_BRIDGE})
  --ip <ip/cidr|dhcp>    Statische IP statt DHCP (z. B. 10.120.1.50/24)
  --port <n>             Dispatcharr-Port (Standard: ${DEFAULT_PORT})
  --jellyfin-port <n>    Jellyfin-Port (Standard: ${DEFAULT_JELLYFIN_PORT})
  --recordings-path <p>  Host-Pfad für Aufnahmen, wird nach ${APP_DIR}/recordings
                         gemountet (nur bei Neuinstallation; bleibt beim Uninstall)
  --tz <zone>            Zeitzone (Standard: Europe/Berlin)
  --countries <liste>    iptv-org-Länder (ISO-3166-1 alpha-2, kommagetrennt,
                         z. B. de,at,ch) | "world" (alle Länder) | "none"
                         (Standard: de). EPG passend über epgshare01, soweit bekannt.
  --free-tv-countries <liste>
                         Kuratierte Free-TV/IPTV-Länder (ISO-2 wie de,au oder
                         Slug wie germany,australia; "world" für alle) – z. B.
                         "de,au". Nativ vorgeladen als freetv-<cc>.m3u; EPG
                         passend über epgshare01, soweit bekannt. (Standard: leer)
  --free-tv-world        Free-TV/IPTV-Weltliste (playlist.m3u8, ca. 2.200
                         Einträge) zusätzlich zu --free-tv-countries vorladen
                         (freetv-world.m3u; kein automatisches EPG)
  --m3u-url <url>        Eigene M3U-Playlist zusätzlich vorladen (mehrfach erlaubt)
  --epg-url <url>        Eigene XMLTV-EPG-Quelle zusätzlich vorladen (mehrfach erlaubt)
  --m3u-codes <liste>    m3u.codes-Listen nativ vorladen: world, spanish,
                         brazil, arabic, football, foot oder "all"
                         (kommagetrennt; "none" zum Deaktivieren)

Modi:
  --update               Stack/Compose aktualisieren (Daten + Aufnahmen bleiben)
  --status               Container-, Dienst- und URL-Status anzeigen
  --uninstall            Container entfernen (fragt nach; mit --yes ohne Frage)
  --yes, -y              Uninstall ohne Rückfrage
  --debug                bash -x-Trace
  --help, -h             Diese Hilfe

Quellen: Öffentlich-rechtliche Sender, freie FAST-Sender (Pluto TV, Samsung TV
Plus, …), iptv-org-Länderlisten und eigene M3U/Xtream-Playlists. Privatsender
(RTL/ProSieben/SAT.1) nur über einen eigenen legalen Provider – Waipu/Zattoo
sind DRM-geschützt und nicht nutzbar; Netflix/Amazon-Prime werden nicht
unterstützt. iptv-org-Listen nur mit offiziellen/freien Streams nutzen; keine
Pay-TV-Restreams aufnehmen oder weitergeben.

Hinweis: Web-UIs ohne TLS, nicht direkt ins Internet stellen.
EOF
  exit 0
}

normalize_countries() {
    local raw cc out="" sep=""
    local -a parts=()
    local -A seen=()
    raw="$(printf '%s' "${IPTV_COUNTRIES:-}" | tr -d '[:space:]')"
    [ -n "$raw" ] || die "Leere Länderliste – z. B. --countries de,at,ch, world oder none"
    raw="${raw,,}"
    case "$raw" in
        world|none) IPTV_COUNTRIES="$raw"; return 0 ;;
    esac
    IFS=',' read -r -a parts <<< "$raw"
    for cc in "${parts[@]}"; do
        if ! [[ "$cc" =~ ^[a-z]{2}$ ]]; then
            die "Ungültiger Ländercode: '${cc}' (ISO-3166-1 alpha-2, z. B. de, at, ch – oder world/none)"
        fi
        if [ -z "${seen[$cc]+x}" ]; then
            seen[$cc]=1
            out+="${sep}${cc}"
            sep=","
        fi
    done
    [ -n "$out" ] || die "Leere Länderliste – z. B. --countries de,at,ch, world oder none"
    IPTV_COUNTRIES="$out"
}

normalize_free_tv_countries() {
    local raw token out="" sep=""
    local -a parts=()
    local -A seen=()
    raw="$(printf '%s' "${FREE_TV_COUNTRIES:-}" | tr -d '[:space:]')"
    [ -n "$raw" ] || die "Leere Free-TV-Länderliste – z. B. --free-tv-countries de,au"
    raw="${raw,,}"
    IFS=',' read -r -a parts <<< "$raw"
    for token in "${parts[@]}"; do
        if ! [[ "$token" =~ ^[a-z0-9_]{2,40}$ ]]; then
            die "Ungültiger Free-TV-Ländercode: '${token}' (ISO-2 wie de/au, Slug wie germany/australia – oder world)"
        fi
        if [ -z "${seen[$token]+x}" ]; then
            seen[$token]=1
            out+="${sep}${token}"
            sep=","
        fi
    done
    [ -n "$out" ] || die "Leere Free-TV-Länderliste – z. B. --free-tv-countries de,au"
    FREE_TV_COUNTRIES="$out"
}

normalize_m3u_codes() {
    local raw token out="" sep=""
    local -a parts=()
    local -A seen=()
    raw="$(printf '%s' "${M3U_CODES:-}" | tr -d '[:space:]')"
    [ -n "$raw" ] || die "Leere m3u.codes-Liste – z. B. --m3u-codes world,football oder all"
    raw="${raw,,}"
    case "$raw" in
        none) M3U_CODES=""; M3U_CODES_OFF=1; return 0 ;;
        all) M3U_CODES_OFF=0; M3U_CODES="world,spanish,brazil,arabic,football,foot"; return 0 ;;
    esac
    IFS=',' read -r -a parts <<< "$raw"
    for token in "${parts[@]}"; do
        case "$token" in
            world|spanish|brazil|arabic|football|foot) ;;
            all) die "'all' bitte allein angeben (nicht mit anderen m3u.codes-Listen kombinieren)" ;;
            *) die "Ungültige m3u.codes-Liste: '${token}' (world, spanish, brazil, arabic, football, foot, all oder none)" ;;
        esac
        if [ -z "${seen[$token]+x}" ]; then
            seen[$token]=1
            out+="${sep}${token}"
            sep=","
        fi
    done
    [ -n "$out" ] || die "Leere m3u.codes-Liste – z. B. --m3u-codes world,football oder all"
    M3U_CODES_OFF=0
    M3U_CODES="$out"
}

validate_url_list() { # ART URL…
    local kind="$1"; shift
    local url count=0
    for url in "$@"; do
        count=$((count + 1))
        if [[ -z "$url" ]] || ! [[ "$url" =~ ^https?://[^[:space:]|]+$ ]]; then
            die "Ungültige ${kind}-URL Nr. ${count}: nur http(s):// ohne Leerzeichen und ohne '|' erlaubt"
        fi
    done
}

join_pipe() {
    local sep="" out="" item
    for item in "$@"; do
        out+="${sep}${item}"
        sep="|"
    done
    printf '%s' "$out"
}

validate_args() {
    local n
    normalize_countries
    if [ "$FREE_TV_SET" -eq 1 ] || [ -n "$FREE_TV_COUNTRIES" ]; then
        normalize_free_tv_countries
    fi
    if [ "$M3U_CODES_OFF" -eq 0 ] && { [ "$M3U_CODES_SET" -eq 1 ] || [ -n "$M3U_CODES" ]; }; then
        normalize_m3u_codes
    fi
    validate_url_list "M3U" ${CUSTOM_M3U_URLS[@]+"${CUSTOM_M3U_URLS[@]}"}
    validate_url_list "EPG" ${CUSTOM_EPG_URLS[@]+"${CUSTOM_EPG_URLS[@]}"}
    for n in "$WEB_PORT" "$JELLYFIN_PORT"; do
    if ! [[ "$n" =~ ^[0-9]+$ ]] || (( n < 1 || n > 65535 )); then
      die "Ungültiger Port: $n (1–65535)"
    fi
  done
  [ "$WEB_PORT" != "$JELLYFIN_PORT" ] || die "--port und --jellyfin-port dürfen nicht identisch sein"
  for n in "$CT_CORES" "$CT_SWAP"; do
    [[ "$n" =~ ^[0-9]+$ ]] || die "Ungültiger numerischer Wert: $n"
  done
  [[ "$CT_MEMORY" =~ ^[0-9]+$ ]] || die "Ungültiger RAM-Wert: $CT_MEMORY"
  (( CT_MEMORY >= 2048 )) || die "--memory muss mindestens 2048 MB sein (Docker + Dispatcharr + Jellyfin)"
  [[ "$CT_ROOTFS" =~ ^[0-9]+$ ]] || die "Ungültiger Rootfs-Wert: $CT_ROOTFS"
  (( CT_ROOTFS >= 12 )) || die "--rootfs muss mindestens 12 GB sein"
  (( CT_CORES >= 1 && CT_CORES <= 64 )) || die "--cores muss zwischen 1 und 64 liegen"
  [[ "$CT_HOSTNAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] \
    || die "Ungültiger Hostname: $CT_HOSTNAME (nur a-z, 0-9, '-')"
  if [ -n "$CT_ID" ] && ! [[ "$CT_ID" =~ ^[0-9]{3,9}$ ]]; then
    die "Ungültige CT-ID: $CT_ID (Zahl, z. B. 250)"
  fi
  if [ -n "$CT_IP" ] && [ "$CT_IP" != "dhcp" ]; then
    [[ "$CT_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$ ]] \
      || die "Ungültige IP: $CT_IP (Format 10.0.0.5/24 oder dhcp)"
    local _ip _oct _prefix _i
    _ip="${CT_IP%%/*}"
    IFS='.' read -r -a _oct <<< "$_ip"
    for _i in "${_oct[@]}"; do
      if ! [[ "$_i" =~ ^(0|[1-9][0-9]{0,2})$ ]] || (( 10#$_i > 255 )); then
        die "Ungültige IP: $CT_IP (Oktett ungültig)"
      fi
    done
    if [[ "$CT_IP" == */* ]]; then
      _prefix="${CT_IP#*/}"
      if ! [[ "$_prefix" =~ ^(0|[1-9][0-9]?)$ ]] || (( 10#$_prefix < 1 || 10#$_prefix > 32 )); then
        die "Ungültiges IP-Präfix: $CT_IP (1–32)"
      fi
    fi
  fi
  [[ "$TZ_NAME" =~ ^[A-Za-z0-9_+./-]+$ ]] || die "Ungültige Zeitzone: $TZ_NAME"
  if [ -n "$RECORDINGS_PATH" ]; then
    [[ "$RECORDINGS_PATH" == /* ]] || die "--recordings-path muss ein absoluter Host-Pfad sein (z. B. /srv/tvaufnahmen)"
    [[ "$RECORDINGS_PATH" != *".."* ]] || die "--recordings-path darf kein '..' enthalten"
    [ "$RECORDINGS_PATH" != "/" ] || die "--recordings-path darf nicht / sein"
  fi
}

parse_args() {
  local -a args=("$@")
  if [[ "${0:0:1}" == "-" ]]; then
    args=("$0" "$@")
  fi
  if [[ "${args[0]:-}" == "--" ]]; then
    args=("${args[@]:1}")
  fi

  while [[ ${#args[@]} -gt 0 ]]; do
    case "${args[0]}" in
      --id|-ctid)        CT_ID="${args[1]:-}"; args=("${args[@]:2}") ;;
      --hostname)        CT_HOSTNAME="${args[1]:-}"; args=("${args[@]:2}") ;;
      --storage)         CT_STORAGE="${args[1]:-}"; args=("${args[@]:2}") ;;
      --cores)           CT_CORES="${args[1]:-}"; args=("${args[@]:2}") ;;
      --memory)          CT_MEMORY="${args[1]:-}"; args=("${args[@]:2}") ;;
      --swap)            CT_SWAP="${args[1]:-}"; args=("${args[@]:2}") ;;
      --rootfs)          CT_ROOTFS="${args[1]:-}"; args=("${args[@]:2}") ;;
      --bridge)          CT_BRIDGE="${args[1]:-}"; args=("${args[@]:2}") ;;
      --ip)              CT_IP="${args[1]:-}"; args=("${args[@]:2}") ;;
      --port)            WEB_PORT="${args[1]:-}"; PORT_SET=1; args=("${args[@]:2}") ;;
      --jellyfin-port)   JELLYFIN_PORT="${args[1]:-}"; JELLYFIN_PORT_SET=1; args=("${args[@]:2}") ;;
      --recordings-path) RECORDINGS_PATH="${args[1]:-}"; args=("${args[@]:2}") ;;
      --tz)              TZ_NAME="${args[1]:-}"; TZ_SET=1; args=("${args[@]:2}") ;;
      --countries)       IPTV_COUNTRIES="${args[1]:-}"; COUNTRIES_SET=1; args=("${args[@]:2}") ;;
      --free-tv-countries) FREE_TV_COUNTRIES="${args[1]:-}"; FREE_TV_SET=1; args=("${args[@]:2}") ;;
      --free-tv-world)   FREE_TV_WORLD=1; args=("${args[@]:1}") ;;
      --m3u-url)         CUSTOM_M3U_URLS+=("${args[1]:-}"); CUSTOM_M3U_SET=1; args=("${args[@]:2}") ;;
      --epg-url)         CUSTOM_EPG_URLS+=("${args[1]:-}"); CUSTOM_EPG_SET=1; args=("${args[@]:2}") ;;
      --m3u-codes)       M3U_CODES="${args[1]:-}"; M3U_CODES_SET=1; args=("${args[@]:2}") ;;
      --update)          MODE="update"; args=("${args[@]:1}") ;;
      --uninstall)       MODE="uninstall"; args=("${args[@]:1}") ;;
      --status)          MODE="status"; args=("${args[@]:1}") ;;
      --yes|-y)          ASSUME_YES=1; args=("${args[@]:1}") ;;
      --debug)           DEBUG=1; args=("${args[@]:1}") ;;
      --help|-h)         usage ;;
      *)                 die "Unbekannte Option: ${args[0]} (--help für Hilfe)" ;;
    esac
  done

  validate_args
  if [ "$DEBUG" -eq 1 ]; then
    set -x
  fi
}

trap 'on_error $? $LINENO "$BASH_COMMAND"' ERR

require_host_prereqs() {
  local missing=() tool
  for tool in pct pveam pvesm pvesh; do
    command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
  done
  if (( ${#missing[@]} > 0 )); then
    msg_error "Fehlende Proxmox-Werkzeuge: ${missing[*]}"
    msg_error "Dieser Installer muss AUF DEM PROXMOX-HOST als root ausgeführt werden."
    die "Nicht im Container, nicht per SSH im Container! Aufruf: ${ONE_LINER}"
  fi
  [ "$EUID" -eq 0 ] || die "Bitte als root auf dem Proxmox-Host ausführen."
}

find_ct_by_hostname() {
  # `pct list` enthält KEINEN Hostnamen – deshalb über `pct config` prüfen.
  # Bei mehreren Treffern den NEUESTEN (höchste ID) nehmen.
  local id found="" count=0
  for id in $(pct list 2>/dev/null | awk 'NR>1 {print $1}' | sort -n); do
    if pct config "$id" 2>/dev/null | awk -F': ' '/^hostname:/{print $2}' | grep -qx "$CT_HOSTNAME"; then
      found="$id"
      count=$((count + 1))
    fi
  done
  if [ "$count" -gt 1 ]; then
    msg_warn "Mehrere Container mit Hostname '$CT_HOSTNAME' gefunden – nutze den neuesten (CT $found)."
  fi
  echo "$found"
}

resolve_ct_id() {
  if [ -n "$CT_ID" ]; then
    echo "$CT_ID"
    return 0
  fi
  find_ct_by_hostname
}

next_free_ctid() {
  if [ -n "$CT_ID" ]; then echo "$CT_ID"; return; fi
  pvesh get /cluster/nextid 2>/dev/null || {
    local max
    max=$(pct list 2>/dev/null | awk 'NR>1 {print $1}' | sort -n | tail -1)
    echo $(( ${max:-100} + 1 ))
  }
}

# Bevorzugt Thin-Pools (lvmthin) statt dir-Storages; interaktiv mit
# freiem Speicher, ohne TTY automatische Empfehlung.
pick_storage() {
  if [ -n "$CT_STORAGE" ]; then echo "$CT_STORAGE"; return; fi
  local recommended
  recommended="$(pvesm status 2>/dev/null | awk 'NR>1 && $3=="active" && ($2=="lvmthin"||$2=="thin") {print $1; exit}')"
  [ -n "$recommended" ] || recommended="$(pvesm status 2>/dev/null | awk 'NR>1 && $3=="active" && $2=="dir" {print $1; exit}')"
  if [ -z "$recommended" ]; then
    msg_error "Kein aktiver Storage (Typ lvmthin/dir) gefunden. Verfügbare Storages:"
    pvesm status 2>/dev/null | sed 's/^/    /' >&2 || true
    die "Bitte Storage explizit angeben: --storage <name>"
  fi

  if [ -t 0 ] && [ -r /dev/tty ]; then
    local names=() types=() frees=()
    local line n t a
    while IFS='|' read -r n t a; do
      [ -n "$n" ] || continue
      names+=("$n"); types+=("$t"); frees+=("$a")
    done < <(pvesm status 2>/dev/null | awk 'NR>1 && $3=="active" && ($2=="lvmthin"||$2=="thin"||$2=="dir"||$2=="lvm"||$2=="zfs"||$2=="btrfs") {print $1"|"$2"|"$6}')
    if (( ${#names[@]} > 1 )); then
      echo >&2
      msg_info "Verfügbare Storages für den Container (Rootfs: ${CT_ROOTFS} GB):" >&2
      local i free_gb warn def_idx=1 choice tries=0
      for i in "${!names[@]}"; do
        free_gb=$(( frees[i] / 1048576 ))
        warn=""
        [ "$free_gb" -lt "$CT_ROOTFS" ] && warn=" ⚠ zu wenig Platz!"
        if [ "${names[i]}" = "$recommended" ]; then
          printf "  %d) %-16s (%-8s) ★ empfohlen   %sG frei%s\n" $((i+1)) "${names[i]}" "${types[i]}" "$free_gb" "$warn" >&2
          def_idx=$((i+1))
        else
          printf "  %d) %-16s (%-8s)                  %sG frei%s\n" $((i+1)) "${names[i]}" "${types[i]}" "$free_gb" "$warn" >&2
        fi
      done
      while (( tries < 3 )); do
        tries=$((tries+1))
        read -r -p "Auswahl [1-${#names[@]}] (Enter = $def_idx, Standard '$recommended'): " choice < /dev/tty || choice=""
        if [ -z "$choice" ]; then echo "$recommended"; return; fi
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#names[@]} )); then
          echo "${names[choice-1]}"; return
        fi
        for i in "${!names[@]}"; do
          if [ "${names[i]}" = "$choice" ]; then echo "$choice"; return; fi
        done
        msg_warn "'$choice' ist keine gültige Auswahl – bitte Nummer oder Name eingeben."
      done
      msg_warn "Keine gültige Auswahl – nutze Empfehlung '$recommended'."
    elif (( ${#names[@]} == 1 )); then
      free_gb=$(( frees[0] / 1048576 ))
      msg_info "Storage: ${names[0]} (${types[0]}, ${free_gb}G frei)" >&2
    fi
  fi
  echo "$recommended"
}

pick_template() {
  local arch ref avail
  arch="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
  ref="$(pveam list "$TEMPLATE_STORAGE" 2>/dev/null \
        | grep -oE "vztmpl/debian-1[23]-standard[^ ]*_${arch}\.tar\.zst" \
        | sort -rV | head -1 || true)"
  if [ -z "$ref" ]; then
    msg_info "Kein passendes Debian-Template vorhanden – lade herunter" >&2
    avail="$(pveam available --section system 2>/dev/null \
             | grep -oE "debian-1[23]-standard[^ ]*_${arch}\.tar\.zst" \
             | sort -rV | head -1 || true)"
    if [ -n "$avail" ]; then
      pveam download "$TEMPLATE_STORAGE" "$avail" >/dev/null 2>&1 || true
    fi
    ref="$(pveam list "$TEMPLATE_STORAGE" 2>/dev/null \
          | grep -oE "vztmpl/debian-1[23]-standard[^ ]*_${arch}\.tar\.zst" \
          | sort -rV | head -1 || true)"
  fi
  [ -n "$ref" ] || die "Kein debian-12/13-standard-Template für ${arch} gefunden (pveam download ${TEMPLATE_STORAGE} …)"
  echo "${TEMPLATE_STORAGE}:${ref}"
}

verify_ct_started() {
  local id=$1 status
  status="$(pct status "$id" 2>/dev/null | awk '{print $2}')"
  [ "$status" = "running" ] || die "Container $id läuft nicht (Status: ${status:-unbekannt})"
  msg_ok "Container $id läuft"
}

ensure_ct_running() {
  local id=$1 status
  status="$(pct status "$id" 2>/dev/null | awk '{print $2}')"
  if [ "$status" != "running" ]; then
    msg_info "Container $id läuft nicht (Status: ${status:-unbekannt}) – starte ihn"
    pct start "$id" >/dev/null 2>&1 || true
    verify_ct_started "$id"
  fi
}

wait_ct_network() {
  local id=$1
  for _ in $(seq 1 30); do
    if pct exec "$id" -- getent hosts deb.debian.org >/dev/null 2>&1; then
      msg_ok "Netz im Container erreichbar"
      return 0
    fi
    sleep 2
  done
  die "Container $id bekommt keinen Netzwerkzugang (DNS/DHCP prüfen)"
}

# Lokale Projektdateien nutzen, wenn der Installer aus einem Checkout läuft
# (One-Liner über `bash -c` hat keine BASH_SOURCE und lädt von GitHub).
USE_LOCAL=0
LOCAL_ROOT=""
if [ "${TVRECORDER_FORCE_DOWNLOAD:-0}" != "1" ] && [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  _script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  _local_root="$(cd "${_script_dir}/.." && pwd)"
  if [ -f "${_local_root}/install/tvrecorder-inner.sh" ] && [ -f "${_local_root}/deploy/docker-compose.yml" ]; then
    USE_LOCAL=1
    LOCAL_ROOT="$_local_root"
  fi
  unset _script_dir _local_root
fi

fetch_repo_files() { # ZIELVERZEICHNIS
  local stage="$1" ok base
  if [ "$USE_LOCAL" -eq 1 ]; then
    cp "${LOCAL_ROOT}/install/tvrecorder-inner.sh" "${stage}/inner.sh"
    cp "${LOCAL_ROOT}/deploy/docker-compose.yml" "${stage}/docker-compose.yml"
    msg_info "Nutze lokale Projektdateien (${LOCAL_ROOT})"
    return 0
  fi

  ok=0
  for base in "https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}" \
              "https://cdn.jsdelivr.net/gh/${REPO_OWNER}/${REPO_NAME}@${REPO_BRANCH}"; do
    if wget -qLO "${stage}/inner.sh" "$base/install/tvrecorder-inner.sh" 2>/dev/null; then
      ok=1; break
    fi
  done
  [ "$ok" -eq 1 ] || die "Konnte tvrecorder-inner.sh nicht von GitHub laden"
  grep -q "TVRECORDER-INNER-VERSION" "${stage}/inner.sh" \
    || die "Inner-Skript ohne Versions-Marker – CDN-Lag? Bitte erneut versuchen."

  ok=0
  for base in "https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}" \
              "https://cdn.jsdelivr.net/gh/${REPO_OWNER}/${REPO_NAME}@${REPO_BRANCH}"; do
    if wget -qO "${stage}/docker-compose.yml" "$base/deploy/docker-compose.yml" 2>/dev/null; then
      ok=1; break
    fi
  done
  [ "$ok" -eq 1 ] || die "Konnte deploy/docker-compose.yml nicht von GitHub laden"
  grep -q "dispatcharr" "${stage}/docker-compose.yml" \
    || die "docker-compose.yml ohne dispatcharr-Eintrag – falsche Datei/CDN-Lag?"
}

push_and_run_inner() { # CT-ID
  local ctid="$1" m3u_env epg_env
  m3u_env="$(join_pipe ${CUSTOM_M3U_URLS[@]+"${CUSTOM_M3U_URLS[@]}"})"
  epg_env="$(join_pipe ${CUSTOM_EPG_URLS[@]+"${CUSTOM_EPG_URLS[@]}"})"
  STAGE_DIR="$(mktemp -d)"
  trap 'rm -rf "${STAGE_DIR:-}"' EXIT
  fetch_repo_files "$STAGE_DIR"

  msg_info "Übertrage Dateien in Container $ctid"
  pct push "$ctid" "${STAGE_DIR}/inner.sh" /root/tvrecorder-inner.sh --perms 0700 >/dev/null
  pct push "$ctid" "${STAGE_DIR}/docker-compose.yml" /root/tvrecorder-compose.yml --perms 0644 >/dev/null

  msg_info "Führe Installation im Container aus (Docker + Compose, kann einige Minuten dauern)"
  if ! pct exec "$ctid" -- env \
      APP_DIR="$APP_DIR" \
      SRC_COMPOSE="/root/tvrecorder-compose.yml" \
      SYSTEMD_DIR="/etc/systemd/system" \
      APP_PORT="$WEB_PORT" \
      JELLYFIN_PORT="$JELLYFIN_PORT" \
      TZ="$TZ_NAME" \
      IPTV_COUNTRIES="$IPTV_COUNTRIES" \
      FREE_TV_COUNTRIES="$FREE_TV_COUNTRIES" \
      FREE_TV_WORLD="$FREE_TV_WORLD" \
      M3U_CODES="$M3U_CODES" \
      CUSTOM_M3U_URLS="$m3u_env" \
      CUSTOM_EPG_URLS="$epg_env" \
      bash -c "set -o pipefail; bash /root/tvrecorder-inner.sh 2>&1 | tee /var/log/tvrecorder-setup.log"
  then
    msg_error "Inneres Skript fehlgeschlagen – Details siehe oben"
    [ "$DEBUG" -eq 1 ] || msg_error "Erneut mit --debug starten für bash -x"
    return 1
  fi
}

verify_installation() {
  local id=$1 code _ ps_out
  msg_info "Verifiziere Installation"

  ps_out="$(pct exec "$id" -- docker compose -f "${APP_DIR}/docker-compose.yml" ps --format '{{.Service}} {{.State}}' 2>/dev/null || true)"
  if printf '%s\n' "$ps_out" | grep -qE '^dispatcharr[[:space:]]+running$' \
     && printf '%s\n' "$ps_out" | grep -qE '^jellyfin[[:space:]]+running$'; then
    msg_ok "Container dispatcharr + jellyfin laufen"
  elif [ -n "$ps_out" ]; then
    msg_warn "Container-Status unklar:"
    printf '%s\n' "$ps_out" | sed 's/^/    /' >&2
  fi

  code=""
  for _ in $(seq 1 20); do
    code="$(pct exec "$id" -- curl -s -o /dev/null -w '%{http_code}' -m 8 "http://127.0.0.1:${WEB_PORT}/" 2>/dev/null || true)"
    [[ "$code" =~ ^(200|301|302|303|307|308)$ ]] && break
    sleep 1
  done
  if [[ "$code" =~ ^(200|301|302|303|307|308)$ ]]; then
    msg_ok "Dispatcharr antwortet im Container (HTTP ${code} auf Port ${WEB_PORT})"
  else
    msg_error "Dispatcharr antwortet nicht auf Port ${WEB_PORT} (HTTP ${code:-keine Antwort})"
    pct exec "$id" -- docker compose -f "${APP_DIR}/docker-compose.yml" logs --tail 60 2>/dev/null >&2 || true
    die "Verifikation fehlgeschlagen"
  fi

  code=""
  for _ in $(seq 1 20); do
    code="$(pct exec "$id" -- curl -s -o /dev/null -w '%{http_code}' -m 8 "http://127.0.0.1:${JELLYFIN_PORT}/health" 2>/dev/null || true)"
    [ "$code" = "200" ] && break
    sleep 1
  done
  if [ "$code" = "200" ]; then
    msg_ok "Jellyfin antwortet im Container (HTTP 200 auf Port ${JELLYFIN_PORT}/health)"
  else
    msg_error "Jellyfin antwortet nicht auf Port ${JELLYFIN_PORT}/health (HTTP ${code:-keine Antwort})"
    pct exec "$id" -- docker compose -f "${APP_DIR}/docker-compose.yml" logs --tail 60 2>/dev/null >&2 || true
    die "Verifikation fehlgeschlagen"
  fi

  if pct exec "$id" -- systemctl is-enabled --quiet tvrecorder-stack.service 2>/dev/null; then
    msg_ok "systemd-Unit tvrecorder-stack.service aktiviert (Autostart)"
  else
    msg_warn "systemd-Unit tvrecorder-stack.service ist NICHT aktiviert"
  fi
}

print_summary() {
  local ctid=$1 ip=$2
  local durl="http://${ip:-<container-ip>}:${WEB_PORT}"
  local jurl="http://${ip:-<container-ip>}:${JELLYFIN_PORT}"
  local ftv_label="${FREE_TV_COUNTRIES:-keine}"
  if [ "$FREE_TV_WORLD" = "1" ]; then ftv_label="${ftv_label}+world"; fi
  echo
  local bar="──────────────────────────────────────────────────────────────"
  echo "${C_OK}${C_BOLD}╭${bar}╮${C_RESET}"
  echo "${C_OK}${C_BOLD}│ ✅  INSTALLATION ERFOLGREICH                                │${C_RESET}"
  echo "${C_OK}├${bar}┤${C_RESET}"
  printf "${C_OK}│${C_RESET}  ${C_BOLD}Dispatcharr:${C_RESET} %-45s ${C_OK}│${C_RESET}\n" "$durl"
  printf "${C_OK}│${C_RESET}  ${C_BOLD}Jellyfin:${C_RESET}    %-45s ${C_OK}│${C_RESET}\n" "$jurl"
  printf "${C_OK}│${C_RESET}  ${C_BOLD}Container:${C_RESET}   %-45s ${C_OK}│${C_RESET}\n" "$ctid ($CT_HOSTNAME)"
  printf "${C_OK}│${C_RESET}  ${C_BOLD}Aufnahmen:${C_RESET}   %-45s ${C_OK}│${C_RESET}\n" "$APP_DIR/recordings"
  echo "${C_OK}├${bar}┤${C_RESET}"
  echo "${C_OK}│${C_RESET}  Logs:    pct exec $ctid -- docker compose -f $APP_DIR/docker-compose.yml logs -f"
  echo "${C_OK}│${C_RESET}  Status:  ${ONE_LINER} --status"
  echo "${C_OK}${C_BOLD}╰${bar}╯${C_RESET}"
  echo
  echo "  ${C_BOLD}Nächste Schritte:${C_RESET}"
  echo "    1) ${durl} öffnen → Admin-Konto anlegen (Setup nur aus privaten Netzen)."
  echo "    2) M3U + EPG: Die Dateien liegen unter /data/m3us & /data/epgs."
  echo "       In Dispatcharr: System → \"Auto Import Mapped Files\" aktivieren"
  echo "       ODER M3U & EPG Manager → Add Account/Add EPG."
  if [ "$IPTV_COUNTRIES" = "de" ] && [ ${#CUSTOM_M3U_URLS[@]} -eq 0 ] && [ ${#CUSTOM_EPG_URLS[@]} -eq 0 ]; then
    echo "         iptv-org DE + epgshare DE1 (Standard):"
    echo "         M3U: https://iptv-org.github.io/iptv/countries/de.m3u"
    echo "         EPG: https://epgshare01.online/epgshare01/epg_ripper_DE1.xml.gz"
  elif [ "$IPTV_COUNTRIES" = "world" ]; then
    echo "         iptv-org-Weltliste (index.country.m3u): Gruppen in Dispatcharr filtern;"
    echo "         kein automatisches EPG – ggf. --epg-url angeben."
  elif [ "$IPTV_COUNTRIES" = "none" ]; then
    echo "         iptv-org-Vorbelegung: keine (--countries none)"
  else
    echo "         iptv-org-Länder: ${IPTV_COUNTRIES} (M3U: countries/<cc>.m3u; EPG: epgshare01, soweit bekannt)"
  fi
  if [ -n "$FREE_TV_COUNTRIES" ] || [ "$FREE_TV_WORLD" = "1" ]; then
    echo "         Free-TV/IPTV: ${ftv_label} (M3U: playlists/playlist_<slug>.m3u8; EPG: epgshare01, soweit bekannt)"
  fi
  if [ -n "$M3U_CODES" ]; then
    echo "         m3u.codes: ${M3U_CODES} (playlists/<name>.m3u → m3ucodes-<name>.m3u; kein Auto-EPG)"
  fi
  if [ ${#CUSTOM_M3U_URLS[@]} -gt 0 ] || [ ${#CUSTOM_EPG_URLS[@]} -gt 0 ]; then
    echo "         Eigene Quellen: ${#CUSTOM_M3U_URLS[@]} M3U, ${#CUSTOM_EPG_URLS[@]} EPG (URLs in /opt/tvrecorder/.env)"
  fi
  echo "       Manifest: /opt/tvrecorder/.preseed-manifest"
  echo "    3) Channels prüfen, EPG zuordnen, im TV Guide Aufnahmen/Timer/Serienregeln anlegen."
  echo "    4) ${jurl} öffnen → Jellyfin-Setup, Bibliothek \"Aufnahmen\" auf /media/recordings;"
  echo "       Live-TV optional per Dispatcharr-M3U-/HDHR-URL (Buttons auf der Channels-Seite)."
  echo
  msg_warn "Privatsender (RTL/Pro7/SAT.1) nur über eigene legale Provider-Playlist – Waipu/Zattoo DRM nicht nutzbar."
  msg_warn "Web-UIs ohne TLS; nicht direkt ins Internet stellen."
  echo
}

do_install() {
  local existing ctid storage template ip existing_host
  if [ -n "$CT_ID" ]; then
    if pct status "$CT_ID" >/dev/null 2>&1; then
      existing_host="$(pct config "$CT_ID" 2>/dev/null | awk -F': ' '/^hostname:/{print $2}')"
      if [ "$existing_host" = "$CT_HOSTNAME" ]; then
        msg_info "Container '$CT_HOSTNAME' existiert bereits ($CT_ID) – Update-Modus"
        MODE="update"
      else
        die "CT $CT_ID existiert bereits (Hostname: '${existing_host:-unbekannt}') – andere --id wählen oder --hostname '$existing_host' nutzen"
      fi
    fi
  else
    existing="$(find_ct_by_hostname)"
    if [ -n "$existing" ]; then
      msg_info "Container '$CT_HOSTNAME' existiert bereits ($existing) – Update-Modus"
      MODE="update"
      CT_ID="$existing"
    fi
  fi

  ctid="${CT_ID:-$(next_free_ctid)}"
  CT_ID="$ctid"

  if [ "$MODE" = "update" ]; then
    msg_info "Aktualisiere Container $ctid"
    ensure_ct_running "$ctid"
    if [ -n "$RECORDINGS_PATH" ]; then
      msg_warn "--recordings-path wird nur bei Neuinstallation eingehängt – vorhandener Container bleibt unverändert."
    fi
  else
    storage="$(pick_storage)"
    [ -n "$storage" ] || die "Storage-Erkennung lieferte leeren Namen – bitte --storage <name> setzen"
    template="${CT_TEMPLATE:-$(pick_template)}"
    msg_info "Erstelle Container $ctid (Storage: $storage, Template: $template)"
    pct create "$ctid" "$template" \
      --hostname "$CT_HOSTNAME" \
      --cores "$CT_CORES" \
      --memory "$CT_MEMORY" \
      --swap "$CT_SWAP" \
      --rootfs "${storage}:${CT_ROOTFS}" \
      --net0 "name=eth0,bridge=${CT_BRIDGE},ip=${CT_IP:-dhcp},firewall=0" \
      --features "nesting=1,keyctl=1" \
      --unprivileged "$UNPRIVILEGED" \
      --onboot 1 \
      --description "${APP_NAME} – Dispatcharr + Jellyfin (Live-TV/EPG/DVR) Web-UI Port ${WEB_PORT}" \
      --tags "tvrecorder,dispatcharr,jellyfin" || die "pct create fehlgeschlagen"
    msg_ok "Container $ctid erstellt"

    if [ -n "$RECORDINGS_PATH" ]; then
      msg_info "Hänge Aufnahme-Pfad ein: ${RECORDINGS_PATH} → ${APP_DIR}/recordings"
      mkdir -p "$RECORDINGS_PATH" || die "Host-Pfad lässt sich nicht anlegen: $RECORDINGS_PATH"
      chown 100000:100000 "$RECORDINGS_PATH" 2>/dev/null \
        || msg_warn "chown 100000:100000 auf $RECORDINGS_PATH fehlgeschlagen – Schreibrechte im Container prüfen"
      pct set "$ctid" -mp0 "${RECORDINGS_PATH},mp=${APP_DIR}/recordings" \
        || die "Mount-Point konnte nicht gesetzt werden (pct set -mp0)"
    fi

    pct start "$ctid" >/dev/null 2>&1 || true
  fi

  verify_ct_started "$ctid"
  wait_ct_network "$ctid"

  if [ "$MODE" = "update" ]; then
    apply_env_defaults "$ctid"
    validate_args
  fi

  push_and_run_inner "$ctid"
  verify_installation "$ctid"

  ip="$(pct exec "$ctid" -- hostname -I 2>/dev/null | awk '{print $1}')"
  print_summary "$ctid" "$ip"
}

read_env_from_ct() { # CT-ID → DISPATCHARR_PORT=… JELLYFIN_PORT=… TZ=… (Zeilen)
  local id=$1
  pct exec "$id" -- cat "${APP_DIR}/.env" 2>/dev/null || true
}

apply_env_defaults() { # CT-ID – nicht explizit gesetzte Ports/TZ/Quellen aus .env übernehmen
  local id=$1 dump key val u
  local -a urls=()
  dump="$(read_env_from_ct "$id")"
  [ -n "$dump" ] || return 0
  while IFS='=' read -r key val; do
    case "$key" in
      DISPATCHARR_PORT)
        if [ "$PORT_SET" -eq 0 ] && [[ "$val" =~ ^[0-9]+$ ]]; then WEB_PORT="$val"; fi ;;
      JELLYFIN_PORT)
        if [ "$JELLYFIN_PORT_SET" -eq 0 ] && [[ "$val" =~ ^[0-9]+$ ]]; then JELLYFIN_PORT="$val"; fi ;;
      TZ)
        if [ "$TZ_SET" -eq 0 ] && [ -n "$val" ]; then TZ_NAME="$val"; fi ;;
      IPTV_COUNTRIES)
        if [ "$COUNTRIES_SET" -eq 0 ] && [ -n "$val" ]; then IPTV_COUNTRIES="$val"; fi ;;
      FREE_TV_COUNTRIES)
        if [ "$FREE_TV_SET" -eq 0 ] && [ -n "$val" ]; then FREE_TV_COUNTRIES="$val"; fi ;;
      FREE_TV_WORLD)
        if [ "$val" = "1" ] || [ "$val" = "true" ]; then FREE_TV_WORLD=1; fi ;;
      CUSTOM_M3U_URLS)
        if [ "$CUSTOM_M3U_SET" -eq 0 ] && [ -n "$val" ]; then
          urls=()
          IFS='|' read -r -a urls <<< "$val"
          CUSTOM_M3U_URLS=()
          for u in ${urls[@]+"${urls[@]}"}; do [ -n "$u" ] && CUSTOM_M3U_URLS+=("$u"); done
        fi ;;
      CUSTOM_EPG_URLS)
        if [ "$CUSTOM_EPG_SET" -eq 0 ] && [ -n "$val" ]; then
          urls=()
          IFS='|' read -r -a urls <<< "$val"
          CUSTOM_EPG_URLS=()
          for u in ${urls[@]+"${urls[@]}"}; do [ -n "$u" ] && CUSTOM_EPG_URLS+=("$u"); done
        fi ;;
      M3U_CODES)
        if [ "$M3U_CODES_SET" -eq 0 ] && [ -n "$val" ]; then M3U_CODES="$val"; M3U_CODES_OFF=0; fi ;;
    esac
  done <<< "$dump"
  return 0
}

do_update() {
  local id ip
  id="$(resolve_ct_id)"
  [ -n "$id" ] || die "Kein Container mit Hostname '$CT_HOSTNAME' gefunden – --id <ctid> angeben oder zuerst installieren"
  CT_ID="$id"
  ensure_ct_running "$id"
  wait_ct_network "$id"
  apply_env_defaults "$id"
  validate_args

  msg_info "Aktualisiere TVRecorder-Stack in Container $id (Daten + Aufnahmen bleiben)"
  push_and_run_inner "$id"
  verify_installation "$id"

  ip="$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}')"
  msg_ok "Update abgeschlossen – Dispatcharr: http://${ip:-<ip>}:${WEB_PORT} · Jellyfin: http://${ip:-<ip>}:${JELLYFIN_PORT}"
}

http_code_from_ct() { # CT-ID URL
  local id=$1 url=$2
  pct exec "$id" -- curl -s -o /dev/null -w '%{http_code}' -m 8 "$url" 2>/dev/null || true
}

do_status() {
  local id ip status dcode jcode ps_out ftv_label
  id="$(resolve_ct_id)"
  if [ -z "$id" ]; then
    msg_info "Kein Container mit Hostname '$CT_HOSTNAME' gefunden."
    exit 0
  fi
  status="$(pct status "$id" 2>/dev/null | awk '{print $2}')"
  if [ "$status" != "running" ]; then
    echo "Container $id ist nicht gestartet (${status:-unbekannt})."
    exit 0
  fi
  apply_env_defaults "$id"
  ip="$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}')"
  dcode="$(http_code_from_ct "$id" "http://127.0.0.1:${WEB_PORT}/")"
  jcode="$(http_code_from_ct "$id" "http://127.0.0.1:${JELLYFIN_PORT}/health")"
  ps_out="$(pct exec "$id" -- docker compose -f "${APP_DIR}/docker-compose.yml" ps --format '{{.Service}} {{.State}}' 2>/dev/null || true)"

  echo "Container:   $id ($CT_HOSTNAME)"
  echo "Status:      running"
  echo "IP:          ${ip:-unbekannt}"
  echo "Dispatcharr: http://${ip:-<ip>}:${WEB_PORT}  (HTTP ${dcode:-000})"
  echo "Jellyfin:    http://${ip:-<ip>}:${JELLYFIN_PORT}  (HTTP ${jcode:-000})"
  echo "Aufnahmen:   ${APP_DIR}/recordings"
  ftv_label="${FREE_TV_COUNTRIES:-keine}"
  if [ "$FREE_TV_WORLD" = "1" ]; then ftv_label="${ftv_label}+world"; fi
  echo "Quellen:     iptv-org=${IPTV_COUNTRIES}, free-tv=${ftv_label}, m3u-codes=${M3U_CODES:-keine}, eigene M3U: ${#CUSTOM_M3U_URLS[@]}, eigene EPG: ${#CUSTOM_EPG_URLS[@]}"
  if [ -n "$ps_out" ]; then
    echo "Dienste:"
    printf '%s\n' "$ps_out" | sed 's/^/  /'
  fi
}

do_uninstall() {
  local id mp host_rec reply
  id="$(resolve_ct_id)"
  if [ -z "$id" ]; then
    msg_info "Kein Container mit Hostname '$CT_HOSTNAME' gefunden – nichts zu tun."
    exit 0
  fi
  mp="$(pct config "$id" 2>/dev/null | awk -F': ' '/^mp0:/{print $2; exit}' || true)"
  host_rec=""
  if [ -n "$mp" ]; then
    host_rec="${mp%%,*}"
  fi
  if [ "$ASSUME_YES" -ne 1 ]; then
    read -r -p "Container $id ($APP_NAME) wirklich löschen? [j/N] " reply || reply=""
    case "$reply" in j|ja|J|Ja|YES|yes|y) ;; *) echo "Abbruch."; exit 0 ;; esac
  fi
  pct stop "$id" >/dev/null 2>&1 || true
  pct destroy "$id" --purge || die "Container $id konnte nicht gelöscht werden"
  msg_ok "Container $id entfernt"
  if [ -n "$host_rec" ]; then
    msg_info "Externer Aufnahme-Pfad bleibt erhalten: $host_rec"
  fi
}

main() {
  header
  parse_args "$@"
  require_host_prereqs

  case "$MODE" in
    status)    do_status; exit 0 ;;
    uninstall) do_uninstall; exit 0 ;;
    update)    do_update; exit 0 ;;
  esac

  do_install
}

main "$@"
