# AGENTS.md — Regeln fuer `local/` (Mac-Weg)

Beschreibung des Aufbaus steht in [`README.md`](README.md). Hier nur die Regeln
fuer `run.sh` / `bootstrap.sh` / das Caddy-Fragment.
Allgemeine Auth-Regeln: [`../AGENTS.md`](../AGENTS.md).

## 1. Der Tunnel gehoert autossh, nicht der Master-Connection

`TUNNEL_OPTS` in `run.sh` bleibt mit `ControlMaster=no` + `ControlPath=none`.
Haengt der Forward an der Master-Connection, stirbt er mit ihr, ohne dass
autossh neu verbindet. `WATCH_OPTS` darf `ControlMaster=auto` +
`ControlPersist` behalten — das ist eine zweite, unabhaengige Verbindung nur fuer
Waechter und `diagnose.sh`. Nicht "vereinfachen", auch wenn es doppelt aussieht.

## 2. Ein Forward pro `BIND:REMOTE`

`run.sh` beendet vor dem Start verwaiste `autossh`/`ssh`-Instanzen mit derselben
Bind-Adresse. Zwei ssh-Prozesse auf demselben VPS-Port machen sich mit
`ExitOnForwardFailure` gegenseitig die Bind kaputt. Die Bereinigung nicht
entfernen.

## 3. Der gemeinsame OpenCode-Dienst ist der einzige Server — kein eigener serve

Der Web-Weg benutzt **denselben** Server wie die TUI: den Hintergrund-Dienst
`opencode service`. Es gibt keinen zweiten `opencode serve` von `run.sh` und kein
`OPENCODE_CMD` mehr (entfallen — nicht wieder einfuehren).

- Einziger Startpfad ist `ensure_service` in `run.sh`, darin ausschliesslich
  `opencode service start`. Ein eigen gestarteter `opencode serve` waere ein
  zweiter Server: er teilt zwar die DB, aber `/api/session/active` ist
  **prozessgebunden** — TUI und Web saehen verschiedene `running`-Staende, es
  gaebe keinen Live-Stream und zwei Schreibquellen auf dieselbe SQLite-DB.
- Der Port kommt aus `opencode service status` (einzige Quelle); `LOCAL_PORT` aus
  der `.env` ist nur der Fallback, wenn der Aufruf nichts liefert. `$LOCAL`
  traegt die `-R`-Bindung, `port_up` und `port_pid`; die Forward-Signatur
  (`tunnel_sig`) endet dagegen am `:` **vor** dem Port, damit Start und Stopp
  auch dann dieselbe Instanz treffen, wenn der Port zwischen beiden wechselt
  (Dienst gestoppt -> `stopped` -> Fallback).
  **Die Ableitung steht in `local/service-port.sh`** und wird von `run.sh`,
  `stop-tunnel.command`, `diagnose.sh` und `bootstrap.sh` gesourct — keine Kopie
  in den Aufrufern, sonst treffen Start und Stopp verschiedene Signaturen.
- Das **Passwort** des Dienstes ist Pflicht (`opencode service set password`,
  von `run.sh` nur bei 401 auf `/api/info` gesetzt). Ohne es liefert das Gate
  komplett 401. Jedes `set` **stoppt** den Dienst (es startet ihn nicht) — `run.sh`
  startet ihn deshalb direkt danach; bei jedem Boot waere das ein grundloser
  Verbindungsabriss fuer die TUI. Timeout/5xx ist kein Passwort-Problem und darf
  kein `set` ausloesen.
- **CORS ist kein Gate-Bestandteil.** Der Web-Weg laeuft same-origin ueber
  `https://CODE_DOMAIN` (Basic-Auth-Seite + SSH-Relay); der ACAO-Header betrifft
  nur die separate PWA (`ocweb.all-the.rest`). `run.sh` setzt `cors` deshalb
  **nie automatisch** und bricht nie deswegen ab — fehlt der Header bei
  gesetztem `CORS_ORIGIN`, gibt es nur eine Hinweiszeile mit dem optionalen
  `opencode service set cors`.
