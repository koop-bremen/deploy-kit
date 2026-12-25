# Changelog

Versionen entsprechen den Git-Tags `vX.Y.Z` des ganzen Repos (v1 unter `server/`, v2 unter `v2/`). Tags setzt nur der Owner.

## v2.1.0 – unveröffentlicht

Minor statt Patch: Manifeste mit Pfaden unter einem `shared-dir`/`shared-file` werden abgelehnt (Exit 34), die Sperre
liegt in einem anderen Verzeichnis, neue Exit-Codes 36 und 37. Geändert ist nur v1 (`server/deploy-kit`); der Code
unter `v2/` ist unverändert. Belegt durch `tests/run.sh` (68 Prüfungen) und `tests/root.sh` (17, als root im Container).

### Prüfung
- Neuer Prüfbefehl `bin/shellcheck` (shellcheck 0.12.0) für alle Shell-Dateien: `v2/`, `server/` und `ci/` mit
  Standard-Severity (bis style), alle übrigen ab `warning`. Das Image steht per Digest in
  `tools/shellcheck/Dockerfile` und wird von Dependabot aktualisiert. `*.bats` werden bewusst nicht geprüft.
  `v2/tests/run-v2.sh shellcheck` ruft ihn auf; das v2-Testimage installiert `shellcheck` nicht mehr.
  Befunde behoben: `cp -r` → `cp -R` in `ci/package.sh` und `tests/run.sh` (gleiches Verhalten mit GNU cp),
  `grep -q` ohne Pipe in `v2/tests/rot-gruen.sh`, in `server/deploy-kit` die RELEASE-Prüfung geklammert
  (`{ A && B; } || die`, gleiches Verhalten; neue Prüfungen in `tests/run.sh` für fremde App und fremden Tag).
  `ci/package.sh` und `server/deploy-kit` ändern sich damit byteweise. Consumer aktualisieren den Hash beim nächsten
  deploy-kit-Update; Verhalten unverändert.

### Sicherheit
- Das Artefakt darf nur reguläre Dateien, Verzeichnisse und Symlinks enthalten (Prüfung vor dem Entpacken); Symlinks
  müssen relativ sein und im Release bleiben. Sonst Exit 34, nichts aktiviert. Vorher entpackte root auch
  Gerätedateien, FIFOs, Hardlinks und Symlinks nach außen. **Für Consumer:** Ein Release mit absolutem oder nach außen
  zeigendem Symlink wird jetzt abgelehnt. `ci/package.sh` legt Hardlinks als normale Dateien ab
  (`--hard-dereference`). Belegt durch `tests/run.sh` (77) und `tests/root.sh` (19).
- `link_shared()`: Wird ein `shared-dir`/`shared-file` erstmals angelegt, laufen `mkdir` und die Erstbefüllung als
  `RUN_USER` (`runuser`), nicht mehr als root (`mkdir -p`, `chown`, `cp -a`, `chown -R`). Vorher wird geprüft, ob
  `shared/` selbst, ein Verzeichnis auf dem Weg oder das Ziel ein Symlink ist → Exit 36, nichts angelegt.
- Manifest wird vor der ersten Änderung vollständig geprüft, unabhängig von der Reihenfolge: Ein Eintrag gleich einem
  oder unter einem `shared-dir`/`shared-file` → Exit 34. Sonst konnte root über den Release-Symlink in `shared/`
  löschen (`rm -rf`) oder anlegen und – mit `writable` vor `shared-dir` – per `chmod -R`/`chown -R` fremde Verzeichnisse
  an `RUN_USER` geben. Vor jedem `chmod -R`/`chown -R` im Release wird zusätzlich erneut auf Symlinks geprüft.
- `writable`: Rechte werden gesetzt, solange alles root gehört; jeder `writable`-Baum wird mit genau einem `chown -R`
  übergeben, verschachtelte `writable` gehen mit dem äußeren. root läuft nicht mehr rekursiv durch einen Baum, der
  `RUN_USER` schon gehört (Hardlink-Fall ohne `fs.protected_hardlinks`).
- Sperre wie in v2: eigenes Verzeichnis `/run/deploy-kit` (root, 0755, wird bei Bedarf angelegt; Verzeichnis und
  Eltern müssen root gehören und dürfen nur für root schreibbar sein) statt des für alle beschreibbaren `/run/lock`.
  Sperrdatei: kein Symlink, keine FIFO, nach dem Öffnen root-eigen und nur für root schreibbar, sonst Exit 60.
  Eine gehaltene Sperre wird höchstens 30 s abgewartet (`DEPLOY_KIT_LOCK_WAIT`), dann Exit 60 mit Meldung.

### Geändert
- Neuer Exit 37: `RUN_USER` darf unter `shared/` nicht anlegen; die Meldung nennt das nächste vorhandene Verzeichnis
  mit Eigentümer und Rechten. Exit 36 steht nur noch für Symlinks.
- Ein fehlendes `shared/` legt `deploy-kit` als `RUN_USER:RUN_USER` an (wie `install.sh`). Ein vorhandenes `shared/`
  und vorhandene Eltern-Verzeichnisse unter `shared/` werden nicht mehr per `chown` übernommen; gehören sie root,
  bricht ein Deployment mit neuem `shared-*` mit Exit 37 ab.
- Bisher schlug ein zweites Deployment sofort fehl, wenn die Sperre gehalten war; jetzt nach bis zu 30 s.
- Hinweis (nicht durch Tests belegt): Neue Dateien unter `shared/` bekommen die primäre Gruppe von `RUN_USER` statt
  fest die Gruppe `RUN_USER`.

## v2.0.0
- deploy-kit v2 unter `v2/` (signiertes Manifest, Forced Command, Hooks); v1 unverändert.

## v1 (daf1eab)
- Erste Version: signierte Releases, Forced Command, atomare Aktivierung; `package.sh` für Unterverzeichnisse.
