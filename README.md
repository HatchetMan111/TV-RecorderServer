# 📺 TVRecorder-Proxmox

**Repository:** [github.com/HatchetMan111/TV-RecorderServer](https://github.com/HatchetMan111/TV-RecorderServer)

Selbst gehosteter TV-Recorder als **Proxmox-LXC**: ein One-Click-Installer für
**[Dispatcharr](https://github.com/Dispatcharr/Dispatcharr)** (Live-TV/IPTV-Proxy,
EPG, DVR mit Timern, Serienregeln, Comskip und Catch-up) zusammen mit
**[Jellyfin](https://jellyfin.org/)** als Player und Aufnahmen-Bibliothek.

Damit deckt der Stack die Kernfunktionen eines Audials-TV-Recorders ab – auf
eigenem Server, ohne Windows und ohne Cloud-Zwang:

- Live-TV über IPTV-Streams (öffentlich-rechtliche Sender, freie FAST-Sender,
  eigene M3U-/Xtream-Playlists)
- Elektronischer Programmführer (XMLTV) mit Senderzuordnung
- Aufnahmen als Einzel-, Wiederholungs- und Serien-Timer, auch laufende
  Aufnahmen ansehen, optional Comskip
- Jellyfin als Web-Player + Bibliothek für die Aufnahmen
- Mediatheken: dafür gibt es den separat installierbaren
  [MediathekLoader](https://github.com/HatchetMan111/MediathekLoader)

## ⚠️ Quellen & Grenzen

| Quelle | Status |
|---|---|
| Öffentlich-rechtliche Sender (ARD, ZDF, Arte, 3sat, KiKA, phoenix, ONE, tagesschau24, Regionale) | ✅ offizielle Live-Streams |
| Freie FAST-Sender (Pluto TV, Samsung TV Plus, Rakuten, Plex Free …) | ✅ über öffentliche M3U-Listen |
| Eigene M3U-Playlist / Xtream-Codes-Zugang | ✅ im Dispatcharr-UI eintragbar |
| RTL, ProSieben, SAT.1, Kabel Eins … | ⚠️ nur über einen eigenen **legalen** Provider (M3U/Xtream). Waipu.tv/Zattoo/Magenta-Streams sind DRM-geschützt und in Open-Source-Recordern nicht nutzbar. |
| Netflix, Amazon Prime & Co. | ❌ DRM-geschützt, nicht Teil dieser Lösung |

Die Web-UIs haben **kein TLS** und sollten nicht direkt aus dem Internet
erreichbar sein (LAN/VPN oder Reverse Proxy mit HTTPS davor).

## Voraussetzungen

- Proxmox VE Host (root-Zugang), `pct`, `pveam`, `pvesm`, `pvesh`
- Debian-13-Template wird bei Bedarf automatisch nach `local` geladen
- Standard-Ressourcen: **4 Cores, 4096 MB RAM, 1024 MB Swap, 20 GB Disk**
- Ausgehendes HTTP/HTTPS im Container (GitHub, ghcr.io, Docker Hub,
  iptv-org, epgshare01)
- Ports im LAN: **9191** (Dispatcharr), **8096** (Jellyfin)
- Für echte Aufnahmen: ausreichend Speicher – siehe `--recordings-path`

## Installation (One-Liner auf dem Proxmox-Host)

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TV-RecorderServer/main/install/tvrecorder.sh)"
```

Mit Optionen (direkt hinter dem schließenden Anführungszeichen):

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TV-RecorderServer/main/install/tvrecorder.sh)" -- \
  --id 250 --hostname tvrecorder --cores 4 --memory 4096 --rootfs 24 \
  --recordings-path /srv/tvaufnahmen
```

Der Installer legt den LXC an (unprivileged, `nesting=1,keyctl=1`, `onboot=1`),
installiert Docker CE aus dem offiziellen Debian-Repo, schreibt
`/opt/tvrecorder/docker-compose.yml` + `.env`, lädt eine Standard-M3U und den
EPG vor, startet beide Container und prüft die HTTP-Bereitschaft.

### Optionen

| Option | Standard | Beschreibung |
|---|---|---|
| `--id <ctid>` | nächste freie | Container-ID |
| `--hostname <name>` | `tvrecorder` | Hostname des LXC |
| `--storage <name>` | automatisch (lvmthin bevorzugt) | Storage für das Rootfs |
| `--cores <n>` | `4` | CPU-Kerne |
| `--memory <mb>` | `4096` | RAM in MB (mind. 2048) |
| `--swap <mb>` | `1024` | Swap in MB |
| `--rootfs <gb>` | `20` | Rootfs-Größe in GB (mind. 12) |
| `--bridge <name>` | `vmbr0` | Netzwerk-Bridge |
| `--ip <ip/cidr\|dhcp>` | `dhcp` | Statische IP statt DHCP |
| `--port <n>` | `9191` | Dispatcharr-Port (Host + Container) |
| `--jellyfin-port <n>` | `8096` | Jellyfin-Port |
| `--recordings-path <p>` | – | Host-Pfad für Aufnahmen, wird nach `/opt/tvrecorder/recordings` gemountet (nur bei Neuinstallation; bleibt beim Uninstall erhalten) |
| `--tz <zone>` | `Europe/Berlin` | Zeitzone |
| `--update` | – | Stack/Compose aktualisieren, Daten + Aufnahmen bleiben |
| `--status` | – | Container-, Dienst- und URL-Status |
| `--uninstall` | – | Container entfernen (fragt nach; `--yes` ohne Frage) |
| `--debug` | – | `bash -x`-Trace |

### Update / Status / Deinstallieren

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TV-RecorderServer/main/install/tvrecorder.sh)" -- --update
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TV-RecorderServer/main/install/tvrecorder.sh)" -- --status
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TV-RecorderServer/main/install/tvrecorder.sh)" -- --uninstall
```

- `--update` lädt die neuesten Images (`docker compose pull`) und schreibt
  Compose/.env neu; vorhandene Ports/Zeitzone aus `.env` bleiben erhalten,
  sofern nicht explizit überschrieben. `/opt/tvrecorder/data` und Aufnahmen
  bleiben unangetastet.
- `--uninstall --yes` löscht den LXC (`pct destroy --purge`). Ein externer
  `--recordings-path` auf dem Host bleibt bestehen.

## Einrichtung nach der Installation

Die Zusammenfassung des Installers nennt beide URLs:

```
Dispatcharr: http://<CT-IP>:9191
Jellyfin:    http://<CT-IP>:8096
```

### 1. Dispatcharr: Konto anlegen

`http://<CT-IP>:9191` öffnen und das Admin-Konto erstellen (Benutzername +
Passwort; E-Mail ist optional). Die Ersteinrichtung ist nur aus privaten
Netzwerken erlaubt – der Zugriff aus dem LAN funktioniert normal.

