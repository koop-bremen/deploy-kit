# deploy-kit – einheitliches Deployment für KOOP-Bremen-Projekte

Stand 2026-11-27 · Deploy-Standard: signiertes Release, Deploy durch den Owner · gilt für **alle neuen Projekte**. Bestehende Projekte werden nach der Liste unten nachgezogen.

## Grundsatz in einem Satz

**Ausgerollt wird nur, was du signiert hast, und das prüft der Server selbst.** GitHub, die CI, `emconlog-web` und
jeder Coding-Agent können ein Release vorbereiten. Freigeben können sie es nicht.

Warum so und nicht über GitHub-Freigaben: Die Organisation läuft seit dem 11.11. im GitHub-Pro-Plan. Rulesets sind
aktiv, gemergt wird nur durch Hendrik per Bypass. Das schützt den Code im Repo, aber nicht den Rollout: Eine Freigabe
innerhalb von GitHub liegt auf derselben Plattform wie CI und Secrets und gilt dort nur so weit, wie die Konten und
Einstellungen dort sicher sind. Der Server vertraut deshalb weiterhin ausschließlich
`/etc/deploy-kit/<app>/allowed_signers`.

## Ablauf

```
Entwicklung (emconlog-web, Laptop)        GitHub (oder später Forgejo)            Laptop (du)                  Server
──────────────────────────────────        ───────────────────────────            ───────────                  ──────
git tag v1.4.0 && git push --tags  ──►  release.yml: ci/package.sh
                                         → Release mit <app>-v1.4.0.tar.gz
                                           + SHA256SUMS            ──────►  ops/deploy-sign … --deploy
                                                                            prüft Hash + Commit,
                                                                            signiert (FIDO2-Touch),
                                         ◄────── SHA256SUMS.sig ─────────   startet deploy.yml
                                         deploy.yml: ci/ship.sh
                                         tar | ssh deploy@host ───────────────────────────────────►  deploy-kit-ssh <app>
                                                                                                      → sudo deploy-kit deploy
                                                                                                        Signatur, Hash, Inhalt
                                                                                                        prüfen → releases/v1.4.0
                                                                                                        → Backup → Hook
                                                                                                        → current umschalten
                                                                                                        → Health-Check
                                                                                                        → bei Fehler zurück
```

## Was der Server garantiert

| Eigenschaft | Umsetzung |
|---|---|
| Nur signierte Releases | `ssh-keygen -Y verify`, Namespace `deploy-kit`, Schlüssel nur aus `/etc/deploy-kit/<app>/allowed_signers` |
| Signatur gilt für genau eine App und genau einen Tag | `SHA256SUMS` muss genau eine Zeile `<hash>  <app>-<tag>.tar.gz` haben; `.deploy-kit/RELEASE` im Artefakt muss passen |
| Kein Rückschritt über die Leitung | `deploy` mit älterem Tag → Exit 25. Rückschritt nur `deploy-kit rollback` lokal als root |
| Ein Schlüssel = eine App | `authorized_keys`: `restrict,command="/usr/local/bin/deploy-kit-ssh <app>"` |
| Kein Shell-Zugang für die CI | Forced Command erlaubt nur `deploy <app> <tag>` und `status <app>` |
| Atomar | Release wird vollständig in `releases/.<tag>.new` aufgebaut, dann `mv -T` auf `current` |
| Redaktionsdaten überleben jedes Release und jeden Rollback | `deploy/manifest`: `shared-dir`/`shared-file` liegen in `<base>/shared/` |
| Code für die Laufzeit nur lesbar | Release gehört `root:<run-user>`, `chmod u=rwX,g=rX,o=`; beschreibbar nur `shared/` und `writable` |
| Health-Check mit automatischem Zurückschalten | `HEALTH_URL` (optional `HEALTH_RESOLVE` für die Zeit vor der DNS-Umstellung) |
| Kein gleichzeitiges Deployment | `flock` je App in `/run/deploy-kit` (root, 0755; Sperrdatei root-eigen, reguläre Datei, kein Symlink/FIFO); wartet höchstens 30 s auf eine gehaltene Sperre |
| Reproduzierbares Artefakt | `git archive` + feste mtime/Owner + `gzip -n`; in `tests/run.sh` geprüft |

