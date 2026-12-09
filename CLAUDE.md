# koop-bremen/deploy-kit – Hinweise für Agenten

Die hostweiten Regeln (Worktree, Ports, Aufräumen, PR-Schema) gelten zusätzlich. Diese Datei beschreibt nur
dieses Repo.

## Security profile

**Stufe 3** (Entscheidung Hendrik, 2026-12-08). Begründung: deploy-kit läuft als root auf allen Zielhosts (v1
`/usr/local/sbin/deploy-kit`, v2 `/usr/local/sbin/deploy-kit-v2`, jeweils über sudo aus einem Forced Command).
Ein Fehler hier betrifft jede App auf jedem Host. Es gelten die Prüfungen der Stufen 1–3 aus dem Skill
`web-security`, soweit sie auf Shell-Werkzeuge passen, und die Regeln unten.

**Folge:** Nach jeder sicherheitsrelevanten Änderung gibt es einen **separaten Prüfauftrag**: ein frischer Agent,
nur lesend, ohne Code-Änderungen. Sicherheitsrelevant sind Änderungen an Code, der als root läuft, an Forced Commands,
sudoers-Zeilen, Signatur- und Manifestprüfung, Installern, Hooks, Sperren sowie Pfad- und Rechtebehandlung. Das
Ergebnis kommt als PR-Kommentar, nicht als Datei im Repo:
erste Zeile `<!-- pruef-agent -->`, dann `Urteil: OK`, `Urteil: BEDENKEN` oder `Urteil: ABLEHNEN`, dann die Begründung.
Gemergt wird erst danach.

### Schutzziele

1. **Nur freigegebene Releases werden aktiv.** Vertrauensanker liegen ausschließlich root-eigen auf dem Zielhost
   (v1 `/etc/deploy-kit/<app>/allowed_signers`, v2 `/etc/deploy-kit/v2/allowed_signers` und `apps/<app>.conf`).
   Nichts aus CI, GitHub oder der Leitung ersetzt eine Freigabe.
2. **Keine Rechteausweitung.** Weder der CI-/Deploy-User noch der Laufzeitnutzer der App (`RUN_USER`) kommen über
   deploy-kit an root-Rechte, fremde Dateien oder andere Apps.
3. **Redaktionsdaten bleiben erhalten.** `shared/` überlebt jedes Release, jeden Rollback und jeden Abbruch.
4. **Verfügbarkeit.** Atomares Umschalten, Health-Check mit Rückweg, Sperre je App; ein Abbruch hinterlässt einen
   konsistenten Stand.
5. **Keine Geheimnisse** im Artefakt, in Protokollen, in der Ausgabe an die CI oder in PR-Texten.

### root-Operationen

- root schreibt, löscht, ändert Rechte (`chown`, `chmod`, `setfacl`) oder kopiert nur auf **root-eigenen Pfaden**:
  Ziel und jedes Verzeichnis auf dem Weg gehören root und sind weder für die Gruppe noch für andere beschreibbar
  (v2: `dk_root_safe_pfad`).
- Alles unterhalb von Pfaden, die ein Nicht-root-Nutzer beschreiben kann (`shared/`, `writable`-Verzeichnisse,
  `staging` des Deploy-Users, Home und `.ssh` des Deploy-Users, `/run/lock`, `/tmp`), wird **als dieser Nutzer**
  bearbeitet (`runuser -u <user> --`, in v1 `as_app`), nicht als root.
- **Symlink-Regel:** Bevor root auf einem solchen Pfad etwas anlegt, wird das Ziel und jedes Verzeichnis auf dem Weg
  auf Symlink geprüft. Ein Symlink führt zum Abbruch mit eigenem Exit-Code, bevor etwas geändert wird (v1: Exit 36).
  Die Prüfung allein reicht nicht (Wettlauf zwischen Prüfung und Zugriff): Geschrieben wird zusätzlich als der Nutzer.
- Keine rekursiven root-Operationen (`chown -R`, `chmod -R`, `cp -a`, `rm -rf`) in Bäume, die ein Nicht-root-Nutzer
  verändern kann, solange er sie während des Laufs verändern kann. Rechte setzen, solange alles root gehört, und erst
  danach übergeben.
- Dateien in weltbeschreibbaren Verzeichnissen nicht anlegen. Wo es sich nicht vermeiden lässt: kein Symlink, nicht
  kürzen, Eigentümer nach dem Öffnen prüfen.
- Eingaben von außen (Tag, App-Name, Manifest, Dateinamen) werden gegen feste Muster geprüft, bevor sie in Pfaden
  oder Befehlen landen. Konfiguration wird geparst, nie gesourct.

### Tests

- Prüfen: `bin/shellcheck` (alle Shell-Dateien, muss mit Exit 0 enden): `v2/`, `server/` und `ci/` mit
  Standard-Severity (bis style), alle übrigen ab `warning`. Image per Digest in `tools/shellcheck/Dockerfile`
  (einzige FROM-Zeile, Dependabot). Ausnahmen nur inline an der Stelle mit Grund, nie global oder per `.shellcheckrc`.
  Exit-Codes: 0 keine Befunde, 1 Befunde, 2 Aufruf-, Konfigurations- oder Docker-Fehler.
  `*.bats` werden bewusst nicht geprüft. Test des Befehls: `tests/shellcheck.sh`.
- v1: `bash tests/run.sh` und `bash tests/package.sh`, ohne root (TESTMODE, kein `runuser`, kein `chown`). Was nur
  als root prüfbar ist (`runuser`, `chown`, Eigentümer, Sperre), steht in `tests/root.sh` und läuft über
  `tests/run-root.sh` als root im Wegwerf-Container (kein Netz, Repo nur lesend). Nie direkt auf einem Host
  ausführen. Neue root-Abwehr bekommt dort einen Test.
- v2: `v2/tests/run-v2.sh` (bats im Container). Jede Zeile mit `# PRUEFUNG:<id>` ist eine Sicherheitsprüfung;
  `v2/tests/rot-gruen.sh` weist nach, dass der zugehörige Test ohne sie fehlschlägt. Neue Prüfungen bekommen eine
  solche Markierung und einen Eintrag in `v2/tests/rot-gruen.tsv`.
- Jede neue Abwehr bekommt einen Test für den abgelehnten Fall und eine Positivkontrolle.

### Versionen und Consumer

- Tags `vX.Y.Z` gelten für das ganze Repo (v1 und v2), Einträge in `CHANGELOG.md`. Tags setzt nur Hendrik.
- Consumer vendoren einzelne Dateien und prüfen sie gegen feste SHA-256 bzw. auf Byte-Gleichheit. Änderungen an
  Consumer-Repos laufen als eigener Auftrag dort.