- Der Dienst laeuft unabhaengig von `run.sh` und dessen Prozessgruppe. Ein
  `launchctl bootout` nimmt ihn **nicht** mit (§12) — eine Aussage wie "opencode
  ist nach dem Stopp weg" waere falsch.

## 4. Watchdog: Prozesserkennung und Schwelle

Nur `ps -eo pid=,comm=` mit dem Anker `(^|/)opencode(-cli)?$`, dann im awk-Body
gegen die **ganze Zeile** pruefen. Beides ist erzwungen:

- **Kein `pgrep -f opencode`.** `-f` matcht die Kommandozeile und trifft damit
  `run.sh` selbst, `opencode-usage` (node/tsx) und codegraph. Ein Kill auf dieses
  Muster reisst den Tunnel-Supervisor und fremde Dienste mit.
- **Kein `$2` als comm-Feld.** `comm` ist der ausfuehrbare Pfad; jeder Pfad mit
  Leerzeichen (z. B. unter `"/Applications/My Tools/…"`) wuerde an `$2`
  abgeschnitten.
- **`pgrep -f` greift auf macOS ins Leere**, wenn argv/Environment am
  Kernel-Textlimit abgeschnitten sind — als Erkennungsbasis unbrauchbar.

Der Anker fasst **beides** mit: den gemeinsamen Dienst — den Listener auf
`$LOCAL`, den die TUI als `serve --service` startet — und den TUI-Client.
Zaehlen ja; wegkillen nur mit definierter Folge: den Dienst holt der Watchdog per
`opencode service start` zurueck, den TUI-Client nicht (§6).

### Die Schwelle liegt im Skript, die `.env` ist nur der Override

`WATCHDOG_MAX_RSS_MIB` ist mit **4 GiB** vorbelegt (`run.sh`, gerechnet in KiB).
Der Default steht im **Skript**; `.env.example` fuehrt den Key **auskommentiert**.
Eine aktive Zeile in `.env` waere eine zweite Quelle der Wahrheit (derselbe
stille Drift wie `MEMORY_LIMIT` in der Host-`.env`, `remote/AGENTS.md` §9)
und schlaegt den Skript-Default still — sichtbar nur an
`watchdog: aktiv (Schwelle … MiB)` in `/tmp/code-tunnel.log`. Nicht-numerische
Werte, fuehrende Nullen (`08` waere oktal und reisst unter `set -e` den Start
mit) und alles unter 256 MiB fallen auf den Default zurueck. Wirksam wird ein
neuer Wert erst nach `launchctl kickstart -k gui/$(id -u)/com.code-tunnel`
(nimmt `run.sh` samt Watchdog-Subshell, autossh und ssh mit, §12 — der Dienst auf
`$LOCAL` und die TUI laufen weiter).

- Die Schwelle ist ein Runaway-Waechter, kein RAM-Budget: der RSS folgt der
  **Last der aktiven Session**, nicht der Zeit.
- **RSS-Summen mehrerer Prozesse sind keine Speichermenge** (geteilte Seiten
  zaehlt macOS pro Prozess). Ehrlich ist der Footprint: `top -l 1 -pid <pid>
  -stats mem`.
- **codegraph ist nicht abgedeckt und darf es auch nicht sein:** zaehlen ja,
  wegkillen nein — das zerstoert die MCP-Verbindungen laufender Runs.
- Wer hier nachmisst, misst den Dienst (den Listener auf `$LOCAL`) bzw. den
  TUI-Client — RSS pro Prozess, nicht die Summe und nicht `codegraph`.

## 5. Watchdog: Bash 3.2 und die PID-Uebergabe

macOS-Bash kennt kein `BASHPID`. `$$` in einer Subshell ist die PID des
**Eltern**prozesses, ein `ps -o ppid= -p $$` liefert deshalb den Grosselternteil
(launchd) — der Vergleich waere immer falsch. Deshalb wird `$$` als **Argument**
uebergeben und per `kill -0` geprueft. Diese Form nicht "vereinfachen".

