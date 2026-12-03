# deploy-kit v2 – Installation auf dem Ziel und Anbindung eines Projekts

Für Hendrik. Alle Schritte auf echten Servern führt nur Hendrik aus. Adressen, Ports und Namen stehen hier als
Platzhalter: `<FALCON_IPV4>`, `<FALCON_IPV6>`, `<FALCON_SSH_PORT>`, `<ZIEL_IP>`, `<ZIEL_PORT>`, `<app>`, `<deploy-user>`.

## Voraussetzungen auf dem Ziel (Debian 13)

```bash
apt install openssh-client jq sudo util-linux   # meist schon vorhanden; bash, coreutils, tar sind Basis
```

Es gibt keine Downloads zur Laufzeit. deploy-kit v2 nutzt nur diese Bordmittel.

## 1. Repo auf das Ziel bringen

Wie bei v1: Das Verzeichnis vom Laptop über falcon auf den Server kopieren (privates Repo, kein `git pull` dort),
auf dem Stand des Tags `v2.0.0`.

## 2. Hooks bereitstellen

Je App zwei ausführbare Programme mit absolutem Pfad, z. B. aus dem Projekt-Repo:

- `apply <releasedir>`: wendet das Release an (z. B. Artefakt entpacken, Container neu starten). Läuft als root, Zeitlimit
  `apply_timeout` (Standard 600 s).
- `healthcheck <releasedir>`: prüft, ob der neue Stand läuft. Exit 0 = gesund. Zeitlimit `healthcheck_timeout`
  (Standard 120 s).

Die Hooks erhalten `DEPLOY_KIT_APP` und `DEPLOY_KIT_RELEASE` als Umgebung. stdin ist leer. Sie müssen **root gehören
und dürfen nur für root schreibbar sein**. Das gilt auch für alle Verzeichnisse darüber, sonst bricht jeder Deploy mit
Exit 40 ab. Der Pfad darf **keinen Symlink** enthalten: Unter Debian 13 ist z. B. `/bin` ein Symlink auf `usr/bin`,
`/bin/mein-hook` wird deshalb abgelehnt. Hooks z. B. unter `/usr/local/sbin/` ablegen.

stdout und stderr der Hooks gehen **nur ins Journal** (`journalctl -t deploy-kit-v2`, höchstens 64 KiB je Aufruf, mit
Präfix `<apply|healthcheck> <tag>:`), nicht an den Aufrufer und damit nicht ins Actions-Log. Scheitert ein Hook, meldet
deploy-kit nur dessen Exit-Code. Startet ein Hook einen Hintergrundprozess, hält dieser die Sperre der App nicht. Nach einem Fehler ruft deploy-kit `apply` und `healthcheck` für den vorigen Stand erneut auf. Die Hooks
müssen also auch ein älteres Release anwenden können.

## 3. install-v2.sh

```bash
# Trockenlauf: zeigt alle Schritte, ändert nichts
sudo v2/server/install-v2.sh <app> --deploy-user <deploy-user> --signer <signer-id> \
     --apply /pfad/zum/apply --healthcheck /pfad/zum/healthcheck

# danach ausführen (idempotent, ein zweiter Lauf ändert nichts)
sudo v2/server/install-v2.sh <app> --deploy-user <deploy-user> --signer <signer-id> \
     --apply /pfad/zum/apply --healthcheck /pfad/zum/healthcheck --ausfuehren
```

Angelegt wird:

| Pfad | Eigentümer, Rechte | Zweck |
|---|---|---|
| Benutzer `<deploy-user>` | Systemuser, Passwortfeld `*`, Shell `/bin/sh` | nur für den Forced Command |
| `/var/lib/deploy-kit/v2/<app>/` und `.ssh/` | root, 0755 | Home des Deploy-Users, gehört root |
| `/var/lib/deploy-kit/v2/<app>/.ssh/authorized_keys` | root, 0644 | wird leer angelegt, Schlüssel trägt Hendrik ein |
| `/var/lib/deploy-kit/v2/<app>/staging/` | `<deploy-user>`, 0700 | Eingang, wird nach jedem Deploy geleert |
| `/etc/deploy-kit/v2/apps/<app>.conf` | root, 0644 | App-Konfiguration (unten) |
| `/etc/deploy-kit/v2/allowed_signers` | root, 0644 | wird leer angelegt, falls nicht vorhanden |
| `/etc/sudoers.d/deploy-kit-v2-<app>` | root, 0440 | genau `<deploy-user> ALL=(root) NOPASSWD: /usr/local/sbin/deploy-kit-v2 deploy <app> *`, geprüft mit `visudo -cf` |
| `/srv/deploy-kit/v2/<app>/releases/` | root, 0755 | Releases, Zeiger `current` und `previous` |
| `/usr/local/sbin/deploy-kit-v2`, `/usr/local/bin/deploy-kit-ssh-v2`, `/usr/local/lib/deploy-kit-v2/common.sh` | root | Programme |

install-v2.sh fasst nichts von v1 und nichts anderer Apps an. Weicht eine vorhandene Konfiguration oder sudoers-Datei
ab, bricht es ab (Exit 3) und überschreibt nichts. In diesem Fall von Hand prüfen.

### App-Konfiguration

`/etc/deploy-kit/v2/apps/<app>.conf`, Schlüssel=Wert, wird geparst und nie ausgeführt. Unbekannte oder doppelte
Schlüssel führen zum Abbruch.

```
deploy_user=<deploy-user>
signer=<signer-id>
apply_hook=/pfad/zum/apply
healthcheck_hook=/pfad/zum/healthcheck
max_payload_mb=512
keep_releases=5
apply_timeout=600
healthcheck_timeout=120
```

## 4. Signierschlüssel eintragen

