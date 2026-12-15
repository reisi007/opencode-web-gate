# Hugging Face im `code-dev`-Container — Runbook

**Vor einem Live-Hotfix in diesem Bereich MUSS diese Datei gelesen werden.**
Die verbindlichen Regeln (drei Stellen statt `hf auth login`) stehen in
[`AGENTS.md`](AGENTS.md) §20; hier steht nur die Ausführung im laufenden
Container.

## Dauerweg (Regel, zur Einordnung)

`huggingface_hub` liest `HF_TOKEN` aus der Env **vor** jedem gespeicherten
Token — ein `hf auth login` ist weder nötig noch sinnvoll. `transformers` und
`diffusers` sehen die Variable ebenfalls. Die drei Stellen (Image-Paket,
`environment:`-Mapping in der Compose-Datei, Host-`.env`) beschreibt
`AGENTS.md` §20.

## Live-Hotfix ohne Neustart

Wer im **laufenden** Container arbeitet, liegt nur im Writable-Layer und
überlebt keinen Recreate:

```sh
docker exec code-dev bash -lc 'sudo python3 -m pip install \
  --break-system-packages --no-cache-dir "huggingface_hub[cli]"'
```

**`hf auth login` interaktiv im `docker exec` hängt** — nicht verwenden.
Nicht-interaktiv schreibt man den Token per stdin direkt in die Token-Datei
(0600), damit er nie in der Prozessliste steht. Das Cache-Verzeichnis kann
fehlen: geschützt anlegen (der Container läuft standardmäßig als `dev`):

```sh
# lokal, Token nie in einer Prozessliste:
printf '%s' "${HF_TOKEN:?Token fehlt}" | ssh root@reisinger.pictures \
  'docker exec -i code-dev bash -ec "umask 077
    install -d -m 700 /home/dev/.cache/huggingface
    cd /home/dev/.cache/huggingface
    tmp=\$(mktemp .token.XXXXXXXX)
    trap \"rm -f -- \$tmp\" EXIT
    cat > \"\$tmp\"
    test -s \"\$tmp\"
    env -u HF_TOKEN -u HUGGING_FACE_HUB_TOKEN -u HF_OIDC_RESOURCE HF_TOKEN_PATH=\"\$PWD/\$tmp\" hf auth whoami >/dev/null 2>&1
    mv -fT -- \"\$tmp\" token"'
```

Danach **Datei statt Env verifizieren**, ohne Tokeninhalt oder Auth-Ausgabe
anzuzeigen: `HF_HOME` auf den Token-Ordner setzen und `HF_TOKEN`, `HUGGING_FACE_HUB_TOKEN`,
`HF_OIDC_RESOURCE` und `HF_TOKEN_PATH` für den Prüflauf entfernen. Die Dateiprüfung bestätigt Inhalt
und Modus; `hf auth whoami` muss mit dem gespeicherten Token erfolgreich sein:

```sh
ssh root@reisinger.pictures "docker exec code-dev bash -lc 'test -s /home/dev/.cache/huggingface/token && test \"\$(stat -c %a /home/dev/.cache/huggingface/token)\" = 600 && env -u HF_TOKEN -u HUGGING_FACE_HUB_TOKEN -u HF_OIDC_RESOURCE -u HF_TOKEN_PATH HF_HOME=/home/dev/.cache/huggingface hf auth whoami >/dev/null 2>&1'"
```

Tokeninhalt nie ausgeben, `env`/`set -x` bei der Eingabe vermeiden.

CLI-Syntax in 2.x: `hf auth login` / `hf auth whoami` / `hf download`; das alte
`huggingface-cli login` gibt es nicht mehr.

Offene Punkte: [`../agents.todo.md`](../agents.todo.md).
