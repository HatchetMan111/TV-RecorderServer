#!/usr/bin/env bash
# =============================================================================
#  TVRecorder-Proxmox – In-Container-Setup (läuft im LXC, nicht auf dem Host)
#  TVRECORDER-INNER-VERSION 1
#
#  Installiert Docker CE (offizielles Debian-Repo), legt /opt/tvrecorder an,
#  schreibt .env + docker-compose.yml, lädt Standard-M3U/EPG vor, startet
#  Dispatcharr (AIO) + Jellyfin und wartet auf deren HTTP-Bereitschaft.
#  Idempotent: bei Update bleiben Daten und Aufnahmen erhalten.
# =============================================================================
set -Eeuo pipefail

APP_DIR="${APP_DIR:-/opt/tvrecorder}"
SRC_COMPOSE="${SRC_COMPOSE:-/root/tvrecorder-compose.yml}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
APP_PORT="${APP_PORT:-9191}"
JF_PORT="${JELLYFIN_PORT:-8096}"
TZ_NAME="${TZ:-Europe/Berlin}"

COMPOSE_FILE="${APP_DIR}/docker-compose.yml"
ENV_FILE="${APP_DIR}/.env"
DISPATCHARR_DATA="${APP_DIR}/data/dispatcharr"
JELLYFIN_DATA="${APP_DIR}/data/jellyfin"
RECORDINGS_DIR="${APP_DIR}/recordings"

M3U_URL="https://iptv-org.github.io/iptv/countries/de.m3u"
EPG_URL="https://epgshare01.online/epgshare01/epg_ripper_DE1.xml.gz"

export DEBIAN_FRONTEND=noninteractive

info() { echo "ℹ $*"; }
ok()   { echo "✔ $*"; }
warn() { echo "⚠ $*" >&2; }
err()  { echo "✘ $*" >&2; }
die()  { err "$*"; exit 1; }

apt_update() {
    apt-get update -qq >/dev/null 2>&1 || apt-get update
}

install_docker() {
    if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        info "Docker bereits vorhanden: $(docker --version 2>/dev/null | head -1)"
        return 0
    fi

    info "Docker CE installieren (offizielles Debian-Repo)"
    mkdir -p /etc/apt/keyrings /etc/apt/sources.list.d
    curl -fsSL --retry 3 --retry-delay 2 -o /etc/apt/keyrings/docker.asc \
        https://download.docker.com/linux/debian/gpg \
        || die "Docker-GPG-Key nicht ladbar (https://download.docker.com/linux/debian/gpg). Debug: pct enter <CT> && curl -fsSL https://download.docker.com/linux/debian/gpg | head"
    chmod a+r /etc/apt/keyrings/docker.asc

    local codename arch
    codename="$(awk -F= '/^VERSION_CODENAME=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true)"
    codename="${codename:-bookworm}"
    arch="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian %s stable\n' \
        "$arch" "$codename" > /etc/apt/sources.list.d/docker.list

    apt_update || die "apt-get update mit Docker-Repo fehlgeschlagen. Debug: pct enter <CT> && cat /etc/apt/sources.list.d/docker.list && apt-get update"
    apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-compose-plugin >/dev/null \
        || die "Docker-Pakete lassen sich nicht installieren. Debug: pct enter <CT> && apt-get install docker-ce docker-ce-cli containerd.io docker-compose-plugin"

    command -v docker >/dev/null 2>&1 || die "docker fehlt nach der Installation (PATH: $PATH)"
    docker compose version >/dev/null 2>&1 || die "docker compose (v2-Plugin) fehlt. Debug: pct enter <CT> && ls /usr/libexec/docker/cli-plugins/"
    ok "Docker CE installiert: $(docker --version 2>/dev/null | head -1)"
}

start_docker() {
    systemctl enable docker >/dev/null 2>&1 || true
    if ! docker info >/dev/null 2>&1; then
        systemctl start docker >/dev/null 2>&1 || true
        local _
        for _ in $(seq 1 30); do
            docker info >/dev/null 2>&1 && break
            sleep 1
        done
    fi
    docker info >/dev/null 2>&1 || die "Docker-Daemon startet nicht. Debug: pct enter <CT> && systemctl status docker && journalctl -u docker -e"
    ok "Docker-Daemon bereit"
}