In `/etc/deploy-kit/v2/allowed_signers` (root, 0644) eine Zeile je Signer (empfohlen, gilt für alle v2-Apps auf dem
Ziel, nicht für den v1-Namespace `deploy-kit`):

```
<signer-id> namespaces="deploy-kit-v2@*" <öffentlicher-signierschlüssel>
```

install-v2.sh gibt für jede App einen Hinweis aus, solange keine Zeile des Signers `deploy-kit-v2@*` oder
`deploy-kit-v2@<app>` erlaubt.

Siehe [Signier-Anleitung](v2-signieren.md) für das Erzeugen des Schlüssels.

## 5. CI-Schlüssel und Sprungrechner

1. Je App einen CI-Schlüssel erzeugen (auf dem Laptop, nicht auf emconlog-web):
   `ssh-keygen -t ed25519 -N '' -C ci-<app> -f ci-<app>`
2. Auf dem Ziel die von install-v2.sh ausgegebene Vorlage (Quelladressen von falcon fest im Skript; die Variable
   `DEPLOY_KIT_V2_SSH_FROM` ist nur für die Tests da und auf dem Ziel nicht zu setzen) mit dem öffentlichen Schlüssel in
   `/var/lib/deploy-kit/v2/<app>/.ssh/authorized_keys` eintragen:
   ```
   restrict,from="<FALCON_IPV4>,<FALCON_IPV6>",command="/usr/local/bin/deploy-kit-ssh-v2 <app>" ssh-ed25519 AAAA… ci-<app>
   ```
3. Auf falcon beim Konto `ci-jump` denselben öffentlichen Schlüssel eintragen, nur mit Weiterleitung zum Ziel:
   ```
   restrict,port-forwarding,permitopen="<ZIEL_IP>:<ZIEL_PORT>",command="/usr/sbin/nologin" ssh-ed25519 AAAA… ci-<app>
   ```

## 6. GitHub (Projekt-Repo)

1. Den Workflow `deploy-v2.yml` legt Hendrik einmalig in deploy-kit an (`git apply v2/workflow-deploy-v2.patch`).
2. Im Projekt-Repo ein Environment anlegen, z. B. `production`, mit diesen Secrets (`<APP>` = app in Großbuchstaben,
   `-` → `_`):
   - `<APP>_SSH_PRIVATE_KEY`: privater CI-Schlüssel
   - `<APP>_SSH_KNOWN_HOSTS`: Host-Schlüssel des Ziels als `[<ZIEL_IP>]:<ZIEL_PORT> ssh-ed25519 …` und von falcon als
     `[<FALCON_IPV4>]:<FALCON_SSH_PORT> ssh-ed25519 …`. Auf den Servern ablesen
     (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` zum Vergleichen), **nicht** per ssh-keyscan.
3. Deploy-Workflow im Projekt (wird nur von `koop-bremen` gestartet; andere Auslöser überspringt der Job). Der Job hat
   `timeout-minutes: 35`, passend zu den Standard-Zeitlimits (schlimmster Fall mit Rückweg ≈ 25 min). Wer
   `apply_timeout`/`healthcheck_timeout` erhöht, passt den Wert in `deploy-v2.yml` an (Formel im Kommentar dort):
   ```yaml
   name: deploy
   on:
     workflow_dispatch:
       inputs: { tag: { required: true, type: string } }
   permissions:
     contents: read
   jobs:
     deploy:
       uses: koop-bremen/deploy-kit/.github/workflows/deploy-v2.yml@v2.0.0
       with:
         app: <app>
         environment: production
         tag: ${{ inputs.tag }}
         jump_host: <FALCON_IPV4>
         jump_port: "<FALCON_SSH_PORT>"
         target_ip: <ZIEL_IP>
         target_port: "<ZIEL_PORT>"
         deploy_user: <deploy-user>
         target_name: <zielname>
   ```
4. Im Release-Workflow des Projekts nach dem Bauen der Artefakte:
   ```bash
   deploy-kit-v2-manifest <app> "$TAG" "$GITHUB_SHA" dist/* > manifest.json
   gh release create "$TAG" --verify-tag dist/* manifest.json
   ```
   Dateinamen nur `[A-Za-z0-9._-]`, ohne führenden Punkt oder Bindestrich. `manifest.json` und `manifest.sig` sind
   reserviert.

## Status und Fehlersuche

- `status` über den Forced Command gibt `current=<tag>` und `previous=<tag>` aus.
- Jeder Deploy schreibt eine Zeile ins Systemprotokoll (`journalctl -t deploy-kit-v2`): app, release, commit, Ergebnis,
  Dauer. Dort steht auch die Ausgabe der Hooks.
- `/srv/deploy-kit/v2/<app>/angewendet` (root, 0644): sha256 aller erfolgreich angewendeten Manifeste, eine Zeile je
  Deploy. Nicht von Hand kürzen; ein Manifest aus dieser Liste lehnt das Ziel ab (Exit 24).
- Exit-Codes von `deploy-kit-v2`: 2 Aufruf, 10 Konfiguration, 11 Aufrufer, 12 stagingdir, 20 Signatur, 21 Manifest,
  22 abgelaufen, 23 Downgrade, 24 Manifest bereits angewendet (neu signieren), 25 Release ist schon aktiv, aber mit
  anderem Commit oder anderen Dateien (neuen Tag vergeben), 30 Inhalt, 31 Größe, 32 Prüfsumme/Größe, 40 Hook unsicher
  (auch: Pfad mit Symlink), 41 apply fehlgeschlagen (zurückgesetzt), 42 healthcheck fehlgeschlagen (zurückgesetzt),
  43 Rückweg fehlgeschlagen (**Handarbeit nötig**), 60 anderer Deploy läuft.
