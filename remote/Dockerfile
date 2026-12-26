FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PNPM_HOME=/usr/local/pnpm-global \
    PNPM_CONFIG_PM_ON_FAIL=ignore
# pmOnFail=ignore: Repo-Pins (packageManager/devEngines, z.B. pnpm@11) loesen
# nie einen Versionsswitch ins root-owned $PNPM_HOME aus (dev kann dort nicht
# schreiben). Image-pnpm (v12, per CI gepinnt) wird immer verwendet.
ENV PATH=${PNPM_HOME}/bin:${PATH}

# --- Basis + Repos (Node 26.x, PHP 8.5 via Sury, gh, Docker CLI) ---
# Versionen floaten bewusst: woechentlicher CI-Rebuild holt jeweils latest.
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl wget gnupg lsb-release apt-transport-https \
      git openssh-client unzip zip sudo nano \
      ripgrep fd-find sqlite3 \
 && rm -rf /var/lib/apt/lists/*

# Node.js 26.x (Nodesource, passend zu lokal v26.8.1) + pnpm (global, alle User)
RUN curl -fsSL https://deb.nodesource.com/setup_26.x | bash - \
 && apt-get install -y --no-install-recommends nodejs \
 && npm i -g npm@latest pnpm@latest \
 && mkdir -p "$PNPM_HOME" && chmod 755 "$PNPM_HOME" \
 && node --version && npm --version && pnpm --version \
 && rm -rf /var/lib/apt/lists/*

# PHP 8.5 (Sury). Bookworm hat kein PHP 8.5 von Haus aus.
RUN curl -fsSL https://packages.sury.org/php/apt.gpg -o /usr/share/keyrings/sury-php.gpg \
 && echo "deb [signed-by=/usr/share/keyrings/sury-php.gpg] https://packages.sury.org/php/ $(lsb_release -sc) main" \
      > /etc/apt/sources.list.d/sury-php.list \
 && apt-get update && apt-get install -y --no-install-recommends \
      php8.5-cli php8.5-common php8.5-curl php8.5-mbstring php8.5-xml \
      php8.5-zip php8.5-sqlite3 php8.5-mysql php8.5-pgsql php8.5-bcmath \
      php8.5-intl php8.5-readline \
      # kein php8.5-opcache: Sury liefert fuer 8.5 kein separates Paket (in 8.5 im Core)
 && php --version \
 && rm -rf /var/lib/apt/lists/*

# Composer v2 (latest zum Build-Zeitpunkt)
RUN curl -sS https://getcomposer.org/installer | php -- \
      --install-dir=/usr/local/bin --filename=composer \
 && composer --version

# GitHub CLI (offizielles apt-Repo, latest zum Build-Zeitpunkt)
RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
 && chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update && apt-get install -y --no-install-recommends gh \
 && gh --version \
 && rm -rf /var/lib/apt/lists/*

# Docker CLI (nur Client, Daemon kommt aus isoliertem dind-Sidecar)
RUN curl -fsSL https://download.docker.com/linux/debian/gpg \
      | gpg --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg \
 && chmod a+r /usr/share/keyrings/docker-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/debian $(lsb_release -cs) stable" \
      > /etc/apt/sources.list.d/docker.list \
 && apt-get update && apt-get install -y --no-install-recommends docker-ce-cli \
 && docker --version \
 && rm -rf /var/lib/apt/lists/*

# OpenCode 2 (Binary heisst opencode, v2-Linie).
# Doku: https://opencode.ai/v2/docs — offizielles Install-Skript.
# Nach /usr/local/bin (alle User via PATH), kein User-Setup noetig.
# OPENCODE_CACHEBUST als ARG davor: bustet den Docker-Layer-Cache gezielt,
# damit CI-Rebuilds wirklich das jeweils neueste Binary holen (ohne den ARG
# wuerde ein unveraenderter RUN-Befehl aus dem Build-Cache bedient und die
# alte opencode-Version ueberleben — relevant bei mehrmals taeglichen Releases).
ARG OPENCODE_CACHEBUST=0
RUN echo "opencode cachebust: $OPENCODE_CACHEBUST" \
 && curl -fsSL https://opencode.ai/v2/install | bash -s -- --no-modify-path \
 && mv /root/.opencode/bin/opencode /usr/local/bin/opencode \
 && ln -sf /usr/local/bin/opencode /usr/local/bin/opencode2 \
 && opencode --version

# Python + uv + markitdown (Office/PDF -> Markdown fuer LLMs).
# pipx mit globalem Home, damit alle User die Binaries sehen.
RUN apt-get update && apt-get install -y --no-install-recommends \
      python3 python3-pip python3-venv \
 && rm -rf /var/lib/apt/lists/* \
 && python3 --version \
 && curl -fsSL https://astral.sh/uv/install.sh | sh \
 && mv /root/.local/bin/uv /usr/local/bin/uv \
 && uv --version \
 && python3 -m pip install --break-system-packages --no-cache-dir pipx \
 && PIPX_HOME=/opt/pipx PIPX_BIN_DIR=/usr/local/bin pipx install 'markitdown[pdf,docx,pptx,xlsx,xls]' \
 && markitdown --version

# Hugging Face CLI (`hf`, Paket huggingface_hub[cli]) — Downloads aus dem Hub:
# Modelle, Tokenizer, Datasets. Kein Token-Store noetig: der Token kommt als
# Container-Env `HF_TOKEN` aus der Host-.env (siehe docker-compose.yml) und wird
# von huggingface_hub, `transformers` und `diffusers` OHNE `hf auth login`
# gelesen.
#
# Warum NICHT das pipx-Muster wie markitdown oben: pipx legt pro Tool ein
# eigenes Venv an und lohnt sich ab zwei, drei Paketen. huggingface_hub ist
# hier ein Einzelpaket — pip ins System-Python ist weniger bewegliche Teile und
# kein Nachteil, weil es keine konkurrierenden Versionen gibt.
#
# Version floatet bewusst mit dem CI-Rebuild: build-baseline.yml baut taeglich
# (cron 0 4 * * *) UND auf Push bei Aenderung an dieser Datei.
RUN python3 -m pip install --break-system-packages --no-cache-dir 'huggingface_hub[cli]' \
  && hf version

# --- Tailscale: privater Zugang zu lokal gestarteten Dev-Servern --------------
# Use case: ein in code-dev gestarteter Dev-Server (`pnpm dev`, `next dev`,
# `vite` …) ist ueber keinen anderen Weg erreichbar — code-dev hat bewusst
# keine veroeffentlichten Ports und kein extra_hosts (AGENTS.md §3). Der
# Userspace-Modus loest genau das: tailscaled leitet jede eingehende TCP-
# Verbindung auf die Tailnet-IP auf 127.0.0.1:<port> DIESES Containers weiter.
# Also jeder Port, auf dem hier etwas lauscht, ohne Port-Publishing.
#
# Bewusst Userspace und NICHT der TUN-Modus: userspace braucht kein
# /dev/net/tun, keine Capabilities (kein NET_ADMIN) und kein Root. Damit
# bleiben die Isolationsregeln aus AGENTS.md §3/§4 unberuehrt — code-dev
# bekommt durch Tailscale KEINEN Weg zum VPS-Host.
#
# Bewusst auch NICHT das offizielle Image tailscale/tailscale als Basis:
# dessen containerboot will PID 1 sein und wuerde damit den Autoupdate-
# Mechanismus aus AGENTS.md §10 zerstoeren (SIGTERM an PID 1 = Container-
# Neustart). Hier laeuft tailscaled als Kindprozess des Entrypoints.
#
# Versionsfloating wie im Rest des Images (woechentlicher CI holt latest).
# Fuer Tailscale ist das unkritisch: der Userspace-Modus ist stabil, und
# `tailscale version` steht im Build-Log.
RUN curl -fsSL https://pkgs.tailscale.com/stable/debian/bookworm.gpg \
      | gpg --dearmor -o /usr/share/keyrings/tailscale-archive-keyring.gpg \
 && chmod a+r /usr/share/keyrings/tailscale-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian bookworm main" \
      > /etc/apt/sources.list.d/tailscale.list \
 && apt-get update && apt-get install -y --no-install-recommends tailscale \
 && tailscale version \
 && rm -rf /var/lib/apt/lists/*

# --- Non-root User: gh-Auth + Projekte leben in Volumes (ueberleben Image-Upgrades) ---
ARG DEV_UID=1000
ARG DEV_GID=1000
RUN groupadd -g "$DEV_GID" dev 2>/dev/null || true \
 && useradd -m -u "$DEV_UID" -g "$DEV_GID" -s /bin/bash dev \
 && echo "dev ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/dev \
 && mkdir -p /projects /home/dev/.config/gh /home/dev/.ssh /home/dev/.local/share/opencode /home/dev/.config/opencode /home/dev/.config/pnpm \
      /home/dev/.local/share/tailscale \
 # /tmp/opencode: Scratch-Verzeichnis fuer die Agent-Tools. 1777 wie /tmp
 # selbst (sticky bit), damit dev ohne sudo schreiben kann, ohne dass ein
 # User die Dateien eines anderen loeschen kann. Wird es vom Harness bereits
 # root:root 755 angelegt, korrigiert dieses chmod die Rechte fuer jeden
 # Container-Start neu — sonst waere jeder Weg darauf als uid 1000 gesperrt.
 && mkdir -p /tmp/opencode && chmod 1777 /tmp/opencode \
 && chown -R dev:dev /projects /home/dev

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

# RAM-Waechter (2026-10-02; am 2026-10-20 umgebaut, Default am 2026-10-21
# geaendert). Er ersetzt keinen RAM-Deckel. Per Default wirkt Trigger A als
# geordneter Shutdown vor dem cgroup-OOM-Kill; die Host-Eskalation B2/B3 ist
# mit der Default-Schwelle von 100 MB praktisch aus. Ein gesetzter
# RAM_WATCHDOG_HOST_AVAILABLE_MB-Wert schaerft Trigger B, ist aber keine
# Voraussetzung dafuer. Host-Swap ist eine Warnung, kein Eskalationsgrund.
#
# Zwei Trigger:
#   A) cgroup: `anon + slab_unreclamable` (NICHT `memory.current` — das zaehlt
#      den reclaimbaren Page-Cache mit) gegen `memory.max`. Dann SIGTERM an
#      opencode serve: es beendet sich selbst und kann aufraeumen, statt vom
#      cgroup-OOM-Killer abgeraeumt zu werden.
#   B) Host: `MemAvailable` des Hosts unter `HOST_MIN_AVAILABLE_MB` (Default:
#      100 MB, praktisch aus). Host-Swap wird nur protokolliert und loest
#      nichts aus. Wenn B scharfgestellt ist und die MemAvailable-Schwelle
#      unterschritten wird, erst die Speicherfresser-Kinder beenden
#      (MCP-Server, Dev-Server, Builds — die groessten zuerst), erst
#      als LETZTE Stufe opencode/PID 1. "Host soll immer leben, notfalls der
#      Container."
#
# Warum ueberhaupt: Der Kernel killt im cgroup den GROESSTEN Prozess, und das
# ist haeufig `opencode serve` (PID 1, ~390 MB stabiler Grundbedarf) — nicht
# weil es der Schuldige ist, sondern weil es im Moment des Kills das groesste
# Ziel ist. Beobachtet am 2026-10-02, zweimal an einem Tag:
#   13:11:22  Killed rustc     (anon-rss 977 MB)  ← der echte Verursacher
#   13:21:33  Killed opencode  (anon-rss 427 MB)  ← 10 Minuten spaeter, PID 1
# Der zweite Kill riss die laufende Sitzung weg. Der Waechter macht daraus
# einen geordneten Shutdown mit Restart, BEVOR der Kernel zuschlaegt.
#
# Warum der Umbau am 2026-10-20 noetig war: der alte Waechter mass
# `memory.current` und loeste bei 90 % von 7 GiB = 6,3 GiB aus — bei
# 7,47 GiB nutzbarem Host-RAM war der Host da bereits ueberzeichnet. Am
# 2026-10-20 um 16:05 hat der Waechter opencode beendet und der Host ist
# trotzdem 2 min 44 s eingefroren und hart neugestartet worden. Der Container
# allein ist nicht das, was geschuetzt werden muss.
#
# Warum er im IMAGE liegt und nicht auf dem Host: er muss opencode im
# PID-Namespace des CONTAINERS erreichen (dort ist es PID 1). Ein Host-Skript
# kennt diese PID nicht und muesste `docker kill` nehmen — das umginge genau
# opencodes eigenen Signal-Handler, also das saubere Beenden, das hier der
# ganze Zweck ist.
#
# Warum er KEINE Capabilities braucht: er schickt Signale an Prozesse im
# eigenen Container (gleiche UID). Die Alternative oom_score_adj=-500 waere
# wirkungslos, weil der Wert an die Kinder vererbt wird (alle waeren dann
# gleich geschuetzt) — und sie braucht CAP_SYS_RESOURCE, die der Container
# bewusst nicht hat (CapEff: 0, siehe die Entprivilegisierung weiter unten).
#
# Live verifiziert am 2026-10-02 gegen den laufenden Container: findet PID 1,
# liest echte cgroup-Werte, loest bei Schwelle aus, SIGTERM bei kooperativem
# Prozess -> sauber beendet, SIGTERM ignoriert -> Eskalation auf SIGKILL.
# Verifiziert am 2026-10-20 (Umbau) ausschliesslich gegen Dummy-Prozesse in
# einem Wegwerf-Container, NIE gegen das echte PID 1: alle Codepfade
# (Container-Trigger, Host-Trigger, Eskalationsleiter, Neustart-Schutz).
COPY ram-watchdog.sh /usr/local/bin/ram-watchdog.sh
RUN chmod +x /usr/local/bin/ram-watchdog.sh

# /tmp-Begrenzung (2026-12-26): Der 100-GB-Loopback deckelt nur /projects.
# Die Agenten-Tools schreiben Arbeitskopien/Builds auch nach /tmp/opencode
# und /tmp/<scratch> — im Writable Layer, also auf dem Host-Root. Gemessen
# am 2026-12-26: /tmp/opencode 101 GB in code-dev, Host-Root zu 100 % voll
# (2 MB frei), obwohl /srv/dev-projects noch 5,1 GB frei hatte. Kein
# bestehender Job raeumte das Container-/tmp auf.
#
# tmp-gc.sh loescht woechentlich Top-Level-Scratch-Eintraege aelter als
# 7 Tage und haelt /tmp/opencode per Notbremse unter ~20 GB (aelteste
# zuerst, nie juenger als 24 h, nie einen Eintrag, den ein laufender
# Prozess nutzt). Der Entrypoint startet es als Hintergrundschleife;
# bis zu diesem Image-Deploy uebernimmt ein Host-Cron denselben Job per
# docker exec. Kein Cron im Image noetig, keine neuen Capabilities.
COPY tmp-gc.sh /usr/local/bin/tmp-gc.sh
RUN chmod +x /usr/local/bin/tmp-gc.sh

# CARGO_BUILD_JOBS=2 (2026-09-30, RAM-Deckel war 2 GB und damit zu klein).
#
# Warum 2: der cgroup-OOM-Killer hat in diesem Stack wiederholt `opencode serve`
# als PID 1 getoetet, also den GROSSEN Prozess im cgroup — ausgeloest wurde das
# jedes Mal von `cargo build` und `cargo clippy`. Gemessene anon-RSS pro Instanz
# (Rust-Toolchain, 2026-09-29/30):
#   rustc          220-570 MB
#   rust-lld       340-360 MB (+ bis 1 GB file-rss)
#   clippy-driver  587 MB
# Cargo startet so viele Compiler-Instanzen parallel, wie Cores da sind — hier
# `cpus: 3`. Drei clippy-driver gleichzeitig sind ~1,8 GB anon, dazu Linker und
# `opencode serve` mit 400-470 MB. Bei 2 Jobs sinkt der anon-Spitzenbedarf auf
# ~1,2 GB, das passt mit Luft unter den 5-GB-Deckel.
#
# Bewusst als ENV im IMAGE und nicht als Host-.env-Wert: es ist eine
# Toolchain-Voreinstellung, die fuer JEDEN `cargo`/`clippy`-Aufruf in diesem
# Container gilt, unabhaengig davon, wer ihn startet. Ein Host-.env-Wert waere nur
# ein zusaetzlicher Ort, der mit dem Image auseinanderlaufen kann — und er
# haette den Nachteil, dass er in der Host-.env gepflegt werden muesste
# und damit ein zweiter, stiller Ort neben dem Image waere.
#
# Die Host-.env allein ueberschreibt diesen Image-ENV NICHT: die Compose-Datei
# hat fuer `CARGO_BUILD_JOBS` kein `environment:`-Mapping. Ein Override braucht
# daher eine bewusste Aenderung der Compose-Datei (Mapping) oder ein neues
# Image/ENV — ohne beides bleibt der Wert aus dem Image.
#
# Kein Geheimnis, keine Netzwerk-Auswirkung. Haelt den Dauerzustand von
# `cargo` auf 2 Jobs und ist in neueren Cargo-Versionen der uebliche Weg,
# statt an jedem Build `CARGO_BUILD_JOBS` mitzugeben.
ENV HOME=/home/dev \
    DOCKER_HOST=tcp://dind:2375 \
    OPENCODE_DISABLE_AUTOUPDATE=true \
    CARGO_BUILD_JOBS=2

# Git-Identitaet. Warum ENV und nicht `git config --global`:
# ~/.gitconfig liegt NICHT in einem Volume (/home/dev ist selbst kein Mount),
# waere also nach jedem Stack-Recreate wieder weg — dann faellt Git auf
# user.name aus dem Repo-Config zurueck, oder bricht bei einem frischen
# `git init` ganz ohne Identitaet ab. Mit ENV im Image ist die Identitaet in
# JEDEM Container vorhanden, unabhaengig vom Startpfad.
#
# Gemessen (Git 2.x): GIT_AUTHOR_NAME/-EMAIL und GIT_COMMITTER_NAME/-EMAIL
# werden unabhaengig voneinander ausgewertet und schlagen jede
# user.name/user.email aus .git/config. Die Host-.env allein ueberschreibt sie
# NICHT: die Compose-Datei mappt diese Variablen nicht. Wer dauerhaft einen
# anderen Autor will, braucht ein explizites `environment:`-Mapping in der
# Compose-Datei oder ein neues Image/ENV — nicht nur einen Host-.env-Eintrag.
#
# Kein Geheimnis, keine Credential — nur Anzeigename und Mailadresse fuer die
# Commit-Metadaten.
ENV GIT_AUTHOR_NAME="Florian Reisinger" \
    GIT_AUTHOR_EMAIL="florian.reisinger.at@gmail.com" \
    GIT_COMMITTER_NAME="Florian Reisinger" \
    GIT_COMMITTER_EMAIL="florian.reisinger.at@gmail.com"

USER dev
WORKDIR /projects
EXPOSE 8080

# Readiness des V2-Servers inklusive serverseitiger Auth; bewusst direkt
# und ohne Caddy, damit der Healthcheck keine Abhaengigkeit zum Proxy hat.
HEALTHCHECK --interval=30s --timeout=5s --retries=3 --start-period=120s \
  CMD curl -fsS --http1.1 --connect-timeout 2 --max-time 4 \
    -u "opencode:${OPENCODE_PASSWORD:-${OPENCODE_SERVER_PASSWORD}}" \
    http://127.0.0.1:${PORT:-8080}/api/info >/dev/null || exit 1

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