launchd SIGTERMt nur `run.sh`, nicht die Watchdog-Subshell — deshalb der
`kill -0`-Selbstcheck, sonst laufen nach jedem Neustart zwei Watchdogs auf
denselben PIDs. Das deckt den Fall `kill`/Ctrl+C im Vordergrund ab; bei
`launchctl bootout` nimmt die Prozessgruppe die Subshell mit (§12).

## 6. Watchdog: das Restart-Budget ist Absicht

`WATCHDOG_MAX_RESTARTS=3` pro `WATCHDOG_WINDOW=300`, danach pausiert der Watchdog
statt zu feuern. Ein Dienst, der sofort wieder ueber die Schwelle springt, ist
ein **Speicherleck-Symptom**, kein Neustart-Bedarf. Die Schwelle nicht
hochdrehen, damit die Logzeile verschwindet.

Der Listener auf `$LOCAL` ist der gemeinsame Dienst. Wird er wegen RSS
abgeschossen, holt der Watchdog ihn per `opencode service start` zurueck — die
Sitzungen sind persistiert (SQLite), die TUI muss aber **neu verbinden**; das
steht so in der Logzeile. Alle anderen opencode-PIDs sind der TUI-Client:
**beendet, nicht neu gestartet** (kein TTY zum Nachfuellen, der Dienst laeuft
weiter). Kein Relaunch erfinden.

## 7. LaunchAgent: die gerenderte plist nie editieren

`scripts/com.code-tunnel.plist` ist eine **Vorlage** mit `__REPO__` / `__PATH__`;
`bootstrap.sh` rendert sie nach `~/Library/LaunchAgents/com.code-tunnel.plist`.
Aenderungen gehoeren in die Vorlage, sonst ueberschreibt der naechste
`bootstrap.sh`-Lauf sie.

- `Umask 077` in der plist gilt nur fuer **neue** Dateien. Bestehende Logs aus
  frueheren Laeufen bleiben world-readable — `run.sh` chmod-et sie deshalb
  explizit auf 600. `/tmp/code-tunnel.log` kann Session-Inhalte enthalten: dort
  landet jetzt auch die Ausgabe von `opencode service start|set` (das frueher
  eigene `/tmp/code-tunnel-opencode.log` entfaellt, §3).
- `RunAtLoad` + `KeepAlive` + `ThrottleInterval` sind die drei Invarianten.
  `ThrottleInterval` ist kein Beiwerk: ohne sie startet launchd nach einem
  Absturz in einer Schleife.
- `bootstrap.sh` muss no-op bleiben, wenn Agent geladen + Forward steht + Key
  unveraendert ist. Nach einem **Key-Wechsel** greift der Fast-Path nicht (der
  laufende Agent hat `.env` schon gelesen) — der Tunnel-Restart dort ist
  gewollt, keine Doppelstart-Bug.
- **Kein `kickstart -k` nach `launchctl bootstrap`.** `RunAtLoad` hat `run.sh`
  gerade gestartet; `-k` killt genau diese frische Instanz, und launchd schiebt
  den Neustart per `ThrottleInterval` um 10 s (`service spawn deferred by 10
  seconds due to throttle`). Gemessen am 2026-11-30 00:46:06: Spawn `.539`,
  SIGTERM `.552`, echter Start erst `.553` + 10 s — 10 s ohne `run.sh`, und der
  Doppelklick wirkt, als haette er nicht gestartet. `bootstrap.sh` greift
  deshalb nur mit `kickstart` **ohne** `-k` ein, wenn der Job geladen ist, aber
  kein `state = running` zeigt (`job_running`).

## 8. Doppelklick startet mit minimalem PATH

`run.sh` exportiert `~/.opencode/bin` + Homebrew-Pfade selbst, weil
`start-tunnel.command` aus dem Finder heraus mit einem reduzierten PATH startet.
Diese Zeile nicht entfernen, sonst findet der Doppelklick `opencode` nicht.

