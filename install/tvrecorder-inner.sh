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

IPTV_COUNTRIES="${IPTV_COUNTRIES:-de}"
FREE_TV_COUNTRIES="${FREE_TV_COUNTRIES:-}"
FREE_TV_WORLD="${FREE_TV_WORLD:-0}"
M3U_CODES="${M3U_CODES:-}"
CUSTOM_M3U_URLS="${CUSTOM_M3U_URLS:-}"
CUSTOM_EPG_URLS="${CUSTOM_EPG_URLS:-}"
IPTV_ORG_BASE="https://iptv-org.github.io/iptv"
FREE_TV_BASE="https://raw.githubusercontent.com/Free-TV/IPTV/master"
M3U_CODES_BASE="https://m3u.codes/playlists"
EPGSHARE_BASE="https://epgshare01.online/epgshare01"
PRESEED_MANIFEST="${APP_DIR}/.preseed-manifest"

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
IPTV_COUNTRIES=${IPTV_COUNTRIES}
FREE_TV_COUNTRIES=${FREE_TV_COUNTRIES}
FREE_TV_WORLD=${FREE_TV_WORLD}
M3U_CODES=${M3U_CODES}
CUSTOM_M3U_URLS=${CUSTOM_M3U_URLS}
CUSTOM_EPG_URLS=${CUSTOM_EPG_URLS}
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

OLD_MANIFEST=()
MANAGED_FILES=()

load_old_manifest() {
    OLD_MANIFEST=()
    [ -f "$PRESEED_MANIFEST" ] || return 0
    local rel
    while IFS= read -r rel || [ -n "$rel" ]; do
        [ -n "$rel" ] && OLD_MANIFEST+=("$rel")
    done < "$PRESEED_MANIFEST"
}

is_managed() { # REL
    local needle="$1" rel
    for rel in ${MANAGED_FILES[@]+"${MANAGED_FILES[@]}"}; do
        [ "$rel" = "$needle" ] && return 0
    done
    return 1
}

remember_file() { # REL
    is_managed "$1" || MANAGED_FILES+=("$1")
}

cleanup_stale_managed() {
    local rel path
    for rel in ${OLD_MANIFEST[@]+"${OLD_MANIFEST[@]}"}; do
        is_managed "$rel" && continue
        case "$rel" in
            m3us/*|epgs/*) ;;
            *) warn "Manifest-Eintrag ignoriert (ungültiger Pfad): $rel"; continue ;;
        esac
        case "$rel" in
            *..*|*/*/*) warn "Manifest-Eintrag ignoriert (ungültiger Pfad): $rel"; continue ;;
        esac
        path="${DISPATCHARR_DATA}/${rel}"
        if [ -f "$path" ]; then
            rm -f -- "$path" && info "Alte vorgeladene Datei entfernt: /data/${rel}"
        fi
    done
}

write_manifest() {
    if ! : > "$PRESEED_MANIFEST"; then
        warn "Preseed-Manifest nicht schreibbar: ${PRESEED_MANIFEST}"
        return 0
    fi
    local rel
    for rel in ${MANAGED_FILES[@]+"${MANAGED_FILES[@]}"}; do
        printf '%s\n' "$rel" >> "$PRESEED_MANIFEST"
    done
    chmod 644 "$PRESEED_MANIFEST" 2>/dev/null || true
}

epg_code_for_country() { # ISO2 → epgshare01-Kürzel (leer = unbekannt)
    case "$1" in
        de) echo DE1 ;; at) echo AT1 ;; ch) echo CH1 ;; it) echo IT1 ;;
        fr) echo FR1 ;; es) echo ES1 ;; nl) echo NL1 ;; pl) echo PL1 ;;
        gb) echo UK1 ;; us) echo US2 ;; ca) echo CA2 ;; au) echo AU1 ;;
        dk) echo DK1 ;; se) echo SE1 ;; no) echo NO1 ;; fi) echo FI1 ;;
        be) echo BE2 ;; cz) echo CZ1 ;; pt) echo PT1 ;; ro) echo RO1 ;;
        sk) echo SK1 ;; gr) echo GR1 ;; hu) echo HU1 ;; hr) echo HR1 ;;
        rs) echo RS1 ;; bg) echo BG1 ;; ie) echo IE1 ;; lu) echo LU1 ;;
        lt) echo LT1 ;; lv) echo LV1 ;; mt) echo MT1 ;; cy) echo CY1 ;;
        al) echo AL1 ;; ba) echo BA1 ;; il) echo IL1 ;; ae) echo AE1 ;;
        sa) echo SA2 ;; in) echo IN1 ;; jp) echo JP1 ;; kr) echo KR1 ;;
        th) echo TH1 ;; vn) echo VN1 ;; id) echo ID1 ;; my) echo MY1 ;;
        sg) echo SG1 ;; nz) echo NZ1 ;; mx) echo MX1 ;; br) echo BR1 ;;
        ar) echo AR1 ;; cl) echo CL1 ;; co) echo CO1 ;; pe) echo PE1 ;;
        za) echo ZA1 ;; ua) echo UA1 ;; kz) echo KZ1 ;;
        *) echo "" ;;
    esac
}

epg_ext_from_url() { # URL → Dateiendung für Dispatcharr
    local u="${1%%\?*}" base lower
    base="${u##*/}"
    lower="${base,,}"
    case "$lower" in
        *.xml.gz|*.gz) printf 'xml.gz' ;;
        *.zip) printf 'xml.zip' ;;
        *.xz) printf 'xml.xz' ;;
        *) printf 'xml' ;;
    esac
}

