# opencode-web-gate

OpenCode 2 im Browser über **einen** Zugang: `https://remote-code.all-the.rest`.
OpenCode läuft im VPS-Container `code-dev` (Stack `dev-vm`); Caddy prüft vor
dem Proxy per `forward_auth` beim Authentik-Outpost — im Browser die Authentik-
Session, in der PWA/Android-App das langlebige Authentik-App-Passwort per Basic —
und reicht den Request an `code-dev:8080` weiter. Eine Passwort-Login-Seite im
Stack gibt es nicht mehr.

## Struktur

```
.env / .env.example   lokale SSH-/Sync-Werte (gitignored: .env)
remote/               VPS-Runtime: Dockerfile, Compose, Caddyfile-Fragment
remote/deploy.sh      Compose nach /opt/stacks/dev-vm/compose.yaml pushen
remote/sync-web.sh    Login-Seiten nach /srv/websites/code.all-the.rest pushen
remote/web/           Quelle für tunnel-down.html
```

Produktion ist `root@reisinger.pictures` (AlmaLinux 9, SELinux enforcing).
Die Stack-`.env` `/opt/stacks/dev-vm/.env` (`root:root 0600`) ist die einzige
Env-Quelle: sie liegt nicht im Repo, wird von `remote/deploy.sh` weder erzeugt
noch übertragen und zusätzlich im pCloud-Backup gesichert. Die lokale `.env`
enthält nur SSH-/Sync-Werte (Vorlage `.env.example`).

## Deploy (Compose aus diesem Repo, kein Portainer)

```bash
./remote/deploy.sh --dry-run   # Host-.env read-only prüfen, rsync simulieren
./remote/deploy.sh             # compose.yaml pushen, dann docker compose up -d --wait
```

`remote/deploy.sh` überträgt ausschließlich `remote/docker-compose.yml` —
zuerst auf einen zufälligen `.compose.candidate.*`-Pfad, dort Validierung mit
Projektverzeichnis und Host-`.env` (`docker compose config -q`) sowie Prüfung
der effektiven `code-dev`-RAM-Limits gegen den laufenden Container. Danach wird
`compose.yaml` atomar ersetzt und `up -d --wait` ausgeführt. Schlägt `up` fehl,
kommt die vorige Datei aus `.compose.previous.*` zurück; die Host-`.env` wird
nie übertragen oder ausgegeben.

`-p dev-vm` und Zielverzeichnis müssen übereinstimmen: `dev-vm` ist der
Volume-Namespace (`dev-vm_dind-data-rootless`, `dev-vm_gh-config`,
`dev-vm_gh-ssh`, `dev-vm_opencode-*`, `dev-vm_tailscale-state`); der Name darf
nicht geändert werden. `dev-vm_code-remote-projects` bleibt als historischer
Volume-Name in der Inventarliste. `/opt/stacks` liegt im Backup. Watchtower
bleibt global konfiguriert; bestehende Labels (u. a. die Ausnahme für
`code-dev`) werden nicht umgestellt. Details und Regeln:
[`remote/README.md`](remote/README.md), [`remote/AGENTS.md`](remote/AGENTS.md).

**Offen (2026-11-02):** `remote/docker-compose.yml` hat die Defaults
`MEMORY_LIMIT=5g` / `MEMSWAP_LIMIT=9g` (Owner-Entscheidung 2026-10-21), der
Live-Container `code-dev` läuft aber mit **7g/12g**. Der Widerspruch ist
**nicht entschieden**; `remote/deploy.sh` bricht bei Abweichung ab, damit er
nicht still durch einen Deploy entschieden wird. Stand:
[`agents.todo.md`](agents.todo.md).

## Offline-Seite aktualisieren

```bash
./remote/sync-web.sh --dry-run   # zuerst: nur anzeigen
./remote/sync-web.sh             # rsync/ssh, sofort live
```

Quelle ist `remote/web/`; Ziel ist
`${SYNC_SITES_ROOT}/${SYNC_SITE_DIR}/` (Default
`/home/webadmin/websites/code.all-the.rest/`, im caddy-Container
`/srv/websites`). Der Publish ist sofort produktiv — Review vor dem Sync.
Der VHost liegt im Nachbar-Repo `../caddyfile` (`conf/50-remote-code.caddy`);
dort nach einer Fragment-Änderung `./sync.sh` (validate + reload) ausführen.
`remote/sync-web.sh` braucht GNU-rsync (`brew install rsync`; macOS-`rsync` ist
openrsync) und bricht vor `--delete` ab, wenn im Ziel etwas liegt, das nicht
`*.html` ist. Die Host-`.env` wird davon nicht berührt.

## Passwörter & Caddy-Basic (Handarbeit)

```bash
openssl rand -base64 24                                  # → OPENCODE_PASSWORD (Host-.env)
printf 'opencode:%s' "$OPENCODE_PASSWORD" | base64      # → __OPENCODE_BASIC__
```

- `OPENCODE_PASSWORD` ist das Serverpasswort in `code-dev`; Caddy injiziert es
  per `header_up Authorization` upstream — der Client sieht es nie.
- Die Client-Kennung liegt in Authentik: Browser-Session oder App-Passwort per
  Basic. `/api/*` wird dafür über `forward_auth` beim Outpost geprüft
  (`@api_auth`). Eine statische Edge-Kennung gibt es nicht mehr.
- Es gibt nur **einen** VHost zu pflegen; die Vorlage liegt in
  `remote/Caddyfile.fragment`.
- `CORS_ORIGIN` ist kein Passwort, sondern optionale PWA-Konfiguration
  (`ocweb.all-the.rest`) in der Host-`.env`.

Regeln und read-only-Verifikation: [`AGENTS.md`](AGENTS.md) §§2/4/6.
Hintergrund und Migrationsstand:
[`strato-vps#1`](https://github.com/reisi007/strato-vps/issues/1).

## Entfernt

Der Mac-SSH-Tunnel (Stack `opencode-tunnel`, `setup.sh`, `local/` mit
`start-tunnel.command`, LaunchAgent und Tunnel-Runtime) ist außer Betrieb und
aus dem Repo entfernt. `code.all-the.rest` ist kein Zugangsweg mehr; das
Verzeichnis bleibt nur noch als Quelle von `tunnel-down.html` für den
`remote-code`-VHost bestehen. Historische Plan- und Todo-Dokumente bleiben
unverändert als History.