Der ganze Lauf landet zusaetzlich in `/tmp/code-tunnel-setup.log` (600): der
Doppelklick schliesst das Terminal am Ende sofort, eine Fehlermeldung aus
`bootstrap.sh` waere sonst unsichtbar. Das `tee` in `start-tunnel.command`
erfasst auch den Vordergrund-Fallback (`exec ./run.sh`), der ohne launchd sonst
nur im Fenster schriebe. Am 2026-11-30 war genau so nicht mehr
rekonstruierbar, woran ein Start vor `launchctl enable` abbrach.

## 9. Was in diesem Ordner escaped wird — und was nicht

- `../.env`: `AUTH_HASH` als **einfach-quotierten** Wert eintragen
  (`AUTH_HASH='$2a$14$…'`). Bash sourct die Datei unter `set -euo pipefail`;
  ohne Quotes kann es `$`-Sequenzen expandieren. `setup.sh` schreibt den Hash
  deshalb bereits gequotet. Die Host-`.env` braucht dieselbe Schreibweise:
  Compose interpoliert unquotierte `$`-Sequenzen in `.env`-Werten.
- Das fruehere Portainer-`$$`-Escaping war nur fuer die UI-Paste relevant und
  ist Historie, keine aktuelle Anweisung. Deploys aendern bestehende Env-Dateien
  nicht.
- `docker-compose.yml`: **`$$` im `command:`-Heredoc** — Compose substituiert
  sonst, weil der Wert im eingebetteten Python steht (`AUTH_HASH.startswith("$2")`).
  Das ist **Compose-Escaping**, nicht Portainer, und bleibt unangetastet.

## 10. `Caddyfile.fragment` ist eine Vorlage, kein Caddyfile

Platzhalter `__CODE_DOMAIN__`, `__CODE_SITE__`, `__OPENCODE_BASIC__`,
`__CORS_ORIGIN__` werden von Hand in die **globale** Caddyfile auf dem VPS
uebernommen, danach `./sync.sh` (validate + reload). `__OPENCODE_BASIC__` ist
`base64("opencode:$OPENCODE_PASSWORD")` — der echte Wert gehoert **nie** ins
Repo. `__CORS_ORIGIN__` ist die eigene PWA-Origin
(`https://ocweb.all-the.rest`), keine Liste. Die Datei laeuft nicht als eigenes
Caddyfile, sie wird nicht deployed, sie ist Text.

- **Ein unersetzter Platzhalter ist kein Fehler im Log.** `__CORS_ORIGIN__` als
  Wert ergibt syntaktisch gueltiges Caddy; die Antwort traegt dann
  `Access-Control-Allow-Origin: __CORS_ORIGIN__`, und der Browser lehnt sie ab,
  ohne dass Caddy etwas meldet. Platzhalter deshalb nach dem Uebernehmen mit
  `grep -n '__[A-Z_]*__' Caddyfile` gegenpruefen — die `validate`-Stufe von
  `sync.sh` faengt das nicht.
- `health_headers { Authorization … }` im Healthcheck nicht entfernen: ohne den
  Header ist `/api/info` durch das Basic-Passwort 401 und der Healthcheck meldet
  dauerhaft unhealthy.
- `health_interval 5s`, nicht 30s — in **beiden** Fragmenten (`local/`, `remote/`).
  Solange der einzige
  Upstream als down markiert ist, antwortet Caddy 503 (`handle_errors` ->
  `tunnel-down.html`). Mit 30 s blieb es nach jedem Tunnelstart bis zu 30 s
  "kaputt", obwohl der Forward schon stand (2026-11-30: Forward 00:46:17,
  `host is up` erst 00:46:38). Mit 5 s ist der Rueckweg typisch 5 s (erster
  erfolgreicher Probe gewinnt) und im schlechtesten Fall zwei Intervalle.
  Preis: ein **langsamer, aber lebender** Upstream faellt nach drei Fehlproben
  jetzt in ~15 s auf `down` statt in ~90 s — das ist gewollt, aber es ist ein
  Trade-off, kein reiner Gewinn. Die laufende Kopie liegt im `caddyfile`-Repo
  (`conf/40-code-tunnel.caddy`, `conf/50-remote-code.caddy`) — dort aendern,
  dort `./sync.sh` (validate + reload).