free_tv_resolve() { # Token (ISO2 oder Free-TV-Slug) → "Code|Slug"
    case "$1" in
        world) printf 'world|\n' ;;
        al|albania) printf 'al|albania\n' ;;
        ad|andorra) printf 'ad|andorra\n' ;;
        ar|argentina) printf 'ar|argentina\n' ;;
        am|armenia) printf 'am|armenia\n' ;;
        au|australia) printf 'au|australia\n' ;;
        at|austria) printf 'at|austria\n' ;;
        az|azerbaijan) printf 'az|azerbaijan\n' ;;
        by|belarus) printf 'by|belarus\n' ;;
        be|belgium) printf 'be|belgium\n' ;;
        ba|bosnia_and_herzegovina) printf 'ba|bosnia_and_herzegovina\n' ;;
        br|brazil) printf 'br|brazil\n' ;;
        bg|bulgaria) printf 'bg|bulgaria\n' ;;
        ca|canada) printf 'ca|canada\n' ;;
        td|chad) printf 'td|chad\n' ;;
        cl|chile) printf 'cl|chile\n' ;;
        cn|china) printf 'cn|china\n' ;;
        cr|costa_rica) printf 'cr|costa_rica\n' ;;
        hr|croatia) printf 'hr|croatia\n' ;;
        cy|cyprus) printf 'cy|cyprus\n' ;;
        cz|czech_republic) printf 'cz|czech_republic\n' ;;
        dk|denmark) printf 'dk|denmark\n' ;;
        do|dominican_republic) printf 'do|dominican_republic\n' ;;
        eg|egypt) printf 'eg|egypt\n' ;;
        ee|estonia) printf 'ee|estonia\n' ;;
        fo|faroe_islands) printf 'fo|faroe_islands\n' ;;
        fi|finland) printf 'fi|finland\n' ;;
        fr|france) printf 'fr|france\n' ;;
        ge|georgia) printf 'ge|georgia\n' ;;
        de|germany) printf 'de|germany\n' ;;
        gr|greece) printf 'gr|greece\n' ;;
        gl|greenland) printf 'gl|greenland\n' ;;
        hk|hong_kong|hongkong) printf 'hk|hong_kong\n' ;;
        hu|hungary) printf 'hu|hungary\n' ;;
        is|iceland) printf 'is|iceland\n' ;;
        in|india) printf 'in|india\n' ;;
        id|indonesia) printf 'id|indonesia\n' ;;
        ir|iran) printf 'ir|iran\n' ;;
        iq|iraq) printf 'iq|iraq\n' ;;
        ie|ireland) printf 'ie|ireland\n' ;;
        il|israel) printf 'il|israel\n' ;;
        it|italy) printf 'it|italy\n' ;;
        jp|japan) printf 'jp|japan\n' ;;
        kz|kazakhstan) printf 'kz|kazakhstan\n' ;;
        ke|kenya) printf 'ke|kenya\n' ;;
        kr|korea) printf 'kr|korea\n' ;;
        xk|kosovo) printf 'xk|kosovo\n' ;;
        lv|latvia) printf 'lv|latvia\n' ;;
        lb|lebanon) printf 'lb|lebanon\n' ;;
        lt|lithuania) printf 'lt|lithuania\n' ;;
        lu|luxembourg) printf 'lu|luxembourg\n' ;;
        mo|macau) printf 'mo|macau\n' ;;
        mt|malta) printf 'mt|malta\n' ;;
        mx|mexico) printf 'mx|mexico\n' ;;
        md|moldova) printf 'md|moldova\n' ;;
        mc|monaco) printf 'mc|monaco\n' ;;
        mn|mongolia) printf 'mn|mongolia\n' ;;
        me|montenegro) printf 'me|montenegro\n' ;;
        nl|netherlands) printf 'nl|netherlands\n' ;;
        ng|nigeria) printf 'ng|nigeria\n' ;;
        kp|north_korea) printf 'kp|north_korea\n' ;;
        mk|north_macedonia) printf 'mk|north_macedonia\n' ;;
        no|norway) printf 'no|norway\n' ;;
        py|paraguay) printf 'py|paraguay\n' ;;
        pe|peru) printf 'pe|peru\n' ;;
        pl|poland) printf 'pl|poland\n' ;;
        pt|portugal) printf 'pt|portugal\n' ;;
        qa|qatar) printf 'qa|qatar\n' ;;
        ro|romania) printf 'ro|romania\n' ;;
        ru|russia) printf 'ru|russia\n' ;;
        sm|san_marino) printf 'sm|san_marino\n' ;;
        sa|saudi_arabia) printf 'sa|saudi_arabia\n' ;;
        rs|serbia) printf 'rs|serbia\n' ;;
        sk|slovakia) printf 'sk|slovakia\n' ;;
        si|slovenia) printf 'si|slovenia\n' ;;
        so|somalia) printf 'so|somalia\n' ;;
        es|spain) printf 'es|spain\n' ;;
        se|sweden) printf 'se|sweden\n' ;;
        ch|switzerland) printf 'ch|switzerland\n' ;;
        tw|taiwan) printf 'tw|taiwan\n' ;;
        tt|trinidad) printf 'tt|trinidad\n' ;;
        tr|turkey) printf 'tr|turkey\n' ;;
        tm|turkmenistan) printf 'tm|turkmenistan\n' ;;
        ua|ukraine) printf 'ua|ukraine\n' ;;
        ae|united_arab_emirates) printf 'ae|united_arab_emirates\n' ;;
        gb|uk|united_kingdom) printf 'gb|uk\n' ;;
        us|usa|united_states) printf 'us|usa\n' ;;
        ve|venezuela) printf 've|venezuela\n' ;;
        *) printf '%s|%s\n' "$1" "$1" ;;
    esac
}