Exit-Codes: 2 Aufruf · 10 Konfiguration · 20 Signatur · 23 kein Schlüssel · 25 Rückschritt · 31 Bündel ·
32 SHA256SUMS · 33 Prüfsumme · 34 Artefakt/Manifest (auch: Pfad unter einem `shared-dir`/`shared-file`, Gerätedatei, FIFO, Hardlink, Symlink nach außen) ·
35 Tag mit anderem Inhalt · 36 Symlink unter `shared/` oder im Release-Pfad (nichts angelegt) ·
37 unter `shared/` als `RUN_USER` nicht anlegbar (Meldung nennt das Verzeichnis) · 40 Backup/Hook · 41 Health ·
42 Rollback · 60 Sperre (belegt nach Zeitlimit, oder Sperrverzeichnis/-datei nicht root-eigen, Symlink, FIFO).

## Aufbau

```
server/deploy-kit        Serverseite (/usr/local/sbin), root
server/deploy-kit-ssh    Forced Command für den SSH-Benutzer deploy (/usr/local/bin)
server/install.sh        Ersteinrichtung: 'kit' einmal je Server, 'app' einmal je App
ci/package.sh            baut <app>-<tag>.tar.gz + SHA256SUMS aus dem committeten Stand
ci/ship.sh               überträgt das Bündel an den Forced Command (known_hosts ist Pflicht)
ops/deploy-sign          deine Freigabe: prüfen, signieren, hochladen, Deploy starten
.github/workflows/       wiederverwendbare Workflows: release, deploy, deps-audit, dependabot-automerge
templates/project/       Vorlagen für ein Projekt-Repo (Workflows, deploy/manifest, dependabot.yml, .npmrc)
docs/UPDATES.md          Update- und Lieferketten-Strategie (Dependabot, OSV, npm-Härtung)
tests/run.sh             Ende-zu-Ende-Test (77 Prüfungen, ohne root, ohne Netz)
tests/run-root.sh        startet tests/root.sh als root im Wegwerf-Container (19 Prüfungen: runuser, chown, Sperre, Gerätedatei)
tests/package.sh         Regressionstest ci/package.sh: App an der Wurzel und im Unterverzeichnis (19 Prüfungen)
tests/shellcheck.sh      Test für bin/shellcheck: Dateiauswahl, Severity, Image-Pin und Exit-Code (15 Prüfungen, Docker)
bin/shellcheck           shellcheck für alle Shell-Dateien des Repos (Image aus tools/shellcheck/Dockerfile)
tools/shellcheck/Dockerfile  nur die FROM-Zeile: shellcheck-Image mit Tag und Digest (Dependabot aktualisiert sie)
```

Serverlayout je App:

```
/srv/<app>/
  current -> releases/v1.4.0      Webserver-Root zeigt auf current/<public-verzeichnis>
  releases/v1.3.0/  v1.4.0/       höchstens KEEP Stück, aktuell und vorheriges werden nie gelöscht
  shared/                         gehört <run-user>; Redaktionsinhalte, Uploads, .env, Sessions
/etc/deploy-kit/<app>/app.conf, allowed_signers
/var/log/deploy-kit/<app>.log
```

`app.conf` (wird nicht per `source` geladen, nur diese Schlüssel):

```
BASE=/srv/dokuplus
RUN_USER=dokuplus
RELOAD_CMD=systemctl reload php8.4-fpm
HEALTH_URL=https://dokuplus.example/gesundheit
HEALTH_RESOLVE=dokuplus.example:443:127.0.0.1
HEALTH_RETRIES=5
KEEP=5
BACKUP_CMD=
REQUIRE_SIGNATURE=1
```

## Neues Projekt anbinden

**Einmalig auf deinem Laptop – Signierschlüssel:**

```bash
ssh-keygen -t ed25519-sk -C operator -f ~/.ssh/id_ed25519_sk      # FIDO2-Token, Touch je Signatur
echo "operator $(cat ~/.ssh/id_ed25519_sk.pub)" > allowed_signers
```

**Einmalig je Server** (über deinen Admin-Zugang, nie aus der CI):

deploy-kit ist ein privates Repo, ein `git clone` auf dem Server funktioniert nicht. Das Verzeichnis wird vom Laptop
über falcon auf den Server kopiert; die Installation läuft dann aus der Kopie:

```bash
cd deploy-kit
sudo server/install.sh kit
```

**Je App:**