write_config() {
    mkdir -p "${DISPATCHARR_DATA}/m3us" "${DISPATCHARR_DATA}/epgs" "${DISPATCHARR_DATA}/recordings" \
             "${JELLYFIN_DATA}/config" "${JELLYFIN_DATA}/cache" \
             "${RECORDINGS_DIR}"
    chmod 755 "${APP_DIR}" "${DISPATCHARR_DATA}" "${JELLYFIN_DATA}" "${RECORDINGS_DIR}" 2>/dev/null || true

    [[ -f "$SRC_COMPOSE" ]] || die "docker-compose.yml fehlt (${SRC_COMPOSE})"
    cp "$SRC_COMPOSE" "$COMPOSE_FILE"

    cat > "$ENV_FILE" <<EOF
DISPATCHARR_PORT=${APP_PORT}
JELLYFIN_PORT=${JF_PORT}
TZ=${TZ_NAME}
EOF
    chmod 600 "$ENV_FILE"
    ok "Datenverzeichnisse + docker-compose.yml + .env geschrieben unter ${APP_DIR}"
}

download_source() { # URL ZIEL MAXTIME → 0=normal, 2=DoH-Fallback, 1=fehlgeschlagen
    local url="$1" dest="$2" max="$3"
    local tmp="${dest}.tmp"
    if curl -fsSL --retry 2 --connect-timeout 10 --max-time "$max" -o "$tmp" "$url" 2>/dev/null \
       && [ -s "$tmp" ]; then
        mv "$tmp" "$dest"
        return 0
    fi
    rm -f "$tmp"
    # LAN-DNS-Filter (liefert 0.0.0.0) → zweiter Versuch über Cloudflare-DoH
    if curl -fsSL --doh-url https://cloudflare-dns.com/dns-query --retry 1 \
           --connect-timeout 10 --max-time "$max" -o "$tmp" "$url" 2>/dev/null \
       && [ -s "$tmp" ]; then
        mv "$tmp" "$dest"
        return 2
    fi
    rm -f "$tmp"
    return 1
}

preseed_sources() {
    # Best effort: schlägt ein Download fehl, läuft das Setup trotzdem weiter.
    local rc=0
    rc=0
    download_source "$M3U_URL" "${DISPATCHARR_DATA}/m3us/iptv-org-de.m3u" 90 || rc=$?
    if [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ]; then
        [ "$rc" -eq 2 ] && warn "System-DNS blockiert – M3U per DoH-Fallback geladen"
        ok "M3U vorgeladen: /data/m3us/iptv-org-de.m3u"
    else
        warn "M3U (iptv-org DE) nicht ladbar – später im Dispatcharr-UI eintragen: ${M3U_URL}"
    fi

    rc=0
    download_source "$EPG_URL" "${DISPATCHARR_DATA}/epgs/epg_ripper_DE1.xml.gz" 120 || rc=$?
    if [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ]; then
        [ "$rc" -eq 2 ] && warn "System-DNS blockiert – EPG per DoH-Fallback geladen"
        ok "EPG vorgeladen: /data/epgs/epg_ripper_DE1.xml.gz"
    else
        warn "EPG (epgshare DE1) nicht ladbar – später im Dispatcharr-UI eintragen: ${EPG_URL}"
    fi
}

pull_images() {
    docker compose -f "$COMPOSE_FILE" config -q \
        || die "docker compose config meldet Fehler (Compose-Datei/.env prüfen). Debug: pct enter <CT> && cd ${APP_DIR} && docker compose config"
    ok "Compose-Konfiguration gültig"

    local attempt pulled=0
    for attempt in 1 2 3; do
        if docker compose -f "$COMPOSE_FILE" pull --quiet; then
            pulled=1
            break
        fi
        warn "docker compose pull fehlgeschlagen (Versuch ${attempt}/3)"
        [ "$attempt" -lt 3 ] && sleep 4
    done
    [ "$pulled" -eq 1 ] \
        || die "docker compose pull nach 3 Versuchen fehlgeschlagen (Images: ghcr.io/dispatcharr/dispatcharr, jellyfin/jellyfin). Debug: pct enter <CT> && docker compose -f ${COMPOSE_FILE} pull"
    ok "Docker-Images geladen"
}