m3u_download() { # LABEL URL DATEINAME [MAXTIME] [URL_LOG]
    local label="$1" url="$2" name="$3" maxtime="${4:-90}" show_url="${5:-1}"
    local dest="${DISPATCHARR_DATA}/m3us/${name}" rel="m3us/${name}" rc=0
    download_source "$url" "$dest" "$maxtime" || rc=$?
    if [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ]; then
        [ "$rc" -eq 2 ] && warn "System-DNS blockiert – M3U per DoH-Fallback geladen"
        ok "M3U vorgeladen: /data/${rel}"
        remember_file "$rel"
    elif [ -f "$dest" ]; then
        if [ "$show_url" = "1" ]; then
            warn "M3U (${label}) nicht ladbar – alte Datei bleibt erhalten: ${url}"
        else
            warn "M3U (${label}) nicht ladbar – alte Datei bleibt erhalten"
        fi
        remember_file "$rel"
    else
        if [ "$show_url" = "1" ]; then
            warn "M3U (${label}) nicht ladbar – später im Dispatcharr-UI eintragen: ${url}"
        else
            warn "M3U (${label}) nicht ladbar – URL im Container prüfen oder im UI eintragen"
        fi
    fi
}

epg_download_url() { # LABEL URL DATEINAME [MAXTIME] [URL_LOG]
    local label="$1" url="$2" name="$3" maxtime="${4:-120}" show_url="${5:-1}"
    local dest="${DISPATCHARR_DATA}/epgs/${name}" rel="epgs/${name}" rc=0
    if is_managed "$rel"; then return 0; fi
    download_source "$url" "$dest" "$maxtime" || rc=$?
    if [ "$rc" -eq 0 ] || [ "$rc" -eq 2 ]; then
        [ "$rc" -eq 2 ] && warn "System-DNS blockiert – EPG per DoH-Fallback geladen"
        ok "EPG vorgeladen: /data/${rel}"
        remember_file "$rel"
    elif [ -f "$dest" ]; then
        if [ "$show_url" = "1" ]; then
            warn "EPG (${label}) nicht ladbar – alte Datei bleibt erhalten: ${url}"
        else
            warn "EPG (${label}) nicht ladbar – alte Datei bleibt erhalten"
        fi
        remember_file "$rel"
    else
        if [ "$show_url" = "1" ]; then
            warn "EPG (${label}) nicht ladbar – später im Dispatcharr-UI eintragen: ${url}"
        else
            warn "EPG (${label}) nicht ladbar – URL im Container prüfen oder im UI eintragen"
        fi
    fi
}

