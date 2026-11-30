# Lokaler Weg (Mac via SSH-Tunnel)

OpenCode läuft auf deinem Mac als **ein** Server: dem gemeinsamen Hintergrund-Dienst
(`opencode service`, an dem die TUI als `opencode serve --service` hängt). Der Tunnel
zeigt auf dessen Port — `opencode service status` ist die Quelle, am 2026-11-11 war das
`49374`. Der VPS stellt nur Login + Reverse-Proxy. Domain: `CODE_DOMAIN` aus `.env`.

Ein Server heisst: ein Live-Stream, ein prozessgebundener `running`-Status für TUI und
Web, eine Schreibquelle auf die SQLite-DB. Einen eigenen `opencode serve` von `run.sh`
gibt es nicht mehr (Issue #3): er las dieselbe DB, aber `/api/session/active` ist
prozessgebunden — die Web-UI sah eine laufende TUI-Sitzung deshalb nur bis zur letzten
gespeicherten Nachricht.

```
Browser -> CODE_DOMAIN (zentrales Caddy)
  /login.html, /api/* -> statisch / Sidecar code-auth:8081
  / (Rest) -> forward_auth code-auth:8081 (/check) -> 172.18.0.1:18731 (Tunnel -> Mac 127.0.0.1:49374)
  401 -> 302 /login.html (nie Browser-Popup)
```

## Dateien

| Datei | Zweck |
|---|---|
| `start-tunnel.command` | Doppelklick-Start am Mac → ruft `bootstrap.sh` auf, Fenster kann zu |
| `stop-tunnel.command` | Doppelklick-Stop: `launchctl disable` + `bootout` + Aufräumen, idempotent |
| `bootstrap.sh` | einmalig/bei jedem Start: autossh, SSH-Key, LaunchAgent, Sync |
| `run.sh` | Dienst sicherstellen + rsync-Sync + Tunnel (`--sync-only` / `--tunnel-only`) |
| `service-port.sh` | die eine Ableitung des Dienst-Ports (`opencode service status`, Fallback `LOCAL_PORT`) — gesourct von `run.sh`, `stop-tunnel.command`, `diagnose.sh`, `bootstrap.sh` |
| `diagnose.sh` | Checks lokal + VPS (`--quick` nur lokal) |
| `sync.sh` | Login-Seite (`apps/web/dist`) per rsync/ssh auf VPS (`--dry-run` first) |
| `scripts/com.code-tunnel.plist` | LaunchAgent-**Vorlage** (Pfade rendert `bootstrap.sh`) |
| `apps/web/dist/` | Login- + Offline-Seite |
| `docker-compose.yml` | Compose fuer Stack `opencode-tunnel` (Single File, ext. `webnet`) |
| `deploy.sh` | Push nach `/opt/stacks/opencode-tunnel/compose.yaml` (`--dry-run`: Host-Prüfung + rsync-Simulation, kein Compose-Start) |
| `Caddyfile.fragment` | Vorlage für globale Caddyfile (Platzhalter!) |

## Deploy des `code-auth`-Stacks

Der Stack heisst exakt `opencode-tunnel`; `local/deploy.sh` pinnt diesen
Compose-Projektnamen mit `-p`. Das Zielverzeichnis muss dazu passen. Er liegt
auf `root@reisinger.pictures` unter
`/opt/stacks/opencode-tunnel/{compose.yaml,.env}`. `local/deploy.sh` synct nur
`docker-compose.yml` auf einen zufaelligen Kandidatenpfad im Stack-Verzeichnis,
validiert ihn dort mit Projektverzeichnis und Host-`.env` per
`docker compose config -q`, ersetzt erst danach `compose.yaml` atomar und ruft
`docker compose up -d --wait` auf. Schlaegt `up` fehl, wird die vorherige
`compose.yaml` aus einem Recovery-Backup wiederhergestellt; scheitert auch die
Wiederherstellung, bleibt das Backup liegen. `--dry-run` prueft die Host-Dateien
read-only, simuliert den Compose-rsync und startet Compose nicht.

Die Stack-`.env` liegt als Laufzeitdatei in
`/opt/stacks/opencode-tunnel/.env` (`root:root 0600`); eine Sicherungskopie
liegt im pCloud-Backup. Sie enthaelt die bisherigen Portainer-Stack-Env-Werte
und wird vom Deploy weder erzeugt, uebertragen noch ueberschrieben. Schluessel
(nur Namen):
`AUTH_USER`, `AUTH_HASH`, `AUTH_SECRET`, `SESSION_TTL`, `AUTH_IP`.

Verzeichnis und Script-Projektname duerfen nicht umbenannt oder auseinander
gezogen werden. Hintergrund und Migrationsstand:
[`strato-vps#1`](https://github.com/reisi007/strato-vps/issues/1).

## Ablauf

```bash
./start-tunnel.command   # = Doppelklick: Setup + Tunnel, Fenster danach schließen
./stop-tunnel.command    # = Doppelklick: Tunnel aus (idempotent, Exit 0)
./run.sh                 # direkt im Vordergrund (Debug, Fenster offen lassen)
./diagnose.sh            # --quick nur lokal
./deploy.sh --dry-run    # Host-Prüfung + rsync-Simulation, kein Compose-Start
./deploy.sh              # compose.yaml pushen, Stack aktualisieren
```

### Autostart & Watchdog (der Grund, warum der Tunnel früher "weg" war)

`start-tunnel.command` → `bootstrap.sh` richtet **beim Start** einmalig ein und ist danach no-op:

1. **autossh** nachinstallieren, falls fehlt (`brew install autossh`).
2. **Bestehender SSH-Key** (`SSH_IDENTITY`, sonst `~/.ssh/id_ed25519` bzw. `~/.ssh/id_rsa`) wird
   für den unbeaufsichtigten Betrieb nutzbar gemacht: Passphrase **einmalig** in die
   macOS-Keychain (`ssh-add --apple-use-keychain`), Public Key in die `authorized_keys` des
   Login-Users auf dem VPS (`~` des SSH-Users, hier `root`). `ssh -o UseKeychain=yes`
   entsperrt den Key dann auch ohne TTY — sonst kann launchd den Tunnel nicht starten.
   `SSH_IDENTITY` + `SSH_KEY_AUTH=1` landen dadurch in `.env`. Ist der Public Key schon
   freigeschaltet, kostet das genau **eine** Passphrase-Eingabe.
3. **LaunchAgent** `~/Library/LaunchAgents/com.code-tunnel.plist` aus der Vorlage rendern
   (`__REPO__`, `__PATH__`) und per `launchctl bootstrap gui/$UID` laden: `RunAtLoad`
   (Tunnel startet beim Login) + `KeepAlive` (Neustart nach jedem Absturz, `ThrottleInterval` 10 s).
4. **Sync** der Login-/Offline-Seite, dann Start + Verifikation des Forwards.

Der Tunnel selbst läuft mit `ControlMaster=no`, damit **autossh die TCP-Verbindung besitzt**
und nach Netzverlust/Sleep wirklich neu verbindet. Die Master-Connection
(`ControlPath=/tmp/ssh-code-%r@%h:%p`, `ControlPersist=60`) ist nur noch für
Erfolgswächter und `diagnose.sh` da. `run.sh` beendet vor dem Start verwaiste
`autossh`/`ssh`-Instanzen mit gleichem `BIND:REMOTE`, damit nicht zwei Prozesse um
denselben VPS-Port konkurrieren (`ExitOnForwardFailure`).

`bootstrap.sh` ist der No-op-Fall: Agent geladen + Forward steht + Key unverändert →
nichts wird angefasst. Nach einem **Key-Wechsel** greift der Fast-Path nicht (der laufende
Agent hat sein `.env` schon gelesen), der Tunnel wird dann bewusst neu gestartet.

Ein frischer Start braucht ein paar Sekunden, und zwar sichtbar: `launchctl bootstrap`
startet `run.sh` per `RunAtLoad`, `autossh` bindet den VPS-Port, und **Caddy** markiert den
Upstream erst beim nächsten Health-Probe (5 s) wieder als `up` — bis dahin antwortet die
Domain 503 (`tunnel-down.html`), obwohl der Tunnel steht. Ein zweiter Start ändert daran
nichts; er ist ein No-op („Tunnel läuft bereits").

```bash
launchctl print  gui/$(id -u)/com.code-tunnel   # Status
tail -f /tmp/code-tunnel.log                    # Log (run.sh + ssh/autossh)
tail -f /tmp/code-tunnel-setup.log              # Log des Doppelklicks (bootstrap.sh)
./stop-tunnel.command                           # stoppen (siehe unten)
```

Das Setup-Log gibt es, weil der Doppelklick sein Fenster sofort schließt: ohne die Datei
wäre eine Fehlermeldung aus `bootstrap.sh` (oder aus dem Vordergrund-Fallback) unsichtbar.

Ohne launchd/Key (Fremd-Mac) fällt `start-tunnel.command` auf `./run.sh` im Vordergrund
zurück — dann Fenster offen lassen.

### Dienst-Config: Passwort ist Pflicht, CORS ist optional

Der Dienst liest beides nicht aus der `.env`. `run.sh` prüft bei jedem Start und greift
nur bei Abweichung ein:

```bash
# Pflicht: Basic-Auth für Caddy (/api/info)
opencode service set password "$OPENCODE_PASSWORD" && opencode service start
# optional: nur die PWA (ocweb.all-the.rest)
opencode service set cors "$CORS_ORIGIN" && opencode service start
```

`password` ist Pflicht — ohne es antwortet das Gate komplett `401`. `run.sh` prüft
`/api/info` und setzt das Passwort selbst, wenn der Dienst mit **401** antwortet.
Jedes `set` **stoppt den Dienst** (es startet ihn nicht): eine laufende TUI verliert
ihre Verbindung, die Sitzungen selbst sind persistiert (SQLite). `run.sh` reiht
deshalb `set` → `start` → erneute Prüfung; wer von Hand setzt, muss `opencode service
start` **selbst** nachziehen, sonst bleibt der Web-Weg auf 502 und die TUI getrennt.
Genau darum passiert das Setzen nicht bei jedem Boot, sondern nur nach einem
gemessenen 401.

`cors` ist **kein** Gate-Bestandteil. Der Web-Weg läuft same-origin über
`https://CODE_DOMAIN` (Basic-Auth-Seite + SSH-Relay); dort ist CORS ohne Bedeutung.
Der ACAO-Header betrifft ausschliesslich die separate PWA `ocweb.all-the.rest`.
Fehlt er, schreibt `run.sh` nur eine Hinweiszeile ins Log — kein Set, kein Neustart,
kein Abbruch.

Der Mac-Port für Tunnel und Prüfungen kommt aus `opencode service status`; `LOCAL_PORT`
aus der `.env` ist nur der Fallback, wenn dieser Aufruf nichts liefert.

### Stoppen

`./stop-tunnel.command` macht drei Dinge in dieser Reihenfolge — die Reihenfolge
ist der Punkt, ein einzelnes `launchctl bootout` reicht nicht:

1. **`launchctl disable` vor `bootout`.** Die gerenderte plist bleibt in
   `~/Library/LaunchAgents` liegen, launchd lädt sie beim nächsten Login wieder
   und `RunAtLoad` feuert den Tunnel an. Ohne `disable` ist der Stopp beim
   nächsten Login erledigt. `start-tunnel.command` hebt das wieder auf:
   `bootstrap.sh` macht `launchctl enable` vor `launchctl bootstrap`.
2. **`bootout`** nimmt den Job samt `KeepAlive` weg. launchd SIGTERMt dabei die
   **Prozessgruppe** — `run.sh`, Watchdog-Subshell, `autossh` und dessen `ssh`.
   Der gemeinsame OpenCode-Dienst auf `:$LOCAL` bleibt **an**: er ist der Server
   der TUI und gehört nicht zur Prozessgruppe des Tunnels. `:$LOCAL` lauscht nach
   dem Stopp weiter — das ist Erfolg, kein Fehler. Beenden liesse er sich nur mit
   `opencode service stop`, und das ist kein Tunnel-Thema.
3. **Aufräumen** der Waisen (`autossh`/`ssh` mit dem Forward, Master-Socket).
   Nach dem Agent-Pfad ist nichts mehr übrig; nötig ist der Schritt für den
   Finder-Fallback (`run.sh` im Vordergrund) und für Reste früherer Läufe.
   Ein allein gekilltes `ssh` lässt `autossh` sofort neu verbinden — deshalb
   erst `autossh`, dann `ssh`.

Idempotent: ein zweiter Durchlauf auf einem gestoppten Tunnel meldet nur den
Zustand und endet mit Exit 0.

Was danach sichtbar ist: `https://CODE_DOMAIN/` liefert **ohne** Cookie weiter
`302 → /login.html` (das Gate steht, der Forward wird nie erreicht). Erst
angemeldete Requests sehen den Tunnel: Caddy bekommt `502` vom Proxy und
liefert `tunnel-down.html`, der aktive Healthcheck (5 s, 3 Fehlschläge) setzt
den Upstream auf `down`.

Fixe Ports statt random: VPS `172.18.0.1:18731` → Mac `127.0.0.1:49374` (`REMOTE_PORT`/`REMOTE_BIND` in `.env`; den Mac-Port liefert `opencode service status`, `LOCAL_PORT` ist nur der Fallback). Serverseitig einmalig: `GatewayPorts clientspecified` in `/etc/ssh/sshd_config` + `systemctl reload sshd`.

Ohne Key-Auth (kein `bootstrap.sh` gelaufen) nutzen Wächter und `diagnose.sh` **eine** Master-Connection (`ControlMaster`, 1x Passphrase).

Im Caddy-Fragment bleibt Browser→Caddy HTTP/2-fähig; der Upstream Caddy→Mac/OpenCode wird wie im Remote-Stack auf HTTP/1.1 mit 4-Sekunden-Keepalive gesetzt. Ein authentisierter Caddy-Healthcheck prüft `/api/info` durch denselben SSH-Tunnel. `stream_timeout 24h` und `stream_close_delay 5m` gelten für WebSocket-Upgrades (insbesondere PTY), nicht für SSE. `forward_auth` wird nur beim Start eines Requests bzw. WebSocket-Handshakes geprüft.

## Credentials

Siehe Root-README + `../setup.sh` (PBKDF2 empfohlen, `AUTH_SECRET` via `openssl rand -hex 32`). `AUTH_HASH` muss bcrypt oder PBKDF2 sein; Klartext wird nicht akzeptiert. OpenCode-Passwort (`OPENCODE_PASSWORD`) ist das Passwort des Dienstes (`opencode service set password`, siehe oben) und wird von Caddy per `header_up Authorization` upstream injiziert — im Browser unsichtbar (Basic siehe Root-README). Echte Werte nie committen.