start_stack() {
    local attempt started=0
    for attempt in 1 2 3; do
        if docker compose -f "$COMPOSE_FILE" up -d; then
            started=1
            break
        fi
        warn "docker compose up -d fehlgeschlagen (Versuch ${attempt}/3)"
        [ "$attempt" -lt 3 ] && sleep 4
    done
    [ "$started" -eq 1 ] \
        || die "docker compose up -d nach 3 Versuchen fehlgeschlagen. Debug: pct enter <CT> && docker compose -f ${COMPOSE_FILE} ps -a && docker compose -f ${COMPOSE_FILE} logs --tail 80"
    ok "Container gestartet (dispatcharr, jellyfin)"
}

write_unit() {
    mkdir -p "$SYSTEMD_DIR"
    cat > "${SYSTEMD_DIR}/tvrecorder-stack.service" <<EOF
[Unit]
Description=TVRecorder Stack (Dispatcharr + Jellyfin)
Requires=docker.service
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=${APP_DIR}
ExecStart=/usr/bin/docker compose -f ${COMPOSE_FILE} up -d
ExecStop=/usr/bin/docker compose -f ${COMPOSE_FILE} down

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable tvrecorder-stack.service >/dev/null 2>&1 || true
    ok "systemd-Unit tvrecorder-stack.service geschrieben und aktiviert"
}

wait_http() { # URL REGEX VERSUCHE
    local url="$1" pattern="$2" tries="$3" code="" _
    for _ in $(seq 1 "$tries"); do
        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$url" 2>/dev/null || true)"
        if [[ "$code" =~ $pattern ]]; then
            echo "$code"
            return 0
        fi
        sleep 2
    done
    echo "${code:-000}"
    return 1
}

wait_services() {
    local code
    info "Warte auf Dispatcharr (Port ${APP_PORT})"
    code="$(wait_http "http://127.0.0.1:${APP_PORT}/" '^(200|301|302|303|307|308)$' 90)" \
        || die "Dispatcharr antwortet nicht auf Port ${APP_PORT} (letzter HTTP-Code: ${code}). Debug: pct enter <CT> && docker compose -f ${COMPOSE_FILE} logs --tail 80 dispatcharr"
    ok "Dispatcharr antwortet (HTTP ${code} auf Port ${APP_PORT})"

    info "Warte auf Jellyfin (Port ${JF_PORT})"
    code="$(wait_http "http://127.0.0.1:${JF_PORT}/health" '^200$' 90)" \
        || die "Jellyfin antwortet nicht auf Port ${JF_PORT}/health (letzter HTTP-Code: ${code}). Debug: pct enter <CT> && docker compose -f ${COMPOSE_FILE} logs --tail 80 jellyfin"
    ok "Jellyfin antwortet (HTTP ${code} auf Port ${JF_PORT})"
}

main() {
    info "TVRecorder-Setup startet (Ports: Dispatcharr ${APP_PORT}, Jellyfin ${JF_PORT}, TZ ${TZ_NAME})"
    apt_update
    apt-get install -y -qq curl ca-certificates gnupg python3 >/dev/null \
        || die "Basiswerkzeuge lassen sich nicht installieren"
    command -v curl >/dev/null 2>&1 || die "curl fehlt nach apt-Installation"
    ok "Basiswerkzeuge vorhanden"

    install_docker
    start_docker
    write_config
    preseed_sources
    pull_images
    start_stack
    write_unit
    wait_services

    echo
    ok "Setup abgeschlossen: Dispatcharr :${APP_PORT} · Jellyfin :${JF_PORT} · Aufnahmen: ${RECORDINGS_DIR}"
}

main "$@"
