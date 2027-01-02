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
| iptv-org-Länderlisten / Weltliste | ⚠️ Mix aus offiziellen/freien und inoffiziellen Streams – viele tot oder geo-blockiert. Nur legal/frei empfangbare Sender nutzen (siehe *Weltweite iptv-org-Listen*). |
| Free-TV/IPTV-Länderlisten | ✅ kuratierte Liste offiziell frei empfangbarer Sender – nativ per `--free-tv-countries de,au` (siehe *Free-TV/IPTV*). |
| m3u.codes-Listen | ✅ kleine kuratierte Nachrichten-/Sport-Listen – nativ per `--m3u-codes world,football` bzw. `all` (siehe *m3u.codes-Listen*). |
| Eigene M3U-Playlist / Xtream-Codes-Zugang | ✅ im Dispatcharr-UI oder per `--m3u-url` / `--epg-url` |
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
  --countries de,at,ch --recordings-path /srv/tvaufnahmen
```

Der Installer legt den LXC an (unprivileged, `nesting=1,keyctl=1`, `onboot=1`),
installiert Docker CE aus dem offiziellen Debian-Repo, schreibt
`/opt/tvrecorder/docker-compose.yml` + `.env`, lädt die gewählten M3U-/EPG-
Quellen vor (Standard: Deutschland), startet beide Container und prüft die
HTTP-Bereitschaft.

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
| `--countries <liste>` | `de` | iptv-org-Länder als ISO-3166-1-alpha-2-Codes, kommagetrennt (z. B. `de,at,ch,it,gb`) – `world` für die Weltliste (`index.country.m3u`) oder `none` zum Deaktivieren. EPG wird passend über epgshare01 vorgeladen, soweit bekannt. |
| `--free-tv-countries <liste>` | – | Kuratierte **Free-TV/IPTV**-Länder (ISO-2 wie `de,au` oder Slug wie `germany,australia`; `world` für die Weltliste) – z. B. `de,au`. Wird als `freetv-<cc>.m3u` gespeichert; EPG passend über epgshare01, soweit bekannt (z. B. `AU1` für Australien). |
| `--free-tv-world` | – | Lädt die **Free-TV/IPTV-Weltliste** (`playlist.m3u8`, ca. 2.200 Einträge) zusätzlich zu `--free-tv-countries` als `freetv-world.m3u` (kein automatisches EPG; Gruppen in Dispatcharr filtern). |
| `--m3u-url <url>` | – | Eigene M3U-Playlist zusätzlich vorladen; mehrfach angebbar. Wird als `custom-m3u-N.m3u` gespeichert. |
| `--epg-url <url>` | – | Eigene XMLTV-EPG-Quelle zusätzlich vorladen; mehrfach angebbar. Wird als `custom-epg-N.xml[.gz]` gespeichert. |
| `--m3u-codes <liste>` | – | m3u.codes-Listen nativ vorladen: `world`, `spanish`, `brazil`, `arabic`, `football`, `foot`, `all` (kommagetrennt) oder `none` zum Deaktivieren. Wird als `m3ucodes-<name>.m3u` gespeichert (kein automatisches EPG). |
| `--update` | – | Stack/Compose aktualisieren, Daten + Aufnahmen bleiben; gespeicherte Quellen aus `.env` werden übernommen, sofern nicht explizit überschrieben |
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
  Compose/.env neu; vorhandene Ports, Zeitzone und Quellen (`--countries`,
  `--free-tv-countries`, `--m3u-url`, `--epg-url`) aus `.env` bleiben erhalten,
  sofern nicht explizit überschrieben. `/opt/tvrecorder/data` und Aufnahmen
  bleiben unangetastet.
  Beispiele: `--update --countries de,at,ch` oder
  `--update --free-tv-countries de,au`.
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

Der Installer lädt die gewählten Quellen (Standard `--countries de`) in den
Dispatcharr-Datenbereich:

- `/data/m3us/` – z. B. `iptv-org-de.m3u` (Deutschland); bei
  `--countries de,at,ch` zusätzlich `iptv-org-at.m3u` und `iptv-org-ch.m3u`,
  bei `--countries world` die Weltliste `iptv-org-world.m3u`, eigene
  Playlists als `custom-m3u-N.m3u`
- `/data/epgs/` – passende epgshare01-Dateien wie `epg_ripper_DE1.xml.gz`
  (bzw. eigene EPG-Dateien als `custom-epg-N.xml[.gz]`)
- `/opt/tvrecorder/.preseed-manifest` – Liste der vom Installer verwalteten
  Dateien. Ändert sich die Auswahl bei `--update` (z. B. `--countries it`),
  werden nicht mehr gewählte, vom Installer vorgeladene Dateien entfernt;
  fremde Dateien, Datenbank und Aufnahmen bleiben unangetastet.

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

#### Weltweite iptv-org-Listen

[`iptv-org/iptv`](https://github.com/iptv-org/iptv) (CC0) hostet keine
Streams, sondern sammelt Links zu öffentlich erreichbaren Streams. Die
Playlists lassen sich nach Land, Sprache, Kategorie und Region nutzen:

- Länder: `https://iptv-org.github.io/iptv/countries/<iso2>.m3u` (z. B.
  `de`, `at`, `ch`, `it`, `gb`, `us`)
