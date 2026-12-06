# Agents.todo.md

Offene, nicht triviale Punkte und Blockaden. Einträge werden erst nach einem
unabhängigen Review und erfolgreicher Verifikation entfernt.

> **Deploy-Historie:** Nur die *Deploy-Anweisungen* vor dem 2026-11-02
> beschreiben den früheren Portainer-Betrieb (UI-Deploy, Stack-Env-Paste,
> DB-Patch und Paste-spezifisches `$$`-Escaping). Diese Anweisungen sind
> **Historie und nicht mehr gültig**. Offene Sicherheits-, RAM- und
> Betriebspunkte in älteren Abschnitten bleiben unverändert offen und werden
> durch diesen Hinweis nicht zu Historie erklärt.
> Für native Compose-`.env` gilt die Quote-Regel in `AGENTS.md` §2. Aktuell gilt
> der Abschnitt 2026-11-02 und `AGENTS.md` §1/§2: Push per `rsync`/`ssh` nach
> `/opt/stacks/<stack>/compose.yaml`, Env nur in der Host-`.env`.

## 2026-11-02

- [ ] **Offene Drift: `MEMORY_LIMIT`/`MEMSWAP_LIMIT` Repo 5g/9g vs. Live
  7g/12g — keine Entscheidung getroffen.** `remote/docker-compose.yml` hat die
  Defaults `MEMORY_LIMIT=5g` / `MEMSWAP_LIMIT=9g` (Owner-Entscheidung
  2026-10-21: 5 GiB RAM + 4 GiB Swap, Host schonen). Der Live-Container
  `code-dev` läuft am 2026-11-02 aber mit **7g/12g** (7 GiB RAM + 5 GiB Swap).
  **Nicht entschieden, Defaults nicht geändert.** Zu klären: Ist 7g/12g der
  gewollte Live-Stand (dann Host-`.env` und ggf. Defaults nachziehen) oder soll
  der Stack auf 5g/9g (dann Recreate mit Session-Verlust)? Jede Änderung
  braucht eine bewusste Owner-Entscheidung; die Doku hält beide Stände offen.
  Belege: `remote/README.md` („RAM- und Swap-Limits“), `remote/AGENTS.md` §9,
  `remote/docker-compose.yml` (Kommentarblock), `.env.example`.
  **Stand 2026-12-06:** `.env.example` nennt keine RAM-Werte mehr; Belege sind
  Compose-Default und Host-`.env`.