- `__OPENCODE_BASIC__` ist der **Mac**-Wert aus `../.env`, nicht der Remote-Wert:
  der Tunnel-Block `code.all-the.rest` und der `remote-code`-Block injizieren
  getrennt ihre jeweiligen Werte — die beiden Bloecke **nicht** angleichen. Zwei
  Werte also getrennt rotieren; die Stellen im Tunnel-Block sind `header_up`
  (zweimal: `@api_ok` und die Cookie-Gate-Catch-all) plus `health_headers`.

## 11. `sync.sh` veroeffentlicht sofort

`apps/web/dist/` geht per **rsync/ssh** live auf den VPS (`root@` Port 22, Ziel
`SYNC_SITES_ROOT/SYNC_SITE_DIR` = `/home/webadmin/websites/code.all-the.rest/`,
im caddy-Container als `/srv/websites` gemountet). `login.html` ist die
securityrelevante Tuer des Gates (Cookie-Seite statt Browser-Popup,
bcrypt-Passwort geht nie an OpenCode). Was dort liegt, ist nach `sync.sh`
produktiv — Review vor dem Sync, nicht danach. `./sync.sh --dry-run` vor jedem
echten Sync.

- **Der Fremddatei-Check vor `--delete`** bleibt: `sync.sh` bricht ab, wenn im
  Zielverzeichnis etwas liegt, das nicht `*.html` ist. Sonst wuerde ein falsches
  `SYNC_SITE_DIR` still die Site eines anderen Projekts leeren.
- **Der GNU-rsync-Guard** bleibt: macOS liefert `/usr/bin/rsync` = openrsync, das
  `--chown`/`--chmod` nicht im noetigen Umfang kann. Nicht per
  `rsync --version | grep -q` bauen — unter `set -o pipefail` beendet `grep -q`
  den Upstream per SIGPIPE, die Pipeline gilt als fehlgeschlagen, der Guard
  schlaege immer an. Deshalb erst in eine Variable.
- Beim Testen beachten: `LOCAL_DIST` steht in `.env`, und `source ../.env`
  ueberschreibt einen exportierten Wert — `LOCAL_DIST=… ./sync.sh` wird still
  ignoriert.

Fuer die Deploy-Regeln des Stacks (`opencode-tunnel`, Host-`.env`, keine
Env-Uebertragung) und die Pflicht, dass `code` und `remote-code` denselben Login
teilen: [`../AGENTS.md`](../AGENTS.md).

## 12. Stoppen heisst `disable` **vor** `bootout` — und nicht nur das

`stop-tunnel.command` ist der einzige Stopp-Pfad (Doppelklick oder
`./stop-tunnel.command`). Zwei Dinge, die ein blosses
`launchctl bootout gui/$(id -u)/com.code-tunnel` nicht leistet und die deshalb
nicht "vereinfacht" werden duerfen:

- **`disable` zuerst.** Die gerenderte plist bleibt in `~/Library/LaunchAgents`
  liegen — launchd laedt sie beim naechsten Login wieder, `RunAtLoad` feuert, der
  Tunnel ist zurueck. `bootstrap.sh` macht `launchctl enable` vor
  `launchctl bootstrap`, das ist die Rueckfahrt; ohne `enable` dort startet
  gar nichts.
- **Aufraeumen danach.** `bootout` SIGTERMt die Prozessgruppe und reisst
  autossh/ssh mit — im Agent-Pfad bleibt also nichts uebrig. Der Schritt ist
  fuer den Finder-Fallback (`run.sh` im Vordergrund) und fuer Waisen
  aeilterer Laeufe noetig. Reihenfolge darin: **erst `autossh`, dann `ssh`** —
  ein allein gekilltes `ssh` im Forward laesst autossh sofort neu verbinden.