```bash
# 1. CI-Schlüssel nur für diese App (bleibt nicht auf dem Laptop liegen)
ssh-keygen -t ed25519 -N '' -C ci-dokuplus -f ci-dokuplus

# 2. auf dem Server
sudo server/install.sh app dokuplus --base /srv/dokuplus --run-user dokuplus \
     --ci-key ci-dokuplus.pub --signer allowed_signers \
     --reload "systemctl reload php8.4-fpm" --health https://dokuplus.example/gesundheit

# 3. im Projekt-Repo: Vorlagen kopieren, APP_NAME ersetzen, deploy/manifest ausfüllen
cp -r deploy-kit/templates/project/. <projekt>/

# 4. Secrets und Variablen. Den Host-Key NICHT per ssh-keyscan aus dem Netz übernehmen, sondern
#    auf dem Server ablesen (ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub) und vergleichen.
gh secret set DEPLOY_SSH_KEY     -R koop-bremen/<projekt> < ci-dokuplus
gh secret set DEPLOY_KNOWN_HOSTS -R koop-bremen/<projekt> < known_hosts_eintrag
gh variable set DEPLOY_HOST -R koop-bremen/<projekt> -b <host>
gh variable set DEPLOY_PORT -R koop-bremen/<projekt> -b 22
shred -u ci-dokuplus

# 5. Release
git tag v0.1.0 && git push origin v0.1.0
ops/deploy-sign koop-bremen/<projekt> dokuplus v0.1.0 --deploy
```

Der SSH-Port des Servers muss für GitHub-Runner erreichbar sein. Für DokuPlus ist das eine bewusste Abweichung von
„SSH nur über den Jumphost“; die Absicherung liegt im Forced Command, nicht in der Firewall.

## Regeln für Projekte

1. **Auf dem Server wird nicht gebaut.** Kein `git pull`, kein `composer install`, kein `npm run build` auf Produktion.
2. **Migrationen sind abwärtskompatibel** (expand/contract). `pre-activate` migriert, *bevor* umgeschaltet wird; der
   alte Code läuft so lange gegen das neue Schema. Ein Rollback setzt nur den Code zurück, nie die Datenbank.
3. **Alles, was Redaktion oder Nutzer erzeugen, steht im Manifest.** Was nicht drinsteht, ist beim nächsten Release weg.
4. **Erstbefüllung ist einmalig.** Ein `shared-dir`, das in `shared/` fehlt, wird beim ersten Deployment aus dem Release
   kopiert. Danach gewinnt `shared/`; Änderungen an diesem Pfad im Git erreichen die Produktion nicht mehr.
   Angelegt wird als `RUN_USER`, nicht als root. Liegt auf dem Weg unter `shared/` (oder `shared/` selbst) ein Symlink,
   bricht das Deployment mit Exit 36 ab; darf `RUN_USER` ein Verzeichnis nicht anlegen, mit Exit 37. Bereits vorhandene
   Ziele bleiben unberührt, auch wenn sie Symlinks sind.
   Das Manifest wird vor der ersten Änderung ganz geprüft: Kein Eintrag darf gleich einem `shared-dir`/`shared-file`
   sein oder darunter liegen, gleich in welcher Reihenfolge (Exit 34). Ein `writable` unter einem anderen `writable` ist
   erlaubt; root übergibt jeden `writable`-Baum mit genau einem `chown -R`, solange er noch ganz root gehört. Eine
   Voraussetzung wie `fs.protected_hardlinks=1` ist dafür nicht nötig (belegt in `tests/root.sh`).
5. **Keine Geheimnisse im Artefakt.** `ci/package.sh` bricht bei `.env`, `*.sqlite`, Schlüsseln, `.salt`, `.license` ab.
   Geheimnisse liegen als `shared-file` auf dem Server.
6. **Staging ist eine eigene App** (`<app>-staging`) mit eigenem Schlüssel, eigenem `allowed_signers` und optional
   `REQUIRE_SIGNATURE=0`. Staging-Schlüssel erreichen nie die Produktions-App.
7. **deploy-kit selbst wird nicht über deploy-kit aktualisiert.** Der Owner kopiert das Verzeichnis vom Laptop über falcon auf den Server (privates Repo, kein `git pull` dort) und führt `sudo server/install.sh kit` aus.

## Bewusst nicht abgedeckt

- **Kompromittierte CI**, die ein manipuliertes Artefakt zum richtigen Commit baut. `deploy-sign` prüft Hash und
  Commit, baut aber nicht lokal nach. Das Artefakt ist reproduzierbar; der Nachbau-Vergleich ist der nächste Schritt.
- **Backups von Redaktionsdaten und Datenbanken.** `BACKUP_CMD` läuft vor jeder Aktivierung, ersetzt aber kein
  regelmäßiges Backup.