epg_download() { # CODE
    local code="$1"
    epg_download_url "epgshare ${code}" \
        "${EPGSHARE_BASE}/epg_ripper_${code}.xml.gz" \
        "epg_ripper_${code}.xml.gz" 120 1
}

preseed_sources() {
    # Best effort: schlägt ein Download fehl, läuft das Setup trotzdem weiter.
    local cc code url u dest ext idx token resolved slug epg_code want_ftv_world
    local -a countries=() ftv_countries=() m3u_codes=() custom_m3us=() custom_epgs=()
    local -A ftv_seen=() codes_seen=()
    MANAGED_FILES=()
    load_old_manifest
    mkdir -p "${DISPATCHARR_DATA}/m3us" "${DISPATCHARR_DATA}/epgs" \
        || { warn "M3U-/EPG-Verzeichnisse nicht anlegbar – Vorladen übersprungen"; return 0; }

    case "$IPTV_COUNTRIES" in
        none)
            info "iptv-org-Vorbelegung deaktiviert (IPTV_COUNTRIES=none)" ;;
        world)
            url="${IPTV_ORG_BASE}/index.country.m3u"
            m3u_download "iptv-org world" "$url" "iptv-org-world.m3u" 120 1
            if is_managed "m3us/iptv-org-world.m3u"; then
                warn "Weltliste geladen: sehr viele Kanäle – in Dispatcharr nur benötigte Gruppen aktivieren; kein automatisches EPG (ggf. --epg-url nutzen)"
            fi ;;
        *)
            IFS=',' read -r -a countries <<< "$IPTV_COUNTRIES"
            if (( ${#countries[@]} == 0 )); then
                warn "Keine iptv-org-Länder konfiguriert – M3U/EPG werden nicht vorgeladen"
            fi
            for cc in "${countries[@]}"; do
                cc="$(printf '%s' "$cc" | tr '[:upper:]' '[:lower:]')"
                if ! [[ "$cc" =~ ^[a-z]{2}$ ]]; then
                    warn "Ungültiger Ländercode ignoriert: '${cc}'"
                    continue
                fi
                url="${IPTV_ORG_BASE}/countries/${cc}.m3u"
                m3u_download "iptv-org ${cc^^}" "$url" "iptv-org-${cc}.m3u" 90 1
                code="$(epg_code_for_country "$cc")"
                if [ -z "$code" ]; then
                    warn "Kein automatisches EPG für Land '${cc}' bekannt – ggf. --epg-url nutzen"
                else
                    epg_download "$code"
                fi
            done ;;
    esac

    want_ftv_world=0
    if [ "$FREE_TV_WORLD" = "1" ]; then want_ftv_world=1; fi
    if [ -n "$FREE_TV_COUNTRIES" ] || [ "$want_ftv_world" -eq 1 ]; then
        if [ -n "$FREE_TV_COUNTRIES" ]; then
            IFS=',' read -r -a ftv_countries <<< "$FREE_TV_COUNTRIES"
        fi
        for token in ${ftv_countries[@]+"${ftv_countries[@]}"}; do
            token="$(printf '%s' "$token" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
            [ -n "$token" ] || continue
            if ! [[ "$token" =~ ^[a-z0-9_]{2,40}$ ]]; then
                warn "Ungültiger Free-TV-Ländercode ignoriert: '${token}'"
                continue
            fi
            resolved="$(free_tv_resolve "$token")"
            code="${resolved%%|*}"
            slug="${resolved#*|}"
            if [ -n "${ftv_seen[$code]+x}" ]; then
                continue
            fi
            ftv_seen[$code]=1
            if [ "$code" = "world" ]; then
                want_ftv_world=1
                continue
            fi
            m3u_download "free-tv ${code^^}" "${FREE_TV_BASE}/playlists/playlist_${slug}.m3u8" "freetv-${code}.m3u" 90 1
            epg_code="$(epg_code_for_country "$code")"
            if [ -n "$epg_code" ]; then
                epg_download "$epg_code"
            else
                warn "Kein automatisches EPG für Free-TV-Land '${code}' bekannt – ggf. --epg-url nutzen"
            fi
        done
        if [ "$want_ftv_world" -eq 1 ]; then
            m3u_download "free-tv world" "${FREE_TV_BASE}/playlist.m3u8" "freetv-world.m3u" 120 1
            if is_managed "m3us/freetv-world.m3u"; then
                warn "Free-TV-Weltliste geladen: viele Kanäle – in Dispatcharr nur benötigte Gruppen aktivieren; kein automatisches EPG (ggf. --epg-url nutzen)"
            fi
        fi
    fi

    if [ -n "$M3U_CODES" ]; then
        IFS=',' read -r -a m3u_codes <<< "$M3U_CODES"
        for token in ${m3u_codes[@]+"${m3u_codes[@]}"}; do
            token="$(printf '%s' "$token" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
            [ -n "$token" ] || continue
            case "$token" in
                world|spanish|brazil|arabic|football|foot) ;;
                *) warn "Ungültige m3u.codes-Liste ignoriert: '${token}'"; continue ;;
            esac
            if [ -n "${codes_seen[$token]+x}" ]; then continue; fi
            codes_seen[$token]=1
            m3u_download "m3u.codes ${token}" "${M3U_CODES_BASE}/${token}.m3u" "m3ucodes-${token}.m3u" 60 1
        done
    fi

    if [ -n "$CUSTOM_M3U_URLS" ]; then
        IFS='|' read -r -a custom_m3us <<< "$CUSTOM_M3U_URLS"
        idx=0
        for u in ${custom_m3us[@]+"${custom_m3us[@]}"}; do
            [ -n "$u" ] || continue
            idx=$((idx + 1))
            if ! [[ "$u" =~ ^https?://[^[:space:]|]+$ ]]; then
                warn "Eigene M3U-Quelle ${idx} ignoriert (ungültige URL)"
                continue
            fi
            m3u_download "custom ${idx}" "$u" "custom-m3u-${idx}.m3u" 90 0
        done
    fi

    if [ -n "$CUSTOM_EPG_URLS" ]; then
        IFS='|' read -r -a custom_epgs <<< "$CUSTOM_EPG_URLS"
        idx=0
        for u in ${custom_epgs[@]+"${custom_epgs[@]}"}; do
            [ -n "$u" ] || continue
            idx=$((idx + 1))
            if ! [[ "$u" =~ ^https?://[^[:space:]|]+$ ]]; then
                warn "Eigene EPG-Quelle ${idx} ignoriert (ungültige URL)"
                continue
            fi
            ext="$(epg_ext_from_url "$u")"
            dest="custom-epg-${idx}.${ext}"
            epg_download_url "custom ${idx}" "$u" "$dest" 120 0
        done
    fi

    cleanup_stale_managed
    write_manifest
    if (( ${#MANAGED_FILES[@]} > 0 )); then
        info "Vorgeladene Dateien: ${#MANAGED_FILES[@]} (Manifest: ${PRESEED_MANIFEST})"
    else
        info "Keine M3U-/EPG-Dateien vorgeladen – Quellen später im Dispatcharr-UI eintragen"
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