- **Der Dienst bleibt an.** Der Listener auf `$LOCAL` ist der gemeinsame
  OpenCode-Dienst und gehoert der TUI, nicht dem Tunnel. `stop-tunnel.command`
  beendet Job, Forward-Traeger und Master-Connection, nie den Dienst; nur
  `opencode service stop` wuerde ihn beenden, und das ist kein Tunnel-Thema. Die
  Erfolgspruefung darf `:$LOCAL` deshalb nicht als "muss zu sein" werten und
  keine Aussage ueber einen `run.sh`-Serve mehr treffen (§3).

Drei Fallen, jeweils mit derselben Ursache — die Erkennung ist absichtlich eng:

- **Die Watchdog-Subshell hat dasselbe argv wie `run.sh`** (fork ohne exec).
  Wer per `ps` nach dem Supervisor sucht, findet beide. Das ist hier gewuenscht,
  darf aber nicht als "zwei Supervisor" fehlgedeutet werden.
- **Kein `pkill -f run.sh`.** Das Muster trifft jedes Fenster, in dem der Pfad
  nur vorkommt. `runsh_pids` prueft stattdessen argv-Positionen: Feld 1 = Shell,
  Feld 2 = `run.sh`-Pfad, danach hoechstens `--tunnel-only`. Gegenprobe
  `sh -c 'sleep 3 # /run.sh'` darf **nicht** matchen.
- **Kein pauschales `pkill ssh`** — das wuerde fremde ssh-Sitzungen (Git,
  VS-Code-Remote) mitreissen. Die Forward-Signatur muss mit `run.sh`
  uebereinstimmen (`-R BIND:REMOTE` plus `$TARGET` am Zeilenende, §2), sonst
  raeumt der Stopp eine andere Menge auf als der Start.

**Was der Stopp sichtbar macht, ist nicht der 502.** Ohne Cookie greift
`forward_auth` zuerst: `https://CODE_DOMAIN/` liefert `302 → /login.html`, mit
und ohne Tunnel. Den Tunnel sieht erst ein *angemeldeter* Request — dann 502 aus
dem Proxy, und `handle_errors` liefert `tunnel-down.html`; ebenso setzt der
aktive Healthcheck (5 s Intervall, 3 Fehlschlaege) den Upstream auf `down`.
Wer nach dem Stopp `curl -o /dev/null -w '%{http_code}' https://CODE_DOMAIN/`
laufen laesst und 502 erwartet, hat das Gate und nicht den Tunnel gemessen.

## 13. Deploy nur ueber `local/deploy.sh` — Env bleibt auf dem Host

- Ziel ist `/opt/stacks/opencode-tunnel/compose.yaml`; `local/deploy.sh` pinnt
  `-p opencode-tunnel`. Verzeichnis und Projektname muessen identisch bleiben;
  nicht umbenennen oder auseinanderziehen.
- `deploy.sh` synct ausschliesslich `docker-compose.yml` auf einen zufaelligen
  Kandidatenpfad im Stack-Verzeichnis, validiert ihn dort mit
  Projektverzeichnis und Host-`.env` per `docker compose config -q`, ersetzt
  erst danach `compose.yaml` atomar und ruft `docker compose up -d --wait` auf.
  Bei einem `up`-Fehler wird die vorherige `compose.yaml` aus einem
  Recovery-Backup wiederhergestellt; scheitert die Wiederherstellung, bleibt das
  Backup liegen. Vorher `--dry-run`.
- `/opt/stacks/opencode-tunnel/.env` ist `root:root 0600` und die einzige
  Env-Quelle. Sie wird nie aus dem Repo erzeugt, mitgesynct oder ueberschrieben.
- Kein Portainer-UI-Deploy, kein DB-Patch, kein Paste-`$$`-Escaping fuer die
  Env. Hintergrund und Migrationsstand:
  [`strato-vps#1`](https://github.com/reisi007/strato-vps/issues/1).