- **Serverkonfiguration** (nginx, PHP-FPM-Pools, Zertifikate). Das bleibt Ersteinrichtung bzw. Ansible.
- **Shared Hosting ohne root** (z. B. anwaltskanzlei-adam.de auf sh23032). Dort ist deploy-kit nicht einsetzbar.
- **Inhalte veröffentlichen.** Dass Kirby- oder CMS-Inhalte live gehen, ist Sache der Anwendung, nicht des Deployments.

## Wechsel zu Forgejo/Codeberg

Die Vertrauenskette hängt nicht an GitHub. Bei einem Wechsel ändern sich nur die zwei dünnen Workflow-Hüllen
(`.github/workflows/*` → `.forgejo/workflows/*`, weitgehend gleiche Syntax) und die `gh`-Aufrufe in
`ops/deploy-sign` (→ `tea` oder API). `ci/package.sh`, `ci/ship.sh` und die gesamte Serverseite bleiben unverändert.

## Repo-Sichtbarkeit

**Entscheidung offen (Befund 26.11.2026).**

Dieses Repo sollte **öffentlich** sein. Es enthält keine Geheimnisse, die Sicherheit liegt im Schlüssel, nicht im
Code. Öffentlich funktionieren die wiederverwendbaren Workflows aus jedem privaten Projekt-Repo, und Branch
Protection gibt es im Free-Plan nur für öffentliche Repos. Bleibt es privat, muss unter
*Settings → Actions → General → Access* der Zugriff für die Organisation freigegeben werden (ob das im Free-Plan
verfügbar ist, ist nicht geprüft). Andernfalls wird `ci/` pro Projekt kopiert.

## Bestehende Projekte – Migrationsreihenfolge

| Prio | Repo | Heute | Grund |
|---|---|---|---|
| 1 | emconlog | `rsync --delete`, `ssh-keyscan` zur Laufzeit, kein Rollback | schwächstes Deployment im Bestand |
| 2 | far-right-europe | Staging per rsync, Produktion manuell | kein reproduzierbarer Produktionsweg |
| 3 | golden-system | signierte Freigabe + rsync, Pull-Agent nicht installiert | Forced Command + Serverprüfung schließt das selbst dokumentierte Restrisiko R-06 |
| 4 | customer-invoicing | signiert, aber `git checkout` im laufenden Verzeichnis | nicht atomar; SQLite-Sicherung → `BACKUP_CMD` |
| 5 | postly-website | baut in Branch `build`, README beschreibt rsync | Doku und Code widersprechen sich |
| 6 | radio-agha, weatherapp | atomar, Forced Command bzw. Freigabe vorhanden | einheitlich machen, kein akuter Mangel |
| – | ai-news-digest | läuft produktiv auf `emconlog-web` | zuerst vom Agenten-Host herunter, dann anbinden |
| – | anwaltskanzlei-adam.de | Shared Hosting ohne root | nicht anwendbar |

## Test

```bash
tests/run.sh      # erwartet: "gelaufen: 68, fehlgeschlagen: 0"
tests/package.sh  # erwartet: "gelaufen: 19, fehlgeschlagen: 0"
tests/run-root.sh # Docker; erwartet: "gelaufen: 17, fehlgeschlagen: 0"
```

Prüfen: `bin/shellcheck` – shellcheck (`-x`) für alle per `git ls-files` erfassten Shell-Dateien (`.sh`, `.bash`,
ohne Endung mit bash/sh-Shebang) in zwei Durchläufen: Dateien unter `v2/`, `server/` und `ci/` mit Standard-Severity
(bis style), alle übrigen ab `warning`. Das Image steht als einzige Zeile `FROM koalaman/shellcheck:<tag>@sha256:<digest>`
in `tools/shellcheck/Dockerfile` (nur ausgelesen, kein Build; Dependabot aktualisiert sie). Exit 1 bei Befunden in
einem der Durchläufe, Exit 2 bei Aufruf-, Konfigurations- oder Docker-Fehler (keine gültige FROM-Zeile mit Digest,
Image nicht startbar; ein Docker-Code wie 125 wird auf 2 abgebildet). `*.bats` werden bewusst nicht geprüft.
Ausnahmen nur einzeln an der Stelle: `# shellcheck disable=SCxxxx  # Grund: …`. Test des Befehls: `tests/shellcheck.sh`.

## deploy-kit v2 (ab v2.0.0)

