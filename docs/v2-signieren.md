# deploy-kit v2 – Release freigeben (signieren)

Nur auf Hendriks Laptop t44002. Ohne diese Signatur rollt kein Ziel ein v2-Release aus.

## Einmalig: Signierschlüssel

```bash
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
   git -C <checkout> rev-parse vX.Y.Z                                       # muss gleich .commit im Manifest sein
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

Das Manifest gilt 72 Stunden ab Erstellung (`not_after`). Danach lehnt das Ziel es ab (Exit 22). Dann ein neues
Manifest erzeugen (Release-Workflow erneut ausführen oder `deploy-kit-v2-manifest` lokal) und neu signieren.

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

Schlägt `apply` oder `healthcheck` eines neuen Releases fehl, setzt das Ziel ohne Zutun auf den vorigen Stand zurück.
Dafür ist keine neue Signatur nötig.
