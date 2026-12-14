# AGENTS.md — Regeln fuer dieses Repo

**Nur Regeln, keine Entscheidungen:** Diese Datei enthält ausschließlich Regeln — Anweisungen, die für jede Arbeit in diesem Repo gelten. Entscheidungen, Begründungen und Historie gehören in die Projekt-Doku, offene Punkte nach `agents.todo.md`, Erledigtes in die Git-Historie.

## 1. Deploy: Compose aus dem Repo nach `/opt/stacks/dev-vm`

Ein Stack auf `root@reisinger.pictures` (AlmaLinux 9, SELinux enforcing): `dev-vm` — `remote/docker-compose.yml` → `/opt/stacks/dev-vm/{compose.yaml,.env}`, Container `code-dev`, `code-remote-dind`, `code-auth-remote`. **Vor jeder Deploy-, Env- oder Auth-Änderung MUSS `remote/AGENTS.md` gelesen werden** (§1 Deploy, §2 `AUTH_HASH`, §9 RAM/Env, §18 Mapping-Regel); Messwerte und Historie stehen in `remote/README.md`.

- Transport: `rsync`/`ssh` über `remote/deploy.sh`. Nur die Compose-Datei geht auf einen zufälligen `.compose.candidate.*`-Pfad, wird dort mit `docker compose config -q` validiert und ersetzt `compose.yaml` atomar; bei fehlgeschlagenem `up` kommt die vorige Datei aus `.compose.previous.*` zurück. Die Host-`.env` wird nie übertragen oder ausgegeben.
- Vor jedem echten Lauf `--dry-run`: Host-Dateien read-only prüfen, rsync simulieren, Compose nicht starten.
- **Keine Env-Uebertragung:** die Stack-`.env` wird nie aus dem Repo erzeugt, mitgesynct oder überschrieben.
- `-p dev-vm` und Zielverzeichnis müssen identisch bleiben; sonst entstehen neue Volumes (`dev-vm_dind-data-rootless`, `dev-vm_gh-config`, `dev-vm_gh-ssh`, `dev-vm_opencode-*`, `dev-vm_tailscale-state`). `dev-vm_code-remote-projects` bleibt als historischer Name in der Inventarliste.
- `/opt/stacks` liegt im Backup; Watchtower bleibt global konfiguriert, bestehende Labels (u. a. die Ausnahme für `code-dev`) unverändert.
- Keine Service-Definitionen, Images, Ports, Volumes, Netzwerke oder Privilegien per Doku-Änderung verschieben; Compose-Dateien nur im Kommentar anfassen, wenn die Doku es verlangt.
- Migrationsstand: [`strato-vps#1`](https://github.com/reisi007/strato-vps/issues/1).

## 2. Stack-`.env` ist Laufzeitquelle auf dem Host

- `/opt/stacks/dev-vm/.env` ist `root:root 0600`, gitignored und liegt im pCloud-Backup. Nie aus dem Repo erzeugen oder überschreiben; fehlt ein Schlüssel, wird er auf dem Host ergänzt — nicht durch einen Deploy-Lauf.
- Schlüssel (nur Namen): `AUTH_USER`, `AUTH_HASH`, `AUTH_SECRET`, `SESSION_TTL`, `OPENCODE_PASSWORD`, `CORS_ORIGIN`, `HF_TOKEN`, `IMAGE`, `CPU_CORES`, `MEMORY_LIMIT`, `MEMSWAP_LIMIT`, `DIND_CPU_CORES`, `TS_AUTHKEY`, `TS_TAILSCALE_HOSTNAME`, `OPENCODE_AUTOUPDATE`, `OPENCODE_UPDATE_INTERVAL`, `OPENCODE_UPDATE_HOURS`, `OPENCODE_UPDATE_RESTART`, `RAM_WATCHDOG_*`. Dind-RAM (2g/4g) steht fest in der Compose-Datei.
- Die lokale `.env` enthält nur SSH-/Sync-Werte für `remote/sync-web.sh` (Vorlage `.env.example`); sie ist keine Env-Quelle des Stacks.
- **Portainer-`$$`-Escaping ist Historie.** Neue oder rotierte `AUTH_HASH`-Werte einfach quoten: `AUTH_HASH='$2a$14$…'`. Vor jedem Compose-Deploy prüfen, dass der effektive Wert zum laufenden Auth-Container passt; Deploy-Skripte ändern die Host-Datei nie. Den Containerwert bei Bedarf secret-sicher mit `docker inspect` prüfen.
- Das `$$` in den Compose-Heredocs ist **Compose-Escaping** und bleibt unangetastet.

## 3. Ein Zugang, ein VHost

`remote-code.all-the.rest` ist der einzige Eingang. `AUTH_USER`, `AUTH_HASH` und `AUTH_SECRET` stehen in `/opt/stacks/dev-vm/.env`; die Caddyfile liegt im Nachbar-Repo `../caddyfile` (`conf/50-remote-code.caddy`). Ändert sich einer der Werte, ist die Login-Änderung unvollständig, bis Host-`.env`, Caddy-Edge-Wert und Sidecar nachgezogen sind. Keine zweite Env-Datei im Repo.

## 4. Zwei Passwoerter, die nicht dasselbe sind

| Variable | Wo | Zweck |
|---|---|---|
| `AUTH_HASH` | `code-auth-remote` | Login-Seite (Cookie-Gate), bcrypt, User `AUTH_USER` |
| `OPENCODE_PASSWORD` | `code-dev` | Serverpasswort, Caddy injiziert es per `header_up Authorization` |

- Der `@api_ok`-Matcher in `../caddyfile` matcht exakt `Authorization: Basic base64("<AUTH_USER>:<Login-Passwort>")`; der Upstream sieht davon nichts (`header_up Authorization` setzt `base64("opencode:<OPENCODE_PASSWORD>")`). Edge-Kennung und Serverpasswort sind absichtlich verschieden und rotieren getrennt.
- Rotation `OPENCODE_PASSWORD`: Host-`.env` + `__OPENCODE_BASIC__` in der Caddyfile (`header_up`, `health_headers`). Rotation des Login-Passworts: `AUTH_HASH` in der Host-`.env` + `__EDGE_BASIC__` in der Caddyfile + App-/PWA-Konfiguration.
- Ein 401 auf `/api/login` ist ein `AUTH_HASH`-Problem, ein 401 auf `/api/info` ein Basic-Problem. `CORS_ORIGIN` ist optionale PWA-Config (`ocweb.all-the.rest`), kein Passwort.

## 5. Statische Login-Seiten

- `remote/web/` ist die einzige Quelle für `/login.html` und `/tunnel-down.html`; Publish nur über `./remote/sync-web.sh`, davor `--dry-run`. Ziel: `SYNC_SITES_ROOT/SYNC_SITE_DIR` (Default `/home/webadmin/websites/code.all-the.rest`). Review vor dem Sync.
- Der Fremddatei-Check vor `--delete` (nur `*.html`) und der GNU-rsync-Guard bleiben. Die Host-`.env` wird dabei nicht berührt.

## 6. Verifikation (VPS, read-only)

Vor jeder Aussage "Login ist synchron" messen, nicht raten; Secrets nie ausgeben. Zu prüfen ist nur der eine Auth-Container:

```bash
docker inspect code-auth-remote --format '{{range .Config.Env}}{{println .}}{{end}}' | grep '^AUTH_' | cut -d= -f1 | tr '\n' ' '
docker inspect code-auth-remote --format '{{range .Config.Env}}{{println .}}{{end}}' | grep -E '^AUTH_(USER|SECRET)=' | sed -E 's/=(.{0,7}).*/=\1…/'
docker inspect code-auth-remote --format '{{range .Config.Env}}{{println .}}{{end}}' | grep '^AUTH_HASH=' | cut -d= -f2- | cut -c1-7   # muss $2a$1… sein
```

Erwartung: richtige Variablen und User, Hash-Form `$2a$1…`.

## 7. Offene RAM-Drift nicht per Doku entscheiden

`remote/docker-compose.yml` hat die Defaults `MEMORY_LIMIT=5g` / `MEMSWAP_LIMIT=9g` (Owner-Entscheidung 2026-10-21). Der Live-Container `code-dev` hat **7g/12g**. Keine Seite still anpassen, die Defaults nicht ändern und keine der beiden Zahlen als "aktuellen Sollstand" dokumentieren. Vor jeder RAM-Aussage MUSS `remote/AGENTS.md` §9 gelesen werden (Messung an `anon`, Wächter-Regeln); Beleglage und Budgetrechnung: `remote/README.md` → „RAM- und Swap-Limits". Offene Punkte: `agents.todo.md`.

## Gates

Regeln dieser Ebene. Was nur ein Verzeichnis betrifft, gehört in die `AGENTS.md` **dieses** Verzeichnisses — sie wird geladen, wenn eine Datei daraus gelesen wird.

Ein Plan in `docs/plans/` beginnt mit `**Status:** Plan | In Arbeit | Done | Empfehlung, nicht implementiert`.

Die kanonischen Agent-Regeln laufen über `ratchet` (Preset `agent-rules`): `ratchet check` vor jedem Commit und in der CI.