### 2. M3U + EPG einbinden

Der Installer legt zwei Dateien im Dispatcharr-Datenbereich ab:

- `/data/m3us/iptv-org-de.m3u` (iptv-org Deutschland-Playlist)
- `/data/epgs/epg_ripper_DE1.xml.gz` (epgshare01 XMLTV Deutschland)

Falls der lokale DNS `epgshare01.online` blockiert (z. B. FilterDNS liefert
`0.0.0.0`), versucht der Installer automatisch einen zweiten Download über
Cloudflare-DoH (`--doh-url`). Schlägt auch das fehl, läuft das Setup mit einer
Warnung weiter – die EPG-URL kann dann jederzeit manuell im UI eingetragen
werden.

Zwei Wege:

**A) Auto-Import (empfohlen)**

1. Dispatcharr → **System** → **Auto Import Mapped Files** aktivieren.
2. Unter **M3U & EPG Manager** erscheinen die Dateien als Quellen; Gruppen
   auswählen und **Save and Refresh**.
3. EPG-Refresh abwarten (große Listen brauchen etwas).

**B) Manuell per URL**

1. **M3U & EPG Manager** → **M3U Accounts → Add** → *Standard M3U*:
   `https://iptv-org.github.io/iptv/countries/de.m3u`
   (bzw. eigene Playlist / Xtream-Codes-Zugang).
2. **EPGs → Add EPG** → *XMLTV*:
   `https://epgshare01.online/epgshare01/epg_ripper_DE1.xml.gz`
3. Beim M3U-Account unter **Groups** die gewünschten Sender-Gruppen
   aktivieren → **Save and Refresh**.

### 3. Sender & TV-Guide

- **Channels**: aus den importierten Streams Sender anlegen bzw. Gruppen
  synchronisieren; EPG wird standardmäßig per `tvg-id` automatisch zugeordnet
  (bei Abweichungen EPG-Quelle pro Sender fest setzen).
- **TV Guide**: Programm prüfen – hier entstehen auch die Aufnahmen.

### 4. Aufnahmen / Timer

- Im **TV Guide** eine Sendung öffnen → **New Recording**:
  - **One-time**: einmalige Aufnahme
  - **Recurring**: wöchentlich/wiederkehrend (Tage, Zeit, Start-/Enddatum)
  - Serienregeln: alle Folgen einer Serie aufnehmen
- **System → DVR**: Start früher / Ende später (Minuten), **Comskip**
  aktivieren, Ausgabeprofil, Pfad-Templates (`{show}`, `{season}`,
  `{episode}`, `{sub_title}`, `{channel}`, `{start}`, `{end}` …).
- Aufnahmen landen in `/data/recordings` (Host:
  `/opt/tvrecorder/recordings` bzw. `--recordings-path`). Laufende Aufnahmen
  können im DVR-Bereich bereits angesehen werden.

### 5. Jellyfin (Player + Bibliothek)

1. `http://<CT-IP>:8096` öffnen → Setup-Assistent (Admin-Konto, Sprache).
2. Bibliothek **Aufnahmen** anlegen, Typ *Filme/Serien* oder *Gemischte
   Inhalte*, Ordner: `/media/recordings` (im Container read-only gemountet).