v2 liegt unter `v2/`, getrennt von v1. v1 bleibt unverändert und läuft weiter. v2 setzt den Deploy-Standard vom
23.11.2026 um: **je App ein eigener Deploy-User**, ein signiertes **Manifest** statt `SHA256SUMS`, SSH **nur über den
Sprungrechner** (ci-jump), Deploy-Job auf `ubuntu-latest`, Secrets nur aus dem GitHub-Environment.

```
Release-Workflow des Projekts          Laptop t44002                   Deploy-Workflow (workflow_dispatch)          Ziel
─────────────────────────────          ─────────────                   ──────────────────────────────────           ────
Artefakte bauen                  ──►   deploy-kit-v2-sign        ──►   gh release download                    ──►   deploy-kit-ssh-v2 <app>   (Forced Command)
deploy-kit-v2-manifest                 zeigt app/release/commit/       manifest.json, manifest.sig, Artefakte         → sudo deploy-kit-v2 deploy <app> <staging>
→ manifest.json als Asset              not_after, verlangt „ja“        tar | ssh -o ProxyCommand=… ci-jump -W         prüfen → apply → healthcheck
                                       → manifest.sig als Asset        "deploy vX.Y.Z"                                 Fehler → automatisch zurück
```

| Garantie | Umsetzung in v2 |
|---|---|
| Nur von Hendrik signierte Releases | `ssh-keygen -Y verify` gegen `/etc/deploy-kit/v2/allowed_signers`, Signer aus der App-Konfiguration |
| Signatur gilt nur für eine App | Namespace `deploy-kit-v2@<app>`, `app` im Manifest muss zum Aufruf passen |
| Signatur gilt nur für ein Release und begrenzt lange | `release` im Manifest muss zum Tag passen, `not_after` = Erstellung + 72 h |
| Inhalt unverändert | sha256 und Größe jeder Datei aus dem Manifest, keine zusätzlichen oder fehlenden Dateien |
| Kein Rückschritt ohne neue Freigabe | älteres Release nur mit signiertem `"rollback": true` |
| Jedes signierte Manifest wirkt einmal | sha256 jedes erfolgreich angewendeten Manifests in `/srv/deploy-kit/v2/<app>/angewendet`; dasselbe Manifest erneut → Exit 24 (außer es ist das aktive Release); neu signieren reicht nicht, es braucht ein neu erzeugtes Manifest |
| Ein Schlüssel = eine App = ein Benutzer | `restrict,from=<falcon>,command="/usr/local/bin/deploy-kit-ssh-v2 <app>"`, sudo nur `deploy-kit-v2 deploy <app> *` |
| Kein Shell-Zugang | Forced Command erlaubt nur `deploy vX.Y.Z` und `status` |
| Atomar, mit Rückweg | Zeiger `current`/`previous` per `mv -T`, Fehler in apply/healthcheck → voriger Stand, apply + healthcheck erneut |
| Keine Hook-Ausgabe im CI-Log | stdout/stderr der Hooks nur ins Journal (`journalctl -t deploy-kit-v2`), der Aufrufer sieht nur das Ergebnis |
| Nie zwei Deploys gleichzeitig | `flock` je App |

```
v2/bin/deploy-kit-v2-manifest   Manifest erzeugen (Release-Workflow)
v2/bin/deploy-kit-v2-sign       Manifest signieren (nur Hendriks Laptop)
v2/server/deploy-kit-ssh-v2     Forced Command des Deploy-Users (/usr/local/bin)
v2/server/deploy-kit-v2         Prüfen und Anwenden als root (/usr/local/sbin, einziger sudo-Eintrag)
v2/server/install-v2.sh         Einrichtung je App auf dem Ziel (Trockenlauf ohne --ausfuehren)
v2/lib/deploy-kit-v2-common.sh  gemeinsame Prüfungen (/usr/local/lib/deploy-kit-v2/common.sh)
v2/workflow-deploy-v2.patch     wiederverwendbarer Workflow, wird von Hendrik als .github/workflows/deploy-v2.yml angelegt
v2/tests/                       bats-Tests im debian:13-Container, Rot-Grün-Nachweis per Mutation
```

Anleitungen:
- [Installation auf dem Ziel und Anbindung eines Projekts](docs/v2-installation.md)
- [Release freigeben: Manifest prüfen und signieren, Rollback](docs/v2-signieren.md)

Tests (Docker, kein Netz im Container, Repo nur lesend):

```bash
v2/tests/run-v2.sh                        # bin/shellcheck (ganzes Repo), alle bats-Dateien, Rot-Grün in vier Teilen
v2/tests/run-v2.sh 20-root rot-gruen-2    # einzelne Teile
```
