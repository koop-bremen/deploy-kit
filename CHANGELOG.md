# Changelog

Versionen entsprechen den Git-Tags `vX.Y.Z` des ganzen Repos (v1 unter `server/`, v2 unter `v2/`). Tags setzt nur der Owner.

## v2.1.0 – unveröffentlicht

Minor statt Patch: Pfade unter einem anderen `shared-dir` sind jetzt verboten (Exit 36), das ändert Verhalten.
Geändert ist nur v1 (`server/deploy-kit`); der Code unter `v2/` ist unverändert.

### Sicherheit
- `link_shared()`: Wenn ein `shared-dir`/`shared-file` erstmals angelegt wird, laufen `mkdir` und die Erstbefüllung
  jetzt als `RUN_USER` (`runuser`). Bisher liefen `mkdir -p`, `chown`, `cp -a` und `chown -R` als root. Zuvor wird geprüft,
  ob `shared/` selbst, ein Verzeichnis auf dem Weg oder das Ziel ein Symlink ist; dann Abbruch mit dem neuen Exit 36.
  Bisher konnte ein Symlink, den der Laufzeitnutzer unter `shared/` anlegt, root zum Schreiben bzw. `chown` auf fremde
  Pfade bringen.
- Im Release führt der Weg zu `shared-*`- und `writable`-Pfaden nicht mehr über Symlinks (Exit 36). Ein Pfad unter
  einem vorher verknüpften `shared-dir` hätte sonst als root in `shared/` gelöscht (`rm -rf`) oder angelegt.
- `writable`: Rechte werden gesetzt, solange alles root gehört. Danach wird übergeben, tiefste Pfade zuerst.
- Sperrdatei in `/run/lock`: Ist sie ein Symlink, endet der Lauf mit Exit 60. Sie wird zum Anhängen statt zum Überschreiben geöffnet.

### Geändert
- Ein fehlendes `shared/` legt `deploy-kit` als `RUN_USER:RUN_USER` an (wie `install.sh`). Ein vorhandenes `shared/`
  und vorhandene Eltern-Verzeichnisse unter `shared/` werden nicht mehr per `chown` übernommen.
- Gruppe neu angelegter Dateien unter `shared/` ist die primäre Gruppe von `RUN_USER` (vorher fest `RUN_USER`).

## v2.0.0
- deploy-kit v2 unter `v2/` (signiertes Manifest, Forced Command, Hooks); v1 unverändert.

## v1 (daf1eab)
- Erste Version: signierte Releases, Forced Command, atomare Aktivierung; `package.sh` für Unterverzeichnisse.
