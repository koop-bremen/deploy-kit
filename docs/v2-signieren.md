# deploy-kit v2 – Release freigeben (signieren)

Nur auf Hendriks Laptop t44002. Ohne diese Signatur rollt kein Ziel ein v2-Release aus.

## Einmalig: Signierschlüssel

```bash
install -d -m 0700 ~/.config/deploy-kit
ssh-keygen -t ed25519 -C <signer-id> -f ~/.config/deploy-kit/signier-schluessel   # mit Passphrase
```

Den öffentlichen Teil auf jedem Ziel in `/etc/deploy-kit/v2/allowed_signers` eintragen
(siehe [Installation](v2-installation.md), Schritt 4). Der private Teil verlässt den Laptop nie, auch nicht nach
emconlog-web.

## Je Release

1. Release-PR prüfen und mergen, Tag `vX.Y.Z` setzen. Der Release-Workflow legt Artefakte und `manifest.json` am
   GitHub-Release ab.
2. Manifest und Artefakte laden und gegenprüfen:
   ```bash
   gh release download vX.Y.Z -R koop-bremen/<projekt> -D /tmp/rel-vX.Y.Z
   cd /tmp/rel-vX.Y.Z
   jq -r '.files[] | "\(.sha256)  \(.name)"' manifest.json | sha256sum -c   # Artefakte passen zum Manifest
   git -C <checkout> rev-parse 'vX.Y.Z^{commit}'                            # muss gleich .commit im Manifest sein
   ```
3. Signieren:
   ```bash
   deploy-kit-v2-sign manifest.json ~/.config/deploy-kit/signier-schluessel
   ```
   Das Werkzeug zeigt app, release, commit, not_after und die Dateiliste und signiert erst nach der Eingabe `ja`.
   Es lehnt nicht kanonische (`jq -S -c`) und abgelaufene Manifeste ab. Die Signatur gilt nur im Namespace
   `deploy-kit-v2@<app>`, also nie für eine andere App.
4. `manifest.sig` hochladen und den Deploy starten:
   ```bash
   gh release upload vX.Y.Z -R koop-bremen/<projekt> manifest.sig
   gh workflow run deploy.yml -R koop-bremen/<projekt> -f tag=vX.Y.Z
   ```

Das Manifest gilt 72 Stunden ab Erstellung (`not_after`). Danach lehnt das Ziel es ab (Exit 22). Dann lokal ein neues
Manifest erzeugen, signieren und **beide** Dateien ersetzen (nur eine neue `manifest.sig` zum alten `manifest.json`
lehnt das Ziel mit Exit 20 ab). Den Release-Workflow erneut auszuführen hilft nicht, weil `gh release create` an einem
schon vorhandenen Release scheitert:

```bash
gh release download vX.Y.Z -R koop-bremen/<projekt> -D /tmp/rel-vX.Y.Z --clobber && cd /tmp/rel-vX.Y.Z
deploy-kit-v2-manifest <app> vX.Y.Z <commit-von-vX.Y.Z> <artefakte…> > manifest.json
deploy-kit-v2-sign manifest.json ~/.config/deploy-kit/signier-schluessel
gh release upload vX.Y.Z -R koop-bremen/<projekt> manifest.json manifest.sig --clobber
gh workflow run deploy.yml -R koop-bremen/<projekt> -f tag=vX.Y.Z
```

**Jedes signierte Manifest wirkt höchstens einmal.** Das Ziel merkt sich jedes erfolgreich angewendete Manifest (sha256
von `manifest.json`) und lehnt dasselbe Manifest später ab (Exit 24), außer das Release ist gerade aktiv (dann passiert
nichts). Dasselbe Manifest neu zu signieren hilft nicht; nötig ist ein neu erzeugtes Manifest (wie oben bei Exit 22). Ein fehlgeschlagener Deploy
(Rückweg) zählt nicht; er darf mit demselben Manifest wiederholt werden. Ein neu signiertes Manifest für ein schon
aktives Release mit anderem Commit oder anderen Dateien lehnt das Ziel ab (Exit 25): dafür einen neuen Tag vergeben.

## Rückkehr auf ein älteres Release (Rollback)

Ein älteres Release als das laufende nimmt das Ziel nur mit einer **neuen** Signatur über ein Manifest mit
`"rollback": true` an:

```bash
gh release download vA.B.C -R koop-bremen/<projekt> -D /tmp/rb && cd /tmp/rb
deploy-kit-v2-manifest --rollback <app> vA.B.C <commit-von-vA.B.C> <artefakte…> > manifest.json
deploy-kit-v2-sign manifest.json ~/.config/deploy-kit/signier-schluessel     # zeigt „ROLLBACK: ja“
gh release upload vA.B.C -R koop-bremen/<projekt> manifest.json manifest.sig --clobber
gh workflow run deploy.yml -R koop-bremen/<projekt> -f tag=vA.B.C
```

Die Rückkehr wieder aufheben (zurück auf das neuere Release) geht nur mit einem **neu erzeugten und neu signierten**
Manifest für dieses Release: `deploy-kit-v2-manifest <app> vX.Y.Z <commit> <artefakte…> > manifest.json`, signieren,
`manifest.json` und `manifest.sig` mit `gh release upload … --clobber` hochladen, Deploy starten. Das alte
Manifest des neueren Releases wurde schon angewendet und wird abgelehnt. So kann niemand eine bewusste Rückkehr durch
erneutes Senden eines alten Manifests aufheben.

Schlägt `apply` oder `healthcheck` eines neuen Releases fehl, setzt das Ziel ohne Zutun auf den vorigen Stand zurück.
Dafür ist keine neue Signatur nötig.