- [x] **Portainer-Exit: Doku und Deploy-Skripte im Repo vorbereitet.**
  Root-`README.md`, `AGENTS.md`, `local/README.md`, `local/AGENTS.md`,
  `remote/README.md`, `remote/AGENTS.md` und die Kommentare in den
  Compose-Dateien beschreiben jetzt den Zielzustand: Stack `opencode-tunnel`
  (`local/docker-compose.yml` → `/opt/stacks/opencode-tunnel/compose.yaml`,
  Container `code-auth`) und Stack `dev-vm` (`remote/docker-compose.yml` →
  `/opt/stacks/dev-vm/compose.yaml`, Container `code-dev`,
  `code-remote-dind`, `code-auth-remote`). `local/deploy.sh` und
  `remote/deploy.sh` übertragen jeweils nur die Compose-Datei: zuerst auf einen
  zufälligen `.compose.candidate.*`-Pfad, dann validieren und atomar als
  `compose.yaml` aktivieren. Bei fehlgeschlagenem `up` wird die vorige Datei aus
  `.compose.previous.*` wiederhergestellt. Kein Push und kein Host-Zugriff wurden
  im Rahmen der Vorbereitung ausgeführt.
  Keine Env-Übertragung: `/opt/stacks/<stack>/.env` ist `root:root 0600` und
  enthält die bisherigen Portainer-Stack-Env-Werte. Verzeichnisnamen bleiben
  exakt (Volume-Namespace `dev-vm_*`), `/opt/stacks` ist im Backup, Watchtower
  bleibt global konfiguriert (bestehende Labels unverändert). Migrationsstand:
  [`strato-vps#1`](https://github.com/reisi007/strato-vps/issues/1).

- [x] **Portainer-Purge und VHost-Bereinigung abgeschlossen (2026-11-02).**
  Container, Image, Volume, Update-Cron und Caddy-VHost sind entfernt; die
  laufenden Stacks kommen aus `/opt/stacks`. Die pCloud-Abgleich- und
  Restore-Verifikation ist weiterhin offen; ein eigener Tracker-Eintrag dafür
  steht noch aus.

## 2026-10-21

- [ ] **B2/B3 (Host-Eskalation) per Default praktisch AUS — Entscheidung des
  Eigentümers vom 2026-10-21.** Der RAM-Wächter hat zwei Trigger; die
  Host-Eskalation (B2 = Speicherfresser-Kinder beenden, B3 = PID 1 beenden →
  Container startet neu) ist ab jetzt per Default **praktisch aus** (Schwelle
  100 MB), **Trigger A** (cgroup-anon ≥ 85 %
  → SIGTERM an PID 1) bleibt unverändert aktiv. Begründung: der Host hat
  16 GB Swap und 7,47 GB RAM, das reicht; das Opfern von Builds und laufenden
  Sitzungen ist der falsche Handel. Umsetzung: der Default von
  `RAM_WATCHDOG_HOST_AVAILABLE_MB` im Skript geht von 1000 auf 100 MB
  (`remote/ram-watchdog.sh`), die Doku-Stellen in `remote/README.md`,
  `remote/AGENTS.md` und `remote/docker-compose.yml` sind nachgezogen. Der
  Codepfad B2/B3 ist unverändert und per ENV **schaerfbar**
  (`RAM_WATCHDOG_HOST_AVAILABLE_MB=…`; 1000 MB = der Stand vor dem 21.10., ein
  historischer Wert und keine Empfehlung — er loeste am 21.10. unter
  paralleler Build-Last aus, Builds werden dann unterbrochen).

  **Live-Hotfix am 2026-10-21 (~19:45):** Der alte Wächter-Prozess im
  laufenden Container wurde per SIGTERM beendet, ein neuer Wächter mit
  `RAM_WATCHDOG_HOST_AVAILABLE_MB=100` gestartet (Log jetzt zusätzlich in
  `/tmp/ram-watchdog.log` im Container). Bis dahin lief der Container noch mit
  dem alten Default 1000 MB (siehe den Eintrag „RAM-Wächter ist ausgerollt"
  weiter unten). **Dieser ENV-Hotfix überlebte keinen Container-Neustart** —
  `entrypoint.sh` startet den Wächter bei JEDEM Container-Start neu
  (`docker restart` genauso wie ein Recreate), solange das deployed Image den
  alten Default 1000 MB hat, ist B nach jedem Neustart wieder scharf. Er
  steckt nur im Writable-Layer, nicht im Image.

  **Das ist am 2026-10-22 passiert:** Der Stack wurde um 06:44:53 UTC recreatet
  (damaliger Portainer-Deploy) — der ENV-Hotfix war damit weg, der Entrypoint startete
  den Wächter aus dem ALTEN Image mit Default 1000 MB (Startzeile im
  Container-Log: „Host-Mindest-RAM 1000 MB"). Der Deploy hat **kein neues
  Image gezogen** (siehe Rollout unten). **Stand 2026-10-22 ~11:00:**
  `/usr/local/bin/ram-watchdog.sh` im laufenden Container auf die Repo-Fassung
  gepatcht (Writable-Layer, `md5 42a441e3…` = Repo-HEAD) und den Wächterprozess
  neu gestartet — Startzeile jetzt „Host-Mindest-RAM 100 MB", und zwar **ohne**
  ENV-Override, weil der Default 100 jetzt im Skript selbst steht. Damit
  übersteht der Zustand auch `docker restart` (der Writable-Layer bleibt).
  **Ein Recreate verwirft den Writable-Layer** → zurück auf 1000 MB, bis das
  neue Image deployed ist.

  **Was der Wächter am 2026-10-21 angerichtet hat:** 15:31 B2 (TERM an einen
  `tsc` mit 951 MB anon), 15:32 B2 (TERM an einen `tsc` mit 1,33 GB anon),
  15:32:06 B3 (SIGTERM an PID 1 → Container-Neustart → **Sitzung weg**).
  `MemAvailable` lag in diesem Moment bei 623–914 MB, also unter der alten
  Schwelle von 1000 MB — das war kein Messfehler, sondern eine zu niedrige
  Schwelle.

  **Offen: Rollout.** Repo-Commit → CI baut das Image (Path-Filter
  `remote/ram-watchdog.sh`) → danach `remote/deploy.sh` (seit dem
  Portainer-Exit 2026-11-02). Der frühere Weg — Repo-Compose und
  `.env.production` als Portainer-Stack-Environment — ist **Historie** und
  nicht mehr gültig. Erst nach dem Rollout gilt der Default aus dem Skript
  dauerhaft.

  **Der Deploy zieht das Image nicht von selbst (gemessen am 2026-10-22).**
  Der damalige Portainer-Deploy um 06:44:53 UTC recreatete den Container mit dem
  Image `sha256:77b72513c…` (created 2026-10-20 15:48) — auf dem VPS war als
  `:latest` noch das 43 h alte Image vom 20.10. lokal vorhanden, Portainer hat
  es wiederverwendet statt zu pullen. Ebenso war die **damalige Live-Compose-
  Datei** unverändert (Stand 2026-10-21 11:37, **0** Treffer `RAM_WATCHDOG`) und
  die Stack-Env ohne `MEMSWAP_LIMIT` → live 7g/12g. **Für einen Rollout also
  beides erledigen:** Image ziehen
  (`docker pull ghcr.io/reisi007/opencode-web-dev-baseline:latest` auf dem VPS)
  **und** `remote/deploy.sh` ausführen. Die `.env` bleibt auf
  dem Host. Sonst ist der Deploy ein No-op und der Wächter läuft weiter mit
  1000 MB.

  **Entscheidung des Eigentümers (2026-10-22, Historie):** `.env.production`
  blieb damals bei `MEMORY_LIMIT=7g` / `MEMSWAP_LIMIT=16g`; die expliziten
  Stack-Env-Werte überschrieben die Repo-Fallbacks 5g/9g. **Dieser Stand ist
  nicht der heutige:** die Datei existiert nicht mehr als Deploy-Quelle, und
  der Live-Container hat am 2026-11-02 **7g/12g**. Die Drift 5g/9g (Repo) vs.
  7g/12g (Live) ist offen — siehe Abschnitt 2026-11-02.

- [ ] **Doku in `remote/Dockerfile` und `remote/entrypoint.sh` nachziehen — sie
  behaupten noch eine aktive Host-Eskalation.** Beide Dateien schreiben, der
  RAM-Wächter schütze den Host mit Eskalation (erst die
  Speicherfresser-Kinder, dann PID 1). Per Default ist die Host-Eskalation
  B2/B3 aber praktisch aus (Schwelle 100 MB) — es wirkt nur Trigger A
  (geordneter Shutdown statt Kernel-OOM-Kill).
  **Zweite Falschaussage in denselben Dateien:** sie nennen den **Host-Swap**
  als Eskalationsgrund (`Dockerfile`: „MemAvailable des Hosts unter der
  Schwelle **oder der Host-Swap über seinem Schwellwert**. Dann Eskalation";
  `entrypoint.sh`: „(B) Host-Druck (MemAvailable / Swap-Füllstand) -> …
  Eskalation"). Im Skript ist der Swap ausdrücklich **nur eine Warnung** — die
  Eskalation hängt allein an MemAvailable.
  In der Fix-Runde vom 2026-10-21 waren beide Dateien ausdrücklich
  ausgenommen, deshalb stehen die alten Sätze noch. **Offen:** Text nachziehen
  und mit dem nächsten Image-Build veröffentlichen (der Kommentar steht so im
  aktuellen Image).

- [x] **RAM-Wächter ist ausgerollt — die Speichergrenzen des Containers passen
  aber nicht zum Repo-Stand.** Der Eigentümer hat den `code-dev`-Stack am
  2026-10-21 in Portainer neu deployed; der Container wurde dabei recreatet.
  **Historie:** Der heutige Live-Stand (2026-11-02) ist **7g/12g**; die
  Aussagen unten zu 5g/9g „in Betrieb“ gelten nicht mehr. Siehe 2026-11-02.
  **Vorher gemessen** (Container vor dem Recreate):
  `/usr/local/bin/ram-watchdog.sh` war **byte-identisch mit `HEAD~1`** der
  Repo-Version (`md5 65a5784462dea6df21fa5fb6d4c2ed39`) und **nicht** mit der
  neuen (`44eec8fc5dd8b32db4edb1d44009b924`); `memory.max` 7,0 GiB bei
  `memory.swap.max` 5,0 GiB (= `mem_limit: 7g`, `memswap_limit: 12g`).
  **Nachher gemessen:** Skript-Hash `44eec8fc…` (= HEAD), neuer
  Wächter-Prozess, `memory.current` 1,2 GiB. Die `RAM_WATCHDOG_*`-
  Stellschrauben sind weder im alten noch im neuen Container gesetzt (0
  Treffer in `/proc/1/environ`) — der neue Wächter lief deshalb mit seinen
  eigenen Defaults (Schwelle 85 %, Host-Auslöser 1000 MB, Container-Anteil
  50 %, `HOLD_COUNT` 3). Das ist so vorgesehen („LEER = Default"). **Seit dem
  Live-Hotfix vom 21.10. läuft er mit `RAM_WATCHDOG_HOST_AVAILABLE_MB=100`
  (siehe erster Eintrag oben).**

  **Der alte Wächter hat am 2026-10-21 erneut zugeschlagen.** `MemAvailable`
  fiel auf 795.636 kB, weil rund zehn `tsc --noEmit`-Läufe in
  `/projects/noema-wt/B*` liefen (die neun größten zusammen 4.776.644 kB RSS).
  Die alte Regel SIGTERMt in diesem Zustand **PID 1**
  (`memory.current` ≥ 90 %) — also den ganzen Container und **alle** Sessions
  darin. Gemessene Folge: laufende Verifikations-Sessions wurden mehrfach
  suspendiert, einmal mit 15,5 h Abstand. Die neue Version hätte in
  derselben Lage die Speicherfresser-**Kinder** beendet (B2, nach anon
  sortiert) und PID 1 erst bei ≥ 50 % Container-Anteil. Der Druck kam hier
  aus `code-dev` selbst — die noema-Worktrees laufen im Container — also der
  B3-Fall, aber erst **nach** dem Kinder-Schritt.

  **Offen: die Speichergrenzen.** Der recreatete Container hat `memory.max` =
  **5,0 GiB** und `memory.swap.max` = **4,0 GiB** (9 GiB gesamt). Das ist
  weder der Repo-Default (`7g` RAM, `16g` gesamt → 7 GiB / 9 GiB) noch der
  Vor-Stand (`7g`/`12g` → 7 GiB / 5 GiB). Der damalige Stack-Env enthielt also
  explizit `MEMORY_LIMIT=5g` und `MEMSWAP_LIMIT=9g` und überschreibt damit
  beide Compose-Defaults — genau der Fall, vor dem die Position vom
  2026-10-20 warnt („sonst wirkt die Maßnahme beim nächsten Paste
  stillschweigend nicht"). **Folge:** der RAM-Deckel ist 2 GiB kleiner (für
  den Host gut — 5 GiB statt 7 GiB gegen 7,47 GiB nutzbares Host-RAM), aber
  der Swap-Deckel des Containers ist 4 GiB statt der 9 GiB, die der Fix
  vorsah. **Entscheidung des Eigentümers nötig (damals):** ist `MEMSWAP_LIMIT=9g`
  Absicht (Host schonen, 4 GiB Swap reichen) oder soll der Stack-Env auf
  `16g`?

  **Entschieden am 2026-10-21 (Owner):** `MEMSWAP_LIMIT=9g` ist **Absicht** —
  der Host soll geschont werden, 4 GiB Swap reichen. Der **Gesamt-Deckel ist
  9 g** (5 GiB RAM + 4 GiB Swap), der damals seit dem Recreate vom 2026-10-21
  **gemessene** Stand. **Folge für den
  Compose-Fallback:** das Paar `MEMORY_LIMIT:-7g` / `MEMSWAP_LIMIT:-16g` wurde
  durch `MEMORY_LIMIT:-5g` / `MEMSWAP_LIMIT:-9g` **ersetzt** (nicht nur die
  eine Zahl). Grund ist die Kopplung: `MEMSWAP_LIMIT` ist der Gesamt-Deckel,
  der Swap-Deckel ist `memswap_limit − mem_limit` (remote/README.md,
  „RAM- und Swap-Limits"). Bei `MEMSWAP_LIMIT=9g` und `MEMORY_LIMIT=7g` wären
  es nur **2 GiB** Swap gewesen — weniger als die gemessene Reserve (4 GiB)
  und weniger als der bisherige Fallback (9 GiB). Mit 5g/9g ergibt sich
  **9g − 5g = 4 GiB Swap**, also exakt `.env.example` und exakt der damalige
  Stack-Env. **Damit stimmten die damaligen drei Belegungen überein:**
  Compose-Fallback, `.env.example` und Stack-Env lieferten alle 5 GiB RAM +
  4 GiB Swap (der Live-Stand ist heute 7g/12g, siehe 2026-11-02). **Wirkung:**
  eine Installation ohne Host-`.env` bekommt den Fallback mit 5 GiB
  Container-RAM statt
  7 GiB (2 GiB weniger RAM für den Container, mehr für den Host mit 7,47 GiB
  nutzbar); die Swap-Reserve bleibt bei 4 GiB. Die `DIND_*`-Werte (1g/2g) und
  die `RAM_WATCHDOG_*`-Schrauben bleiben unberührt. Umsetzung und Begründung:
  `remote/docker-compose.yml` (Kommentarblock + Defaults),
  `remote/README.md` (Abschnitt „RAM- und Swap-Limits"),
  `.env.example` (Kommentarblock; die Werte standen bereits auf 5g/9g).

## 2026-10-20

- [ ] **Host-Hänger am 2026-10-20, 16:05:52–16:08:36 CEST — die Ursache ist
  gefunden, das Rollout steht aus.** Zeitleiste (aus `/var/log/messages`,
  `/var/log/messages` überlebt, `journalctl` gab es noch nicht persistent):

  | Zeit | Ereignis |
  |---|---|
  | 12:00–16:05 | `ram-watchdog` meldet `code-dev` dauerhaft bei 75–79 % von 7 GiB |
  | 13:17:30 | Erste Auslösung (90 %) — opencode beendet, neu gestartet |
  | 15:57:59 | `idle-check: 7 aktive Session(s) → vertagt` |
  | 16:03:37–16:05:09 | Anstieg 82 % → 88 % |
  | **16:05:20** | **AUSLOESER 93 %** (7.042.101.248 / 7.516.192.768 B) → SIGTERM an PID 1 |
  | 16:05:24 | Cron `ocgo-price-tracker` → **HTTP 502** (erster Fehler in der ganzen Historie) |
  | 16:05:51–52 | dockerd: `timed out starting health check` (code-dev, countdown, portal_db), `copy stream failed: reading from a closed fifo`, containerd `ttrpc: received message on inactive stream` |
  | 16:06:09 | Watchdog eskaliert auf SIGKILL — die Logzeile landet erst 16:07:21 (**72 s zu spät**), `monitor: time jump detected (slept 32s)` |
  | 16:05:52 → 16:08:36 | **Totalausfall, 2 min 44 s Stille** |
  | 16:08:36 | Hart-Reset (kein `shutdown system down` in wtmp, keine geordnete systemd-Abmeldung) |

  **Ursache:** `code-dev` hatte `mem_limit: 7g` bei **7,47 GiB** nutzbarem
  Host-RAM. Der Wächter löste bei 90 % von 7 GiB = **6,3 GiB** aus — der Host
  war da bereits überzeichnet (7 + 1 + 0,9 + 0,7 = 9,6 GiB). Die Rettung kam zu
  spät. Zusätzlich: der Wächter maß `memory.current` (mit Page-Cache), und
  `vm.swappiness=10` sorgte dafür, dass der Swapfile **nie** benutzt wurde
  (`SwapFree` = volle 10 GB beim Crash). **kdump war armed und hat NICHT
  ausgelöst → es gab keinen Kernel-Panic, der Host ist wirklich eingefroren
  und wurde extern zurückgesetzt.**

  **Maßnahmen (Host, sofort umgesetzt — historischer Weg, nicht mehr gültig):**
  `memswap_limit` 12g → 16g in
  `remote/docker-compose.yml` **und in `remote/.env.production`** (die
  damalige Paste-Vorlage setzte `MEMSWAP_LIMIT=12g` explizit — der Compose-
  Default `:-16g` greift nur, wenn der Key in der Stack-Env **fehlt**; ohne die
  Vorlage-Änderung wirkte die Maßnahme beim nächsten Paste stillschweigend
  nicht); `vm.swappiness` 10 → 60 in `/etc/sysctl.conf`; `/swapfile` 10 GB →
  16 GB (fstab unverändert, übersteht den Reboot); `journald` auf
  `Storage=persistent` (`/var/log/journal`, 8,1 MB) — damit gibt es beim
  nächsten Mal endlich Kernel-Daten; `kdump` geprüft (armt, OK).

  **Maßnahme (Repo, umgesetzt):** `remote/ram-watchdog.sh` neu — zwei Trigger
  statt einem: (A) `anon + slab_unreclaimable` ≥ 85 % von `memory.max` →
  SIGTERM an PID 1 (geordneter Shutdown statt abrupter Kernel-Kill); (B)
  **Host**-Druck (`MemAvailable` < 1000 MB, aus `/proc/meminfo`, das im
  Container die Host-Werte zeigt) → Eskalationsleiter: erst Speicherfresser-
  Kinder beenden (**nach anon sortiert** — Private_Dirty, nicht RSS; die
  CodeGraph-Server haben 660 MB RSS bei nur 294 MB anon), die größten zuerst
  bis 300 MB Zielsumme, erst als letzte Maßnahme PID 1.
  **B3 nur, wenn code-dev auch schuld ist** (≥ 50 % des Host-Verbrauchs) —
  bei Fremddruck (dind, Portal-Stack) hilft ein Container-Neustart nichts und
  würde nur die Sitzung vernichten. Dazu `HOLD_COUNT`=3 (Druck muss anhalten)
  und `STARTUP_GRACE_S`=180 s (nichts direkt nach einem Container-Neustart).
  Der **Host-Swap ist Warnung, kein Eskalationsgrund** — mit `swappiness=60`
  und 9 GiB Swap-Deckel ist ein Füllstand von mehreren GB der Normalzustand
  (live im Incident: 6,3 GB Swap bei 783 MB MemAvailable).

  **ACHTUNG, bis zum Rollout läuft der ALTE Wächter weiter** — 90 % auf
  `memory.current`, also genau der Auslöser vom 20.10. Der Rollout ist damit
  nicht nur ein Feature, sondern die Behebung des aktiven Risikofaktors.
  **Bekannt: der alte Wächter hat am 20.10. dreimal ausgelöst** (13:17:30
  CEST 90 %, 16:05:20 93 %, 17:19:37 95 %) — jedes Mal SIGTERM an PID 1,
  jedes Mal eine gerissene Sitzung, beim letzten Mal einen Container-Neustart
  (`RestartCount` 2) acht Minuten nach dem Commit.

  **Verifikation (2026-10-20):** alle Codepfade gegen **Dummy-Prozesse** in
  einem **Wegwerf-Container** verifiziert (dort ist PID 1 ein `sleep` mit
  gefälschtem argv[0]), nie gegen das echte PID 1: Container-Trigger,
  Host-Trigger mit Eskalationsleiter, HOLD_COUNT (`1/3` → `2/3` → `3/3`),
  Startup-Grace (keine Eskalation), Greedy-Kill (nur der größte bekam TERM,
  die beiden kleineren blieben am Leben).

  **Offen: Rollout (Deploy-Weg seit 2026-11-02: `remote/deploy.sh`).** Der
  Wächter liegt per `COPY` im Image → die Änderung braucht einen Image-Build.
  Weg: `remote/ram-watchdog.sh` + `remote/Dockerfile` + `remote/entrypoint.sh`
  nach `main` pushen → CI (`.github/workflows/build-baseline.yml`, läuft bei
  Push auf `main` mit Path-Filter auf `remote/ram-watchdog.sh`) baut und pusht
  `ghcr.io/reisi007/opencode-web-dev-baseline:latest` → `remote/deploy.sh`
  ausführen. **Der frühere Zwei-Dateien-Weg ist Historie:** damals musste die
  Compose-Datei in den Portainer-Web-Editor und `remote/.env.production` als
  Stack Environment eingefügt werden, sonst kam der alte `MEMSWAP_LIMIT=12g`
  zurück. Heute wird nur `compose.yaml` gepusht; die Env steht ausschließlich
  in `/opt/stacks/dev-vm/.env`.
  **watchtower nimmt `code-dev` nicht an**
  (Entscheidung vom 2026-09-30, Label `com.centurylinklabs.watchtower.enable=false`)
  — das Image zieht also der Deploy bzw. ein bewusster `docker pull`.
  **Achtung: das Recreate beendet die laufenden Sessions im Container.** Erst
  rollen, wenn keine Arbeit offen ist.

- [x] **Zwei eigene Testläufe haben die laufende Instanz beschädigt
  (2026-10-20) — beides behoben, aber der Schaden ist dokumentationspflichtig.**
  **Vorfall 1:** beim Verifizieren der Wächter-Stufe B2 habe ich im Test das
  Kind-Matching **nicht** neutralisiert. Ergebnis: alle 4 CodeGraph-Server und
  alle 4 Bridges im Container wurden beendet. **Vorfall 2:** ein späterer
  Testlauf sollte PID 1 durch eine Dummy-PID ersetzen; das `sed`-Muster griff
  aber nicht (Einrückung), der Wächter fand das **echte** PID 1 und schickte
  **SIGTERM an den laufenden opencode** → Container-Neustart
  (`RestartCount` 1, 16:57:19). Beide Vorfälle passierten **im
  Produktions-Container** — das war der Fehler.
  **Schaden und Reparatur:** opencode selbst wurde neu gestartet (nur der
  Serverprozess, die Session-Daten in den Volumes `opencode-data/-config/-state`
  sind unbeschädigt). Durch den Neustart hat opencode die **4 CodeGraph-
  MCP-Server neu gespawnt** — der Schaden aus Vorfall 1 ist damit **behoben**
  (9 codegraph-Prozesse, 0 Zombies, geprüft 16:58). Vorfall 2 hat die gerade
  laufende Agent-Arbeit im Container beendet (die `gh`-Aufrufe waren danach
  weg).
  **Regel, jetzt im Repo verankert:** **Trigger-Tests laufen ausschließlich in
  einem Wegwerf-Container**, in dem PID 1 ein `sleep` mit gefälschtem argv[0]
  ist (`exec -a "opencode serve ..."`). Im Produktions-Container wird **nie**
  getestet. Damit ist auch das `sed`-Patching der Match-Liste überflüssig.
  Das Repo, in dem der Test lief, ist weg — die Regel steht in
  `remote/README.md` und `remote/AGENTS.md` §9.

- [ ] **B2 erzeugt Zombies (2026-10-20) — die Rechnung ist falsch.** B2 beendet
  die Speicherfresser-Kinder per SIGTERM/SIGKILL. `opencode serve` reapt seine
  MCP-Kinder nicht, die bleiben als `<defunct>` liegen (im **Host**-PID-Namespace
  sichtbar, im Container-Namespace meldet `ps` 0 Zombies — genau das bekannte
  Problem aus dem 2026-10-02-Eintrag). Ein Zombie haelt keinen Speicher, kostet
  aber einen PID-Slot und **verwirrt den Wächter**: `kill -0` auf einen Zombie
  liefert Erfolg, die Grace-Schleife wartete deshalb immer die vollen 15 s und
  logte danach ein wirkungsloses „PID X lebt noch — KILL". Der Wächter prüft
  den Prozesszustand inzwischen selbst (`/proc/PID/stat`, Feld 3 == `Z` →
  gilt als tot) — **die Zombies selbst bleiben aber liegen**, weil nur
  opencode sie reappen kann. Kein Cleanup im Entrypoint hilft (sie entstehen
  im PID-Namespace des Wirts, nicht im des Containers).

- [ ] **CodeGraph: gemessen, aber nicht zu ersetzen (2026-10-20).** Antwort
  auf die Frage, ob man es weglassen soll: **nein.** Live gemessen
  (`smaps_rollup`): CodeGraph gesamt 660 MB RSS, davon aber nur **294 MB anon**
  (Rest = mmap'd SQLite-Index + Node-Binary = reclaimbarer Page-Cache);
  `opencode serve` selbst ist mit **426 MB anon** der größere Posten. Pro
  gleichzeitiger Session kostet CodeGraph ~74 MB anon (bei 7 Sessions ~515 MB).
  Die CLI-Alternative ist **schlechter**: `codegraph explore` per CLI peakt bei
  **276 MB** pro Aufruf (1,2 s), ein kompletter MCP-Server kostet dauerhaft
  164 MB. Und `codegraph serve` **ohne** `--mcp` startet **keinen**
  HTTP-Server (nur stdio) — ein geteilter Daemon für alle Sessions gibt es in
  v1.6.2 nicht. Offen bleibt nur die **Session-Hygiene**: 7 gleichzeitige
  Sessions sind der eigentliche Multiplikator.

## 2026-10-16

- [x] **Lokaler RAM-Waechter: Schwelle 2 GiB -> 4 GiB (Entscheidung des
  Menschen), per `WATCHDOG_MAX_RSS_MIB` uebersteuerbar.** Anlass war die
  Beobachtung "die Session wird sehr oft neu gestartet" — die Ursache steht im
  Log: der lokale Waechter (`local/run.sh`) hat am selben Tag **15x** zwischen
  12:56 und 14:04 zugeschlagen (2051-2543 MiB RSS), jedes Mal `serve --service`,
  das Server-Kind der laufenden TUI — **nie** der superviste `:8080`-Serve
  (PID 20243, stabil ~500 MiB, Kind von `run.sh`). Neu gestartet hat den Prozess
  die TUI, nicht der Waechter (die Logzeile sagt "manueller Neustart noetig",
  Sekunden spaeter stand trotzdem eine neue PID). Entscheidung: Default
  **4096 MiB im Skript** (einzige Quelle der Wahrheit), `WATCHDOG_MAX_RSS_MIB`
  **auskommentiert** in `.env.example` als bewusster Override — eine aktive
  Zeile in `.env` waere der stille Drift aus `remote/AGENTS.md` §9
  („Env-Aenderungen: nur die Host-`.env`“).
  Dazu Untergrenze 256 MiB und fuehrende Nullen entschaerft (`10#`, "08" waere
  sonst oktal und reisst unter `set -e` den ganzen Start mit). Umgesetzt in
  `local/run.sh`, dokumentiert in `local/AGENTS.md` §4 (inkl. der Widerlegung
  meiner ersten Fassung "2 GiB hat nie ausgeloest") und §6. Live verifiziert:
  `launchctl kickstart -k gui/$(id -u)/com.code-tunnel` am 2026-10-16 14:10 →
  Log "watchdog: aktiv (Schwelle 4096 MiB)", Tunnel danach aktiv.
- [ ] **OFFEN: haelt `serve --service` unter 4 GiB?** Gemessen ist nur, dass es
  unter 2 GiB nicht zur Ruhe kommt (frisch respawnt: 1871 MiB nach 5 min). Der
  Waechter wird also seltener feuern — ob die Churn aufhoert, ist offen. Nach-
  messen ueber 1-2 h: `ps -o rss=` des TUI-Kinds gegen die Kill-Zeilen in
  `/tmp/code-tunnel.log`. Reisst es wieder, ist nicht "die Zahl zu klein",
  sondern ein Wachstum im Kind (dann melden, nicht weiter hochdrehen — §6).
  **Obsolete (2026-12-06):** Mac-Tunnel/`local/` entfernt, kein Nachmessen mehr.

## 2026-10-15

## 2026-10-10

- [ ] **HF-Zugang in `code-dev`: Live-Hotfix erledigt, Repo-Seite angepasst,
  Deploy fehlt (Entscheidung 2026-10-10).** Gewuenscht war `hf login` im
  Dev-Container auf dem Remote-VPS. **Live ohne Neustart erledigt:**
  `huggingface_hub[cli]` 2.2.0 per `pip --break-system-packages` in `code-dev`
  installiert, Token als `reisi007` hinterlegt — `hf auth whoami` =
  `reisi007`, `hf download` eines kleinen Testfiles erfolgreich.
  **Haelt nur bis zum naechsten Recreate:** beides liegt im Writable-Layer, und
  `~/.cache` ist kein Volume (`remote/AGENTS.md` §16). Repo angepasst:
  `remote/Dockerfile` (CLI ins Image), `remote/docker-compose.yml`
  (`HF_TOKEN=${HF_TOKEN}`, dokumentiert im Kopf), Host-`.env`
  (`HF_TOKEN=…`, `/opt/stacks/dev-vm/.env`, gitignored), Regel in
  `remote/AGENTS.md` §20.
- [ ] **HF-Deploy ausstehend (jetzt via `remote/deploy.sh`).**
  `HF_TOKEN` muss in `/opt/stacks/dev-vm/.env` stehen (`root:root 0600`); es
  gibt keine Portainer-DB und keinen UI-Paste mehr (§17 ist entfallen).
  `remote/deploy.sh` pusht die Compose-Datei mit dem `HF_TOKEN`-Mapping. Die
  `hf`-CLI braucht danach keinen manuellen Rebuild: `build-baseline.yml` baut
  auf Push von `remote/Dockerfile` automatisch neu (und taeglich per cron). Ein
  Recreate ohne den Key in der Host-`.env` verliert `hf` und das Token wieder.
  `hf auth login` interaktiv im `docker exec` ist unbrauchbar (haengt,
  90-s-Timeout) — Weg in `remote/AGENTS.md` §20.

## 2026-10-09

## 2026-10-08

- [ ] **Verworfen (nicht nachtraeglich implementieren):** den opencode-Wert
  zusaetzlich als OR-Wert im `@api_ok` stehenlassen (Caddy kann `Authorization`
  mit mehreren Werten als OR — getestet). Der Nutzer wollte **ersetzen**,
  nicht ergaenzen.
- [ ] **`remote/Caddyfile.fragment` + `local/Caddyfile.fragment` driften vom
  Live-Stand (2026-10-08).** Sie dokumentieren noch `basic_auth` +
  `__OPENCODE_BASIC_HASH__` (bcrypt am Edge) und den opencode-Wert als
  Edge-Kennung; live ist die Edge-Kennung die Login-Kennung. Zu portieren,
  inkl. Platzhalter (`__OPENCODE_USER__`/`__OPENCODE_BASIC_HASH__` entfallen
  zugunsten eines Edge-Credential-Platzhalters).
  **Obsolete (2026-12-06) für `local/Caddyfile.fragment`:** mit `local/` entfernt;
  offen bleibt nur die live geführte Caddyfile in `../caddyfile`.
- [ ] **Ergaenzung zum Credential-Rotations-Ticket (2026-10-07,
  `caddyfile/Caddyfile` Heads 441/451/…):** der `@api_ok`-base64-Wert ist jetzt
  das reversible base64 der **Login-Kennung** — dasselbe History-Rewrite-Ticket
  deckt ihn mit ab.
## 2026-10-07

- [x] **Entfällt mit dem Portainer-Exit (2026-11-02): Portainer-DB-Patch.**
  Der frühere Patch (neuer Env-Key aus einem SSH-Deploy, Schema §17.4) war nur
  nötig, weil die Portainer-DB die Stack-Env hielt. Heute ist
  `/opt/stacks/dev-vm/.env` die einzige Env-Quelle; neue Keys werden dort
  gepflegt und per `remote/deploy.sh` angewendet. Keine DB, kein UI-Paste.
- [ ] **`Access-Control-Allow-Origin`/`-Allow-Credentials` auf der echten
  authentifizierten Response ist unbewiesen.** Der 302-Preflight ist gemessen,
  die Header einer eingeloggen Response nicht — braucht eine Session
  (DevTools oder `curl` mit Cookie). **Nichts** ueber die `--cors`-Interna
  behaupten, `serve --help` schweigt dazu. Ergaenzung zu §19 „Offen":
  ```sh
  curl -sS -b 'auth=<HMAC-Cookie>' -H 'Origin: https://ocweb.all-the.rest' \
    https://remote-code.all-the.rest/api/info | grep -i access-control
  ```
- [ ] **`Allow-Headers`-Liste ist geraten** (`Authorization, Content-Type`).
  Aus dem echten `Access-Control-Request-Headers` ableiten (DevTools-Netz-Tab
  der PWA). Fehlt dort ein Header, faellt der Preflight trotz korrektem ACAO
  durch. Als Kommentar in beiden `@options`-Bloecken notiert.
- [ ] **Lokaler Weg braucht noch einen `serve`-Neustart**, damit `run.sh` das
  `--cors` an den laufenden Prozess haengt (`local/run.sh:117` baut die
  Kommandozeile, der CORS-Append steht in Z. 118-132; wirkt erst beim
  naechsten Start durch). Der `CORS_ORIGIN`-Key selbst ist lokal in `.env`
  gesetzt, der Remote-Key gehoert in `/opt/stacks/dev-vm/.env` (kein
  DB-Patch mehr).
  **Obsolete (2026-12-06):** lokaler `run.sh`-Pfad entfernt; `CORS_ORIGIN` nur
  noch in der Host-`.env` des `dev-vm`-Stacks.
- [ ] **Echte Basic-Credentials in `caddyfile/Caddyfile` (Heads 441/451/562/573,
  vorbestehend, nicht aus einem Task-Diff).** Entscheidung 2026-10-07:
  **Später** — eigenes Ticket: rotieren (beide Wege + Host-`.env` + `.env`) und
  History-Rewrite, sonst liegen die Klartext-Credentials dauerhaft in der
  Git-Historie. Fund aus Caddy-Verify N7, dort nicht angefasst.
  **Nur noch remote (2026-12-06):** kein "beide Wege" mehr — ein VHost in
  `../caddyfile` und die Host-`.env` von `dev-vm`.

## 2026-10-02

- [ ] **Trigger-Tests IMMER gegen einen Dummy-Prozess, nie gegen PID 1.**
  Am 2026-10-02 bei der Verifikation des neuen `ram-watchdog.sh` gescheitert:
  Der Wächter war bereits gegen einen Dummy-Prozess (`trap "" TERM`, also ein
  Prozess, der SIGTERM ignoriert) erfolgreich geprüft — beide Stufen, sauberer
  Shutdown und Eskalation auf SIGKILL. Für den letzten Test wurde die Schwelle
  trotzdem auf 74 % gesetzt (real 75 %), um das Auslösen gegen die **echte**
  cgroup zu zeigen. Der Wächter unterscheidet nicht zwischen „ich teste das"
  und „das ist echt" — er hat `opencode serve` terminiert, `restart: unless-
  stopped` hat neu gestartet, `RestartCount` 2 → 3. **Die laufende Session
  war weg.** Das war genau die Klasse aller Abstürze, gegen die der Wächter
  gebaut wird, ausgelöst durch die eigene Verifikation.

  **Regel:** Ein Test, der `kill`/SIGTERM/SIGKILL oder einen Neustart auslösen
  kann, läuft gegen `sleep`/`trap`-Dummys. Für den Triggernachweis gegen die
  echte cgroup genügt es, die *Auslösebedingung* zu zeigen (Log-Zeile mit den
  echten Byte-Werten) und den *Signalversand* am Dummy — beides zusammen, aber
  nie am echten PID 1. Ein echter Neustart braucht ein ausdrückliches Okay des
  Menschen, das nicht aus einem allgemeinen „verifiziere das" folgt.

- [ ] **Host-Budget ist rechnerlich weiterhin überzeichnet.** Nach der
  dind-Senkung (2,5g → 2g, 2026-10-02): code-dev 5g + dind 2g + Portal ~0,7g
  + OS ~0,7g = ~8,4 GB bei **7,47 GB** nutzbarem Host-RAM (8 GB minus OS/Docker)
  — also weiterhin ~0,9 GB zu viel. Die Senkung hat den Fehlbetrag von ~1,25 GB
  auf ~0,9 GB verkleinert, nicht behoben. Als Beleg, dass dind 2g sicher ist:
  `memory.peak` 419012608 (400 MB), `memory.current` 332775424 (317 MB) = 8,65 %
  des alten Deckels; nach dem Neustart peak 93 MB, `oom_kill 0`.
  **STAND 2026-10-20:** Der Deckel ist weiter gewachsen (code-dev 5g → 7g am
  2026-10-07, dind 2g → 1g), der Fehlbetrag ist damit von ~0,9 GB auf **~2,1 GB**
  gewachsen (7 + 1 + 0,9 + 0,7 = 9,6 GB bei 7,47 GB) — und genau das ist am
  2026-10-20 in den Host-Hänger gelaufen (16:05:52, 2 min 44 s Totalausfall).
  **Entscheidung des Menschen (2026-10-20):** der RAM-Deckel bleibt bei 7g
  ("die Dev Tools darin brauchen leider den ram"); die Differenz wird über
  **Swap** ausgeglichen (memswap_limit 16g, swappiness 60, Swapfile 16 GB) und
  über den **host-schützenden Wächter** abgefangen. Strukturell bleibt der
  Punkt damit **offen**: überzeichnetes RAM-Budget auf einem 8-GB-Host, mit
  Swap als Puffer. Einzige strukturelle Lösung bleibt mehr Host-RAM
  (16 GB+).

  **Aktualisiert 2026-11-05 (Issue #2):** dind ist nach erneuten OOMs wieder
  auf 2g RAM + 2g Swap (4g gesamt) angehoben; der Compose-Default ist jetzt
  fest 2g/4g. Damit liegen die Cap-Summen bei Repo-Fallback
  `code-dev 5g + dind 2g + Portal 0,9g + OS 0,7g = 8,6 GiB` (ca. 1,1 GiB
  über 7,47 GiB nutzbarem Host-RAM) und mit dem Live-`code-dev`-Limit
  `7g + 2g + 0,9g + 0,7g = 10,6 GiB` (ca. 3,1 GiB darüber). Das sind
  Obergrenzen, nicht die aktuelle Nutzung; die Host-16-GB-Swapdatei bleibt
  Puffer, keine zusätzliche RAM-Kapazität. Deploy, Entfernung der bisherigen
  Host-`.env`-Overrides und Guard-Installation sind in Issue #2 getrackt.

- [ ] **Zwei OOM-Kills am 2026-10-02, einer davon hat die Session gerissen.**
  Live aus `dmesg`:
  ```
  13:11:22  Killed process 362704 (rustc)     anon-rss 977308 kB
  13:21:33  Killed process 36964  (opencode)  anon-rss 427112 kB   ← PID 1
  ```
  Wichtig für die Bewertung: der zweite Kill war **korrektes OOM-Verhalten**,
  kein Fehlgriff. Um 13:21 war der `rustc` aus 13:11 längst tot, `opencode`
  war mit 427 MB schlicht der größte Prozess im cgroup. Die oft wiederholte
  Erzählung „der Kernel killt immer den Falschen" trifft auf *diesen* Kill
  nicht zu — er ist die Begründung dafür, dass `code-dev` den 5-g-Deckel
  braucht, und nicht mehr. **Verworfen: `oom_score_adj = -500` auf PID 1.**
  Zwei Gründe, beide gemessen: (a) der Wert wird an die Kinder vererbt, alle
  wären dann gleich geschützt und die Schutzwirkung entfällt; (b) er braucht
  `CAP_SYS_RESOURCE`, die der Container bewusst nicht hat (`CapEff: 0`). Ein
  Schreibversuch auf `oom_score_adj` scheitert im Container an uid 1000 ohne
  Capability. Der Wächter umgeht beides, weil er Signale statt Capabilities
  nutzt.

- [ ] **34 Zombie-Prozesse unter `opencode serve`, sichtbar nur auf dem HOST.**
  `chrome-headless` und `MainThread` als `<defunct>`, Parent ist `opencode
  serve` (PID 1), älteste 12169 s. Im **Container**-Namespace meldet `ps`
  **0 Zombies** — sie existieren nur im PID-Namespace des Wirts. Ein
  Zombie-Cleanup im Entrypoint ist damit wirkungslos; aufräumen kann nur, wer
  sie erzeugt hat, also opencode selbst bei einem sauberen Neustart.
  Speicher geben sie frei (Zombies sind nur Exit-Status-Einträge), sie kosten
  einen PID-Slot; `pid_max` ist 4194304, aktuell 60 PIDs im Container.
  **Ursache unbekannt** — die chrome-headless-Kinder sind nicht im Log
  identifiziert. Nicht verfolgt.

## 2026-09-29

- [ ] **`--accept-dns=false` sitzt nur an `tailscale up`, nicht am
  `tailscaled`-Aufruf** (2026-09-29, gefunden beim Review der Commits).
  `remote/AGENTS.md` §15.2 formuliert die Regel strenger als der Code es tut:
  `entrypoint.sh` startet `tailscaled --tun=userspace-networking --statedir=…
  --socket=…` **ohne** `--accept-dns=false`; das Flag steht erst an
  `ts up --authkey=… --accept-dns=false`. Im Erstlauf-Fenster — Daemon laeuft,
  `up` folgt Sekunden spaeter — ist die DNS-Vorliebe also noch nicht
  persistiert. **Warum es live nicht auffiel:** der Userspace-Netzstack fasst
  DNS gar nicht an, und `/etc/resolv.conf` blieb unveraendert (Docker-DNS
  `127.0.0.11` hat weiter funktioniert, `opencode serve` startete normal).
  **Offen, weil ungetestet, ob es je auffaellt.** **Zu tun:** das Flag
  zusaetzlich an den `tailscaled`-Aufruf haengen, damit §15.2 wortgleich gilt.
  Einzeiler, aber nicht von mir geaendert — dafuer braucht es eine Messung, die
  `resolv.conf` im Container tatsaechlich beobachtet.
- [ ] **Tailscale-/Tailnet-Weg live noch nicht verifiziert** (2026-09-29, Stand aus
  `remote/AGENTS.md` §15). Der Userspace-Modus und die Erreichbarkeit von
  `code-dev` ueber die Tailnet-IP sind beschrieben, aber noch nicht von einem
  echten Client aus belegt. Zu zeigen: `code-dev` per 100.x-Adresse erreichbar,
  ein lokal gestarteter Dev-Server (`pnpm dev`/`vite`) von Mac/Handy aus sichtbar,
  und dass `/etc/resolv.conf` dabei unveraendert bleibt (§15.2).
- [x] **Entfällt mit dem Portainer-Exit (2026-11-02): UI-Deploy/DB-Patch für
  `compose/49`.** Der frühere Befund (kein `FileContent`, `ProjectPath=
  /data/compose/49`, Stack-Env in der BoltDB) ist reine Historie. Heute kommt
  die Compose-Datei aus dem Repo nach `/opt/stacks/dev-vm/compose.yaml`, die
  Env aus `/opt/stacks/dev-vm/.env`; es gibt keinen Web-Editor und keine
  `stack.env`. Die Messdetails bleiben in der Git-Historie; der Migrationsstand
  ist in [`strato-vps#1`](https://github.com/reisi007/strato-vps/issues/1)
  getrackt.
- [ ] **Boot-Schutz für den Loop fehlt (offener Single Point of Failure)** —
  `/srv/dev-projects` ist die **einzige** Kopie der Projekte. Faellt der Mount
  beim Boot aus, startet `code-dev` mit leerem `/projects`, und `gh repo clone`
  holt nur den Code zurueck — nicht `node_modules`, `.env`-Fragmente oder
  uncommittete Arbeit. Es gibt **keinen** Check, der das erkennt, bevor der
  Agent auf leerem Bestand arbeitet.
  **Zu entscheiden:** Pruefung in einem systemd-`ExecStartPre` auf `code-dev`
  (`findmnt /srv/dev-projects` als Abbruchbedingung) oder eine Warnung im
  `bootstrap.sh`-Ablauf. **Bewusst nicht erfunden** — der Cutover sollte nicht
  noch eine zweite, ungetestete Aenderung bekommen. Vor der Umsetzung klären,
  was im Fehlerfall passieren soll: Container hart stoppen oder mit leerem
  Bestand laufen lassen (im zweiten Fall ist die Warnung Pflicht, damit der
  Agent sie sieht).
  Geschlossen wird der Punkt erst, wenn ein **Reboot** des VPS gezeigt hat,
  dass der Mount sauber kommt — der bisherige Beweis ist nur `mount -a`.

## 2026-09-26

- [ ] **Host-Dienste im Container nutzbar machen (Publish, nicht Adressierung)** — durch
  `host-gateway` war nur die *Adressseite* gelöst; die ist inzwischen wieder weg (voriger
  Eintrag), sie ist also **nicht** gelöst und soll auch nicht gelöst werden — `code-dev` hat
  bewusst keinen Host-Zugriff. Die konkret scheiternden Ports
  (Meilisearch 7701, Mailpit 8025/1025, 5432/3306, LM Studio 1234, Astro 4321) sind auf dem VPS
  **nicht erreichbar**, weil dort kein Listener existiert: Loopback-Bind bzw. unveröffentlichte
  Ports. `portal_search` hängt mit `7700/tcp` unveröffentlicht in
  `portal-reisinger-pictures_portal_internal`. Nötig sind Publish auf `0.0.0.0` bzw. eine
  Bridge-IP-Bindung plus eine Config ohne harten `localhost`.
  Für den Alltag decken das die drei Regeln in `remote/README.md` das ab (Dev-Server in
  `code-dev`, Wegwerf-Container im DinD per Containername). Dieser Punkt ist damit nur noch
  relevant, wenn es **wirklich** um Prod-Dienste auf dem VPS geht — dann als Publish-
  Entscheidung pro Dienst, nicht als `extra_hosts`.
  - DIND-Falle (nicht live beobachtet, aus Netzraum-Logik): `docker run -p 127.0.0.1:X:Y` im
    Sidecar `code-remote-dind` bindet nur im DIND-Netzraum → von `code-dev` nie erreichbar.
    Solche Test-Container gehören per `--network` in ein geteiltes Netz und werden per
    Containername aufgelöst.
- [ ] **PTY-WebSocket-Upgrade live nachweisen (ezziger Rest aus `df9fe4d`)** — der
  klassische PTY-Pfad ist in Ordnung (`POST /api/pty` → 200, echter `bash -l` in
  `/projects`, Prozess beendet sich ohne TTY von selbst), aber der WebSocket liegt
  nicht dort. Zwei getrennte Systeme, was in den Strings leicht falsch gelesen wird:
  - `pty.*` (klassisch): `GET /api/pty` = Liste, `POST /api/pty` = anlegen,
    `GET /api/pty/{id}`. **Kein** WebSocket.
  - `experimental/persistent-pty`: `GET/POST /api/experimental/persistent-pty`,
    `/{id}`, `/{id}/connect-token`, `/{id}/connect` (das ist der WS-Pfad),
    `/{id}/snapshot`, `/handoff`, `/shutdown`.
  Ein Handshake auf `/{id}/connect` ohne Token liefert `400` — die Anfrage kommt also
  durch Caddy, `forward_auth` und bis zu opencode, es ist aber **kein** `101`.
  Ein echtes `101` braucht den persistent-pty-Lebenszyklus, und der wird
  agentseitig erzeugt (`persistentPty.connect` ist ein Permissions-Name, ein
  `POST` auf die Collection liefert `404`). Deshalb per HTTP nicht erreichbar.
  **Zu tun:** im Browser eine PTY oeffnen, in den DevTools den `101` samt
  `Sec-WebSocket-Accept` am Network-Tab gegen `remote-code` **und** `code` belegen.
  **Nur noch remote (2026-12-06):** `code`/Mac-Tunnel ist entfernt, nur noch
  `remote-code.all-the.rest` belegen.

- [ ] **Lokaler Tunnel: Supervision im Realbetrieb verifizieren** — `local/bootstrap.sh` richtet
  beim Start alles ein (autossh, bestehender Key `~/.ssh/id_rsa` via macOS-Keychain, LaunchAgent
  `com.code-tunnel` mit `RunAtLoad`+`KeepAlive`+`Umask 077`); `run.sh` gibt die TCP-Verbindung an
  autossh (`ControlMaster=no`) und räumt verwaiste Instanzen auf. Erledigt und verifiziert:
  Key-Umstellung (eine Passphrase-Eingabe, `BatchMode`+`UseKeychain` funktioniert ohne TTY, der
  kurzzeitig erzeugte dedizierte Key ist wieder gelöscht — lokal und in `authorized_keys`),
  Reconnect nach `kill -9` des ssh **mit** `id_rsa`, Neustart nach `kill -9` des `run.sh`
  (launchd in < 3 s), `bootstrap.sh` als No-op ohne Restart. Zwei Review-Runden mit
  DeepSeek 4.1 (Blocker, SOLLTE, KANN) sind eingearbeitet, Abschlussurteil
  "commit-fähig". Dazu am 2026-09-27: der Stopp-/Start-Zyklus über
  `local/stop-tunnel.command` (LaunchAgent gestoppt → `disabled`, dann
  `start-tunnel.command` → `print-disabled` meldet `enabled`, Agent geladen,
  `state = running`, Forward `LISTEN 172.18.0.1:18731`, `opencode serve` zurück auf
  `:8080`). **Offen:** ein echter Sleep/WLAN-Wechsel, ein Reboot (Login-Autostart)
  und der Fall, dass die Login-Keychain nach dem Login gesperrt bleibt (dann
  Restart-Schleife).
  **Obsolete (2026-12-06):** Mac-Tunnel und LaunchAgent entfernt; das ganze
  Ticket entfaellt mit der Deaktivierung des lokalen Weges.

## 2026-09-25

## Verworfen

Ansätze, die **bewusst zurückgezogen** wurden. Nicht erneut implementieren —
wenn sich die Voraussetzungen ändern, zuerst neu bewerten.

- **Die 1112 Zombies in `code-dev` per `docker restart code-dev` oder
  `kill -9 2099560` wegräumen** (2026-10-09, vom Agenten angeboten, vom Mensch
  abgelehnt mit „nichts tun, nur dokumentieren"). Begründung: **0 % CPU-Kosten**,
  `pid_max` 4.194.304 → 0,03 % belegt, also kein PID-Engpass; und der Preis war
  real — ein Restart kostet alle offenen Sessions auf Port 8080 (zu diesem
  Zeitpunkt 0 Verbindungen offen, aber das Leck steht in ~11 Std wieder auf
  demselben Stand), waehrend `kill -9` auf den Host-PID 2099560 den Container
  `exited` haengen laesst statt ihn neu zu starten. Nicht erneut anbieten, nur
  weil der Zombie-Zaehler gross aussieht — er ist ein Anzeiger, kein Crash.

- **Loopback-Image in einem Docker-Volume-Pfad mounten** (`3d3a046` vom
  2026-09-26, verworfen mit `c5d3c7b`). Damals
  `- /var/lib/docker/volumes/projects-50g-mnt:/projects`. Der Pfad unter
  `/var/lib/docker/volumes` kann von Docker als verwaist eingestuft und
  wegrationalisiert werden. **Die Lehre gilt fort** — deshalb seit 2026-09-29
  `/srv/dev-projects` als Bind-Mount. Was davon *nicht* ausgeräumt wurde: das
  Dateisystem-im-Dateisystem-Argument, der `fstab`-Zustand und die
  Pfad-Duplizierung zwischen `fstab` und Compose. Siehe `remote/AGENTS.md` §14.

- **50 GB statt 100 GB** (`c5d3c7b`, 2026-09-27). Zurückgedreht, weil der Loop
  in 98 % volllief und das Log-Limit aus `3d3a046` nicht griff — es wuchsen die
  Projekte selbst, nicht die Logs. Am 2026-09-29 mit 100 GB neu eingeführt.

- **`/srv/dev-100g.img` per UUID in `fstab` referenzieren.** Am 2026-09-29 live
  probiert und **gescheitert**: `mount -a` → `failed to setup loop device for
  /dev/loop0`. The UUID existiert erst nach `losetup`; zum Mount-Zeitpunkt
  findet `mount` sie nicht. Korrekt ist der Dateipfad als Quelle. Nicht erneut
  versuchen, das „aufzuräumen“.

- **Root-Dateisystem auf `vda` verkleinern, um Platz zu gewinnen** (2026-09-29,
  vom Menschen vorgeschlagen, vom Agenten live gemessen widerlegt). `vda4` ist
  XFS, und XFS hat keinen Shrink-Pfad; die Partition ist die letzte der
  GPT-Tabelle und trägt das Root-FS, also nicht unmountbar. **LVM löst das
  nicht** — es schichtet Blockdevices, es erzeugt keine Blöcke. Der einzige Weg