3. Optional **Live-TV** in Jellyfin:
   - Auf der Dispatcharr-**Channels**-Seite die **M3U-URL** und **XMLTV-URL**
     kopieren (bzw. den **HDHR**-Button).
   - Jellyfin → *Live-TV* → Tuner hinzufügen → **M3U Tuner** mit der
     M3U-URL (gleichzeitige Streams: `0`, Dispatcharr regelt die Limits) +
     **XMLTV** als Guide-Quelle mit der XMLTV-URL.
   - Alternativ HDHomeRun-Tuner mit der HDHR-URL.

## Datenpfade & Backup

| Im Container | Auf dem Host (Standard) | Inhalt |
|---|---|---|
| `/data` (Dispatcharr) | `/opt/tvrecorder/data/dispatcharr` | DB, Einstellungen, User, `/data/m3us`, `/data/epgs` |
| `/data/recordings` | `/opt/tvrecorder/recordings` bzw. `--recordings-path` | Aufnahmen |
| `/config`, `/cache` (Jellyfin) | `/opt/tvrecorder/data/jellyfin/{config,cache}` | Jellyfin-Konfiguration + Cache |
| – | `/opt/tvrecorder/docker-compose.yml`, `.env` | Stack-Definition + Ports/TZ |

**Backup:** `/opt/tvrecorder/data` und den Aufnahme-Pfad sichern (bzw.
Proxmox-Backup des LXC; bei externem Aufnahme-Pfad diesen separat sichern).
Dispatcharr bietet zusätzlich unter *System* eigene Backups an.

**Speicher:** Standardmäßig liegen die Aufnahmen auf dem Rootfs des LXC
(20 GB). Für mehr Platz `--recordings-path /srv/tvaufnahmen` (oder einen
Mountpoint des Hosts) setzen – der Installer legt den Ordner an, setzt die
Rechte für den unprivileged LXC (uid 100000) und mountet ihn per `pct set -mp0`.

## Logs & Diagnose

```bash
pct exec <CT-ID> -- docker compose -f /opt/tvrecorder/docker-compose.yml ps
pct exec <CT-ID> -- docker compose -f /opt/tvrecorder/docker-compose.yml logs -f
pct exec <CT-ID> -- tail -n 50 /var/log/tvrecorder-setup.log
pct exec <CT-ID> -- systemctl status docker tvrecorder-stack
```

Häufige Probleme:

- **Ersteinrichtung gesperrt / Login-Probleme:** im Container
  `docker exec -it dispatcharr python manage.py reset_network_access`
  (aus dem Dispatcharr-Docs Troubleshooting; danach Container neu starten).
- **Jellyfin/ Dispatcharr antwortet nicht:** `docker compose ps -a` und
  `logs --tail 80 <service>`; Erststart dauert je nach Maschine 1–3 Minuten.
- **Zu wenig RAM / Pull bricht ab:** `--update` mit höherem `--memory`
  (Container-RAM in Proxmox anpassen, z. B. `pct set <ID> --memory 6144`).
- **Kein EPG für einen Sender:** im Dispatcharr-Channels-Screen EPG-Quelle
  manuell zuordnen; bei iptv-org-Playlists ggf. eigene M3U mit passenden
  `tvg-id`s nutzen.
- **Privatsender fehlen:** erwartet – siehe *Quellen & Grenzen*; nur eine
  eigene legale Provider-Playlist (M3U/Xtream) eintragen.

## Entwicklung & Tests

```bash
bash -n install/tvrecorder.sh install/tvrecorder-inner.sh harness/run.sh
shellcheck install/tvrecorder.sh install/tvrecorder-inner.sh harness/run.sh
bash harness/run.sh
```

Der Mock-Harness (`harness/run.sh`) startet den Installer in einer gemockten
Proxmox-Umgebung (`unshare -rm`, Fake-`pct`/`pveam`/`pvesm`/`pvesh`/`wget`/
`curl`/`apt-get`/`docker`/`systemctl`), führt das echte Inner-Skript gegen
einen Mock-Root aus und prüft CT-Erstellung, Compose/.env, M3U/EPG-Vorladen,
Pull/Up, Health-Warte, `--recordings-path`, Update/Status/Uninstall und
Fehlerpfade. Voraussetzung: `bash`, `unshare`, `python3` mit PyYAML.

Projektstruktur:

```
TV-RecorderServer/
├── install/tvrecorder.sh        # Host-Installer (One-Liner, CLI)
├── install/tvrecorder-inner.sh  # Setup im LXC (Docker, Compose, Health)
├── deploy/docker-compose.yml    # Dispatcharr (AIO) + Jellyfin
├── harness/run.sh               # Mock-Proxmox-Harness
├── README.md
└── LICENSE
```

## Verwandte Projekte

- [MediathekLoader](https://github.com/HatchetMan111/MediathekLoader) –
  Mediathek-Suche/-Download (ARD, ZDF, Arte …) mit Jellyfin-Layout; kann
  parallel als eigener LXC laufen und seine Bibliothek ebenfalls in Jellyfin
  einbinden.

## Lizenz

MIT – siehe [LICENSE](LICENSE). Dispatcharr (AGPL-3.0) und Jellyfin (GPL-2.0)
werden als Container-Images ausgeführt und nicht in dieses Repository
eingebettet.