- Weltliste nach Land gruppiert: `https://iptv-org.github.io/iptv/index.country.m3u`
- Sprache/Kategorie: `index.language.m3u`, `index.category.m3u` bzw.
  `languages/<code>.m3u`, `categories/<name>.m3u`
- API-Metadaten (u. a. `referrer`, `user_agent`, Kategorien, Geo-/NSFW-Labels,
  Blocklist): [`iptv-org/api`](https://github.com/iptv-org/api)

Der Installer bildet das über `--countries` und eigene URLs ab:

```bash
# Installer-Aufruf (One-Liner von oben) jeweils mit:
#   DACH + Italien:  --countries de,at,ch,it
#   Weltliste:       --countries world
#   Nur eigene:      --countries none --m3u-url https://provider.example/list.m3u \
#                                     --epg-url https://provider.example/guide.xml.gz
```

**EPG:** iptv-org liefert nicht für jeden Sender einen Guide. Der Installer
lädt daher passende Länderdateien von [epgshare01](https://epgshare01.online/)
(`DE1`, `AT1`, `CH1`, `IT1`, `FR1`, `ES1`, `NL1`, `PL1`, `UK1` für `gb`, `US2`
für `us` u. a.); für Länder ohne bekannte Zuordnung gibt es eine Warnung –
dann hilft `--epg-url`. Alternativ lässt sich
[`iptv-org/epg`](https://github.com/iptv-org/epg) (Node.js/Docker) selbst
betreiben: erzeugt XMLTV aus vielen Quellen, deckt aber nicht jeden Sender ab.

**Empfehlung für den Alltag:**

- Lieber gezielt Länder/Gruppen wählen als die komplette Weltliste: `world`
  enthält sehr viele tote oder geo-blockierte Streams und belastet Dispatcharr
  (Import, EPG-Zuordnung, Senderliste) unnötig. In Dispatcharr dann nur
  benötigte Gruppen/Sender aktivieren; ein automatisches EPG wird für `world`
  bewusst nicht vorgeladen.
- Manche Streams benötigen einen bestimmten `User-Agent` oder `Referer` (in
  `streams.json` als `user_agent`/`referrer` hinterlegt). Dispatcharr erlaubt
  einen User-Agent pro M3U-Konto; wenn ein Sender trotz erreichbarer Quelle
  nicht startet, zuerst das prüfen.
- Streams können jederzeit verschwinden; nach einem Refresh im Dispatcharr
  kurz prüfen, ob die gewünschten Sender noch laufen.

**Rechtlicher Hinweis:** iptv-org verlinkt nur auf öffentlich zugängliche
Streams und hostet keine Inhalte – das macht die verlinkten Streams nicht
automatisch legal. In den Listen stehen auch inoffizielle Restreams von
Pay-TV-Sendern. Für Aufnahmen in Deutschland gilt: Privatkopien sind nur aus
legalen Quellen zulässig (§ 53 UrhG); Streams aus offensichtlich
rechtswidrigen Quellen dürfen weder angeschaut noch aufgenommen werden.
Weitergabe oder Veröffentlichung von Aufnahmen ist nicht erlaubt. Für RTL,
ProSieben, SAT.1 & Co. bleibt nur ein eigener legaler Provider; Waipu/Zattoo
sind DRM-geschützt und nicht nutzbar. (Keine Rechtsberatung.)

**Eigene URLs und Zugangsdaten:** `--m3u-url`/`--epg-url` werden in
`/opt/tvrecorder/.env` gespeichert (Rechte 600) und in der Installer-Ausgabe
nicht im Klartext ausgegeben, da Playlist-URLs Zugangsdaten enthalten können.
`.env`, Backups und Logs entsprechend schützen.

#### Free-TV/IPTV (kuratierte Länderlisten, nativ über `--free-tv-countries`)

[`Free-TV/IPTV`](https://github.com/Free-TV/IPTV) ist eine kuratierte
„Quality over Quantity“-Liste offiziell frei empfangbarer Sender (keine
Pay-TV-Sender, keine RTL/ProSieben/SAT.1). Neben der Weltliste gibt es
Länderlisten unter
`https://raw.githubusercontent.com/Free-TV/IPTV/master/playlists/playlist_<slug>.m3u8`
(z. B. `germany`, `australia`, `austria`, `switzerland`, `uk`, `usa`).

Der Installer unterstützt das nativ mit `--free-tv-countries`:

```bash
# Installer-Aufruf (One-Liner von oben) jeweils mit:
#   Free-TV Deutschland:        --countries none --free-tv-countries de
#   Deutschland + Australien:   --free-tv-countries de,au
#   Nur Australien:             --countries none --free-tv-countries au
#   Slugs statt ISO-Codes:      --free-tv-countries germany,australia
#   Free-TV-Weltliste:          --free-tv-countries world
#   Weltliste zusätzlich zu DE/AU: --free-tv-countries de,au --free-tv-world
```

- Dateien: `/data/m3us/freetv-<cc>.m3u` (z. B. `freetv-de.m3u`,
  `freetv-au.m3u`, `freetv-world.m3u`); EPG passend über epgshare01, soweit
  bekannt (für `au` z. B. `epg_ripper_AU1.xml.gz`), sonst Warnung + `--epg-url`.
- Die Free-TV-Deutschlandliste hat **35 Sender** (Das Erste, ZDF, 3sat, ARTE,
  KiKA, ONE, Phoenix, tagesschau24, ZDFinfo/neo, ARD-Regionalsender, Deluxe
  Music, Euronews, Welt) – deutlich sauberer als die große iptv-org-DE-Liste.
  Standardmäßig lädt `--countries de` weiterhin iptv-org DE; wer nur die
  kuratierte DE-Liste will, setzt `--countries none --free-tv-countries de`.
- Australien: 26 Sender (10, ABC, SBS, Seven, Nine, 10 Peach/Bold/Shake,
  ABC Kids/Me/News, SBS Viceland/World Movies/Food, NITV, 7two/7mate/7flix,
  Racing.com, 9Gem/9Go!/9Life/9Rush, C31 Melbourne). Manche Streams sind
  geo-blockiert (`Ⓖ` in der Liste) – aus Deutschland können einzelne Sender
  trotzdem laufen, ggf. ist ein VPN/Proxy mit AU-Ausgang nötig.
- Symbole in den Listennamen: `Ⓖ` = GeoIP-Blocking, `Ⓢ` = SD, `Ⓨ` =
  YouTube-Live (kann in Dispatcharr ggf. Probleme machen).
- Für Dauerbetrieb im Dispatcharr-UI den jeweiligen Free-TV-URL als
  Remote-M3U-Konto mit Refresh-Intervall anlegen; die vorgeladene Datei ist
  ein Snapshot und wird nur bei `--update` erneuert.
- `--free-tv-world` lädt die komplette Free-TV-Weltliste **zusätzlich** zu den
  gewählten Länderlisten (Datei `freetv-world.m3u`); ohne
  `--free-tv-countries` entspricht das `--free-tv-countries world`. Die
  Weltliste enthält alle Länder als Gruppen (`Germany`, `Australia`, `UK`, …),
  aber kein automatisches EPG und viele geo-blockierte/tote Streams.

#### m3u.codes-Listen (nativ über `--m3u-codes`)

[m3u.codes](https://m3u.codes/guides/free-public-iptv-playlist/) pflegt zusätzlich
kleine, getestete Listen (Nachrichten/Sport, ca. 11–36 Sender je Liste) unter
`https://m3u.codes/playlists/<name>.m3u`:
`world` (31), `spanish` (36), `brazil` (32), `arabic` (30), `football` (11),
`foot` (12). Der Installer lädt sie nativ als `/data/m3us/m3ucodes-<name>.m3u`:

```bash
# Installer-Aufruf (One-Liner von oben) jeweils mit:
#   Einzelne Listen:  --m3u-codes world,football
#   Alle sechs:       --m3u-codes all
#   Deaktivieren:     --m3u-codes none
```

Sie ergänzen die großen Listen um internationale Nachrichten-/Sportkanäle,
haben aber **kein automatisches EPG**; die Sender erscheinen im Dispatcharr
als eigene M3U-Konten und werden im Auto-Import automatisch erkannt.

#### Waipu-/Zattoo-Nähe, VPN und Grenzen

- **Was der Stack leistet:** Live-TV im Browser (Dispatcharr-Player),
  TV-Guide/EPG, Einzel-/Serienaufnahmen, Comskip, eigene Senderlisten,
  Multiuser, Jellyfin als Player/Aufnahmebibliothek und M3U/XC/HDHR-Ausgabe
  für weitere Clients – damit kommt er funktional nah an Waipu/Zattoo heran.
- **Was fehlt:** Die lizenzierten deutschen Privatsender (RTL, ProSieben,
  SAT.1, VOX, Kabel Eins …) sind über Waipu/Zattoo DRM-geschützt und nicht in
  Open-Source-Recordern nutzbar; Cloud-DVR/Catch-up gibt es nur, wenn der
  Provider ein Archiv mitbringt. iptv-org führt teils inoffizielle Restreams
  solcher Sender (unzuverlässig und rechtlich heikel), Free-TV/IPTV bewusst
  nur offiziell frei empfangbare Sender. Für legale Privatsender: DVB-T2-Tuner
  (free-to-air) oder ein lizenzierter IPTV-Provider mit M3U/Xtream-Zugang.
- **VPN:** Für deutsche Sender aus Deutschland ist **kein VPN nötig** (viele
  Streams sind ohnehin auf DE geo-blockiert). Für ausländische Free-TV-Listen
  (z. B. Australien, USA) können Geo-Blocks einzelne Sender blockieren – ein
  VPN mit passendem Ausgangsland kann helfen, ist aber nicht garantiert und
  kann gegen Nutzungsbedingungen verstoßen. Bei DRM-geschützten Waipu/Zattoo-
  Streams oder fehlenden Lizenzen hilft ein VPN **nicht**; es macht
  inoffizielle Restreams auch nicht legal.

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

## Produktiv einrichten

Die Schritte oben bringen den Stack zum Laufen. Für den dauerhaften Betrieb
gilt zusätzlich die folgende Checkliste – am besten schon bei der Installation
mitdenken.

### 1. Netz, Speicher und Ressourcen

- **Feste IP-Adresse:** über `--ip 10.120.1.50/24` installieren oder im Router
  eine DHCP-Reservierung für die CT-MAC setzen. Jellyfin-Clients und
  Player-URLs bleiben dann stabil; nach einem IP-Wechsel die URLs in den
  Clients aktualisieren. Die IP steht auch im Installer-Abschluss und in
  `--status`.
- **Aufnahmen auf eigenen Speicher:** Das Rootfs (20 GB) reicht nur für Apps
  und Datenbank. Für Aufnahmen `--recordings-path /srv/tvaufnahmen` (oder einen
  großen Storage-Mount des Hosts) setzen. Der Installer legt den Ordner an,
  setzt die Rechte für den unprivileged LXC (uid 100000) und mountet ihn nach
  `/opt/tvrecorder/recordings`; der Host-Pfad bleibt beim Uninstall erhalten.
  Faustregel: **1 h HD-Aufnahme ≈ 1,5–4 GB** – für 100 h also 200–400 GB
  einplanen. Der Pfad darf nicht auf einem fast vollen Host-Rootfs liegen.
- **Zeit & Zeitzone:** Der Proxmox-Host muss per NTP synchron sein (Timer und
  EPG hängen an der Uhrzeit); Zeitzone setzt der Installer auf
  `Europe/Berlin` (`--tz` änderbar).
- **Ressourcen:** Default 4 Cores / 4096 MB RAM reichen für den Start und
  einzelne Aufnahmen. Für parallele Aufnahmen, Transcoding und Comskip mehr
  einplanen, z. B. vor dem Start `--memory 6144 --cores 4` oder später
  `pct set <CT-ID> --memory 6144` (Änderung wirkt nach Neustart des CT).
- **Statische Quellen statt Zufalls-Playlist:** Für den Dauerbetrieb eine
  eigene, legale M3U-/Xtream-Playlist (Provider) eintragen oder die
  iptv-org-Liste nur mit den wirklich benötigten Gruppen betreiben – das
  reduziert Last und macht EPG-Zuordnung und Senderliste stabiler.

### 2. Dispatcharr produktiv konfigurieren

1. **Benutzer & Rechte:** Admin-Konto anlegen und pro Person eigene Konten
   verwenden. DVR-Rechte je Benutzer auf *None / View / Manage* setzen;
   Admin nur für die Verwaltung. Keine gemeinsamen Passwörter.
2. **Quellen & Aktualisierung:** M3U-/Xtream-Accounts und EPG-Quellen im
   **M3U & EPG Manager** anlegen. Beim M3U-Account einen Refresh-Zeitplan
   (Intervall oder Cron, z. B. täglich) setzen, für EPG-Quellen einen
   regelmäßigen Refresh (z. B. alle 12 h) und – bei mehreren Quellen – eine
   Priorität. Nach Änderungen an der Playlist **Save and Refresh** ausführen.
3. **Sender & EPG:** Nur benötigte Gruppen aktivieren (Performance). Unter
   **Channels** Sender synchronisieren, sortieren/nummerieren und das
   EPG-Mapping prüfen; fehlende Zuordnungen manuell setzen. Im **TV Guide**
   die Abdeckung mehrerer Tage kontrollieren.
4. **DVR-Einstellungen (System → DVR):**
   - Start früher (z. B. 1–2 min) und Ende später (z. B. 3–5 min),
   - Output-Profil: leer lassen = Pass-through (spart CPU, beste Qualität),
   - **Comskip** nur aktivieren, wenn CPU-Reserve vorhanden ist,
   - Pfad-Template z. B.
     `{show}/Staffel {season}/{show} - S{season}E{episode} - {sub_title}`.
5. **Testaufnahme:** Im TV Guide eine 2–3-minütige Sendung eines
   ÖR-Senders als **One-time** planen, im DVR-Bereich ansehen bzw. die Datei
   im Aufnahmeordner prüfen; danach eine Serienregel anlegen und kontrollieren,
   ob Folgeaufnahmen erscheinen. Laufende Aufnahmen lassen sich bereits im
   DVR-Bereich abspielen.
6. **Netzwerkzugriff (System → Network Access):** M3U-/EPG-/HDHR-/Stream-/
   XC-Endpunkte und UI auf LAN/VPN-CIDRs beschränken (z. B.
   `10.120.1.0/24`); `0.0.0.0/0` vermeiden. Für Clients ggf. einen Benutzer
   mit **XC-Passwort** oder **API-Key** anlegen statt Admin-Zugangsdaten zu
   verteilen.
7. **Backup in Dispatcharr:** System → **Backup & Restore**: eigenes Backup
   mit Cron (z. B. `0 3 * * *`) und Retention > 0 einrichten; die Backups
   zusätzlich außerhalb des Containers sichern. **Catch-up** nur einschalten,
   wenn der Provider ein Archiv mitbringt.

### 3. Jellyfin produktiv konfigurieren

1. Setup-Assistent abschließen, eigenes Admin-Konto und pro Person eigene
   Benutzer anlegen. **Fernzugriff** deaktivieren, wenn nur LAN/VPN genutzt
   wird; kein UPnP/Port-Forwarding.
2. Bibliothek **Aufnahmen** auf `/media/recordings` einrichten,
   Metadaten-Sprache Deutsch wählen und die **Echtzeitüberwachung** der
   Bibliothek aktivieren, damit neue Aufnahmen automatisch auftauchen. Wenn
   eine Datei fehlt: Bibliothek manuell scannen.
3. Optional **Live-TV**: M3U-Tuner + XMLTV-Guide-URL von der
   Dispatcharr-Channels-Seite eintragen (Stream-Limit `0`, Dispatcharr regelt
   die Limits) bzw. den HDHR-Tuner nutzen; Sender zuordnen und EPG-Refresh
   planen.
4. **Hardware-Transcoding (optional):** Ohne GPU läuft Transcoding per CPU –
   für einen reinen Aufnahme-/Abspielbetrieb meist ausreichend. Wer Intel
   QSV/VAAPI nutzen will:
   - im LXC auf dem Host `/dev/dri` durchreichen (in `/etc/pve/lxc/<ID>.conf`
     `lxc.cgroup2.devices.allow: c 226:* rwm` und
     `lxc.mount.entry: /dev/dri dev/dri none bind,optional,create=dir`,
     danach CT neu starten),
   - in `/opt/tvrecorder/docker-compose.yml` bei `dispatcharr`/`jellyfin`
     `devices: ["/dev/dri:/dev/dri"]` ergänzen und den Stack neu starten.
     **Achtung:** `--update` schreibt die Compose-Datei neu – die Ergänzung
     muss danach erneut eingetragen werden.
   - Die Warnung „No GPU acceleration devices detected“ in den
     Dispatcharr-Logs ist ohne diese Einrichtung normal und harmlos.
5. **Clients:** Fire TV, Android-TV, Smart-TV-Apps oder Web-Browser auf die
   feste CT-IP zeigen lassen; für HTTPS von außen einen Reverse Proxy
   (Caddy/nginx/Nginx Proxy Manager) mit TLS davorsetzen.

### 4. Sicherheit & Fernzugriff

- **Keine Ports direkt ins Internet** weiterleiten (weder 9191 noch 8096).
  Zugriff über LAN, WireGuard/Tailscale oder einen Reverse Proxy mit HTTPS
  und Authentifizierung.
- **Dispatcharr Network Access** und **Jellyfin-Fernzugriff** restriktiv
  halten; bei Betrieb hinter einem Reverse Proxy `DISPATCHARR_TRUSTED_PROXIES`
  nur setzen, wenn Proxy-Header-Authentifizierung verwendet wird.
- Bei geändertem Dispatcharr-Port den Installer mit `--update --port <n>`
  laufen lassen, damit `.env`, `DISPATCHARR_PORT` und URL-Erzeugung konsistent
  bleiben.
- Optional die Proxmox-Firewall für den CT aktivieren und nur 9191/8096 aus
  dem LAN erlauben.

### 5. Updates, Backup & Monitoring

- **Update:** regelmäßig auf dem Host
  `bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/TV-RecorderServer/main/install/tvrecorder.sh)" -- --update`
  ausführen – zieht neue Images, schreibt Compose/.env neu, startet bei
  Bedarf um; `/opt/tvrecorder/data` und Aufnahmen bleiben erhalten. Vorher
  Proxmox-Backup/Snapshot anlegen, danach `--status` und eine Test-Wiedergabe
  prüfen.
- **Backup:** Proxmox-Backup des LXC (enthält `/opt/tvrecorder/data` und
  Rootfs-Aufnahmen) plus separate Sicherung des Aufnahme-Pfads; zusätzlich
  Dispatcharr-Backup (System) und die Jellyfin-Konfiguration unter
  `/opt/tvrecorder/data/jellyfin` sichern. Restore einmal testen.
- **Monitoring:** `--status` liefert Container-, IP- und HTTP-Status;
  bei Problemen `pct exec <CT-ID> -- docker compose -f /opt/tvrecorder/docker-compose.yml logs --tail 80 <service>`.
  Speicherplatz des Aufnahme-Pfads überwachen (voll = fehlgeschlagene
  Aufnahmen), EPG-/M3U-Refresh im Blick behalten. Dispatcharr hat (Stand Doku)
  keine automatische Aufbewahrungsfrist – alte Aufnahmen selbst löschen oder
  archivieren.
- **Autostart:** `onboot=1`, `restart: unless-stopped` und die
  systemd-Unit `tvrecorder-stack.service` sind ab Werk aktiv. Nach einem
  Reboot des Hosts/CT dauert es ca. 1–3 Minuten, bis Dispatcharr wieder
  antwortet (`--status`).

### 6. Go-Live-Checkliste

- [ ] Feste IP / DHCP-Reservierung gesetzt
- [ ] Aufnahme-Storage (`--recordings-path`) mit ausreichend Platz, Backup davon
- [ ] Admin- und Benutzerkonten mit starken Passwörtern
- [ ] M3U/Xtream + EPG eingebunden, Refresh-Zeitpläne gesetzt
- [ ] EPG im TV-Guide geprüft, Senderzuordnung korrigiert
- [ ] DVR: Vor-/Nachlauf, Output-Profil, Comskip, Pfad-Template konfiguriert
- [ ] Testaufnahme erstellt und in Jellyfin/DVR abgespielt
- [ ] Jellyfin-Bibliothek `/media/recordings` + Echtzeitüberwachung aktiv
- [ ] Network Access eingeschränkt, Jellyfin-Fernzugriff aus
- [ ] Backup-Plan eingerichtet und Restore getestet
- [ ] `--status` grün, Reboot-Test erfolgreich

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
  `tvg-id`s nutzen oder eine passende `--epg-url` vorladen.
- **Weltliste zu groß / Quellen prüfen:** besser gezielte `--countries`
  nutzen; vorgeladene Dateien stehen in `/opt/tvrecorder/.preseed-manifest`,
  konfigurierte Quellen in `/opt/tvrecorder/.env`. Ein Quellenwechsel geht
  mit `--update --countries …` (alte verwaltete Dateien werden aufgeräumt).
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
einen Mock-Root aus und prüft CT-Erstellung, Compose/.env, M3U/EPG-Vorladen
(Standard DE, iptv-org-Länder, Weltliste, `none`, Free-TV/IPTV-Länder inkl.
ISO-/Slug-Auflösung und Dedupe, `--free-tv-world`, m3u.codes-Listen inkl.
`all`/`none`, eigene URLs, EPG-Mapping, Manifest-Cleanup), Pull/Up,
Health-Warte, `--recordings-path`, Update/Status/Uninstall und Fehlerpfade.
Voraussetzung: `bash`, `unshare`, `python3` mit PyYAML.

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
