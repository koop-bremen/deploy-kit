#!/usr/bin/env bats
# deploy-kit-v2 direkt (wie über sudo vom Forced Command): wiederholte Prüfungen, Signatur, Manifest,
# Version, Sperre, Hooks, Rückweg. stagingdir wird wie vom Forced Command als dk-demo angelegt.

load helpers

setup() { standard_setup; }

# ---------------------------------------------------------------- Aufrufer, App, stagingdir
@test "[sudo-user] SUDO_USER ist nicht der Deploy-User → abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  useradd --system --no-create-home dk-andere
  echo "dk-andere ALL=(root) NOPASSWD: $ROOT_V2 deploy demo *" > /etc/sudoers.d/deploy-kit-v2-test-andere
  chmod 0440 /etc/sudoers.d/deploy-kit-v2-test-andere
  run runuser -u dk-andere -- sudo -n "$ROOT_V2" deploy demo "$S"
  rm -f /etc/sudoers.d/deploy-kit-v2-test-andere
  erwarte 11 "deploy-kit-v2: demo FEHLER: Aufrufer ist nicht der Deploy-User"
  [ -z "$(aktuell)" ]
}
@test "[sudo-user] ohne sudo (SUDO_USER leer) abgelehnt; Positivkontrolle über sudo als dk-demo" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run env -u SUDO_USER "$ROOT_V2" deploy demo "$S"
  erwarte 11 "Aufrufer ist nicht der Deploy-User"
  run root_v2 "$S"
  erwarte 0 "ergebnis=erfolgreich"
}

@test "[root-app-regex] App-Name mit Sonderzeichen abgelehnt" {
  run env SUDO_USER=dk-demo "$ROOT_V2" deploy 'demo;id' /var/lib/deploy-kit/v2/demo/staging/v1.0.0.abcdefgh
  erwarte 2 "ungültiger App-Name"
}

@test "[staging-pfad] stagingdir außerhalb von staging/ abgelehnt" {
  release v1.0.0
  D="$(runuser -u dk-demo -- mktemp -d /tmp/v1.0.0.XXXXXXXX)"
  cp "$W/work/v1.0.0"/{manifest.json,manifest.sig,app.tar.gz,VERSION.txt} "$D/"; chown -R dk-demo "$D"
  run root_v2 "$D"
  erwarte 12 "stagingdir liegt nicht unter"
  run root_v2 "/var/lib/deploy-kit/v2/demo/staging/../../../../../tmp/${D##*/}"
  erwarte 12 "stagingdir liegt nicht unter"
  [ -z "$(aktuell)" ]
}
@test "[staging-pfad] stagingdir-Name ohne gültigen Tag abgelehnt (Tag-Regex)" {
  release v1.0.0
  S="$(runuser -u dk-demo -- mktemp -d /var/lib/deploy-kit/v2/demo/staging/v1.0.XXXXXXXX)"
  run root_v2 "$S"
  erwarte 12 "stagingdir liegt nicht unter"
}
@test "[staging-realpath] stagingdir als Symlink auf fremdes Verzeichnis abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  runuser -u dk-demo -- ln -s "$S" /var/lib/deploy-kit/v2/demo/staging/v1.0.0.symlink1
  run root_v2 /var/lib/deploy-kit/v2/demo/staging/v1.0.0.symlink1
  erwarte 12 "stagingdir ungültig"
}
@test "[staging-eigentuemer] stagingdir gehört nicht dem Deploy-User → abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  chown root "$S"
  run root_v2 "$S"
  erwarte 12 "stagingdir gehört nicht dem Deploy-User"
  [ -z "$(aktuell)" ]
}

# ---------------------------------------------------------------- Inhalt von staging
@test "[root-symlink] Symlink in staging abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0" manifest.json manifest.sig app.tar.gz)"
  runuser -u dk-demo -- ln -s /etc/shadow "$S/VERSION.txt"
  run root_v2 "$S"
  erwarte 30 "VERSION.txt ist keine reguläre Datei"
}
@test "[root-symlink] Unterverzeichnis in staging abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  runuser -u dk-demo -- mkdir "$S/unter"
  run root_v2 "$S"
  erwarte 30 "unter ist keine reguläre Datei"
}
@test "[root-hardlink] Hardlink in staging abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  runuser -u dk-demo -- ln "$S/VERSION.txt" "/var/lib/deploy-kit/v2/demo/staging/zweitname"
  run root_v2 "$S"
  erwarte 30 "ist ein Hardlink"
}
@test "[root-name] unzulässiger Dateiname in staging abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  runuser -u dk-demo -- touch "$S/.versteckt"
  run root_v2 "$S"
  erwarte 30 "unzulässiger Name in staging"
}
@test "[root-groesse] Inhalt größer als max_payload_mb abgelehnt" {
  release v1.0.0 --groesse 1100000; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  conf_setze max_payload_mb 1
  run root_v2 "$S"
  erwarte 31 "Inhalt größer als 1 MiB"
}
@test "[root-zusatz] zusätzliche Datei in staging abgelehnt (trotz gültiger Signatur)" {
  release v1.0.0; echo x > "$W/work/v1.0.0/extra.txt"; chmod a+r "$W/work/v1.0.0/extra.txt"
  S="$(staging v1.0.0 "$W/work/v1.0.0" manifest.json manifest.sig app.tar.gz VERSION.txt extra.txt)"
  run root_v2 "$S"
  erwarte 30 "Datei nicht im Manifest"
  [ -z "$(aktuell)" ]
}
@test "[root-fehlt] fehlende Datei in staging abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0" manifest.json manifest.sig app.tar.gz)"
  run root_v2 "$S"
  erwarte 30 "Datei aus dem Manifest fehlt"
}

# ---------------------------------------------------------------- Signatur
@test "[sig-fehlt] Signatur fehlt → abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0" manifest.json app.tar.gz VERSION.txt)"
  run root_v2 "$S"
  erwarte 20 "Signatur fehlt"
  [ -z "$(aktuell)" ]
}
@test "[sig-verify] Signatur falsch (Manifest nach dem Signieren verändert) → abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"
  jq -S -c '.commit = "ffffffffffffffffffffffffffffffffffffffff"' "$D/manifest.json" > "$D/m"; mv "$D/m" "$D/manifest.json"; chmod a+r "$D/manifest.json"
  S="$(staging v1.0.0 "$D")"
  run root_v2 "$S"
  erwarte 20 "Signatur ungültig"
}
@test "[sig-verify] Signatur kaputt (keine SSH-Signatur) → abgelehnt" {
  release v1.0.0; echo kaputt > "$W/work/v1.0.0/manifest.sig"
  S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 20 "Signatur ungültig"
}
@test "[sig-verify] anderer Namespace (Signatur für andere App) → abgelehnt" {
  release v1.0.0 --ns deploy-kit-v2@andere; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 20 "Signatur ungültig"
}
@test "[sig-verify] v1-Namespace deploy-kit → abgelehnt" {
  release v1.0.0 --ns deploy-kit; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 20 "Signatur ungültig"
}
@test "[sig-verify] anderer Signer (in allowed_signers, aber nicht der Signer der App) → abgelehnt" {
  release v1.0.0 --key "$K/anderer"; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 20 "Signatur ungültig"
}
@test "[sig-verify] unbekannter Schlüssel → abgelehnt" {
  ssh-keygen -q -t ed25519 -N '' -C fremd -f "$BATS_TEST_TMPDIR/fremd"
  release v1.0.0 --key "$BATS_TEST_TMPDIR/fremd"; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 20 "Signatur ungültig"
}
@test "[signers-rechte] allowed_signers für andere schreibbar → abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  chmod 0666 /etc/deploy-kit/v2/allowed_signers
  run root_v2 "$S"
  erwarte 10 "allowed_signers muss root gehören"
}

# ---------------------------------------------------------------- Manifest
@test "[not-after] abgelaufenes not_after → abgelehnt" {
  release v1.0.0 --not-after 2020-01-01T00:00:00Z; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 22 "Manifest abgelaufen"
  [ -z "$(aktuell)" ]
}
@test "[manifest-app] Manifest-app ≠ Aufruf → abgelehnt (Signatur im Namespace der aufgerufenen App)" {
  release v1.0.0 --app andere --ns deploy-kit-v2@demo; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 21 "Manifest gilt für eine andere App"
}
@test "[manifest-release] Manifest-release ≠ Tag aus dem Aufruf → abgelehnt" {
  release v1.0.0 --release v1.0.1; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 21 "Manifest-Release passt nicht zum Tag v1.0.0"
}
@test "[manifest-format] falsches format → abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"
  jq -S -c '.format = "deploy-kit-v1"' "$D/manifest.json" > "$D/m"; mv "$D/m" "$D/manifest.json"; chmod a+r "$D/manifest.json"
  signiere "$D"; chmod a+r "$D/manifest.sig"
  S="$(staging v1.0.0 "$D")"
  run root_v2 "$S"
  erwarte 21 "Manifest-Format ist nicht deploy-kit-v2"
}
@test "[sha256] sha256-Fehler → abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"
  printf 'X' | dd of="$D/app.tar.gz" bs=1 seek=0 conv=notrunc status=none
  S="$(staging v1.0.0 "$D")"
  run root_v2 "$S"
  erwarte 32 "Prüfsumme von app.tar.gz stimmt nicht"
  [ -z "$(aktuell)" ]
}
@test "[groesse] Größenfehler → abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"
  echo mehr >> "$D/VERSION.txt"
  S="$(staging v1.0.0 "$D")"
  run root_v2 "$S"
  erwarte 32 "Größe von VERSION.txt stimmt nicht"
}

# ---------------------------------------------------------------- Version
@test "[downgrade] älteres Release ohne rollback-Feld → abgelehnt" {
  deploy_ok v1.1.0
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 23 "v1.0.0 ist älter als v1.1.0"
  [ "$(aktuell)" = releases/v1.1.0 ]
}
@test "[downgrade] auch v1.9.0 < v1.10.0 wird als älter erkannt" {
  deploy_ok v1.10.0
  release v1.9.0; S="$(staging v1.9.0 "$W/work/v1.9.0")"
  run root_v2 "$S"
  erwarte 23 "ist älter als v1.10.0"
}
@test "[rollback-feld] älteres Release mit signiertem \"rollback\": true → erlaubt" {
  deploy_ok v1.0.0
  deploy_ok v1.1.0
  release v1.0.0 --rollback; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 0 "ergebnis=erfolgreich"
  [ "$(aktuell)" = releases/v1.0.0 ]
  [ "$(vorher)" = releases/v1.1.0 ]
  jq -e '.rollback == true' /srv/deploy-kit/v2/demo/releases/v1.0.0/manifest.json
}

# ---------------------------------------------------------------- Sperre
@test "[flock] gleichzeitiger Deploy derselben App bricht ab" {
  deploy_ok v1.0.0
  echo 3 > "$W/sleep-apply"
  release v1.1.0; S1="$(staging v1.1.0 "$W/work/v1.1.0")"
  release v1.2.0; S2="$(staging v1.2.0 "$W/work/v1.2.0")"
  root_v2 "$S1" > "$W/erster.out" 2>&1 &
  erster=$!
  for _ in $(seq 50); do grep -q "apply v1.1.0" "$W/log" && break; sleep 0.1; done
  run root_v2 "$S2"
  wait "$erster"
  erwarte 60 "ein anderer Deploy für demo läuft"
  grep -q "ergebnis=erfolgreich" "$W/erster.out"
  [ "$(aktuell)" = releases/v1.1.0 ]
}

# ---------------------------------------------------------------- Hooks und Rückweg
@test "[apply-rueckweg] apply schlägt fehl → zurück auf vorigen Stand, apply+healthcheck des vorigen erneut" {
  deploy_ok v1.0.0; deploy_ok v1.1.0
  : > "$W/log"; touch "$W/fail-apply-v1.2.0"
  release v1.2.0; S="$(staging v1.2.0 "$W/work/v1.2.0")"
  run root_v2 "$S"
  erwarte 41 "ergebnis=apply-fehler, zurück auf v1.1.0"
  [ "$(aktuell)" = releases/v1.1.0 ]
  [ "$(vorher)" = releases/v1.0.0 ]
  [ ! -e /srv/deploy-kit/v2/demo/releases/v1.2.0 ]
  R=/srv/deploy-kit/v2/demo/releases
  [ "$(cat "$W/log")" = "$(printf 'apply v1.2.0 %s/v1.2.0\napply v1.1.0 %s/v1.1.0\nhealth v1.1.0 %s/v1.1.0' "$R" "$R" "$R")" ]
}
@test "[health-rueckweg] healthcheck schlägt fehl → zurück auf vorigen Stand, apply+healthcheck des vorigen erneut" {
  deploy_ok v1.0.0
  : > "$W/log"; touch "$W/fail-health-v1.1.0"
  release v1.1.0; S="$(staging v1.1.0 "$W/work/v1.1.0")"
  run root_v2 "$S"
  erwarte 42 "ergebnis=healthcheck-fehler, zurück auf v1.0.0"
  [ "$(aktuell)" = releases/v1.0.0 ]
  [ -z "$(vorher)" ]
  R=/srv/deploy-kit/v2/demo/releases
  [ "$(cat "$W/log")" = "$(printf 'apply v1.1.0 %s/v1.1.0\nhealth v1.1.0 %s/v1.1.0\napply v1.0.0 %s/v1.0.0\nhealth v1.0.0 %s/v1.0.0' "$R" "$R" "$R" "$R")" ]
}
@test "[health-rueckweg] Rückweg selbst scheitert → Exit 43" {
  deploy_ok v1.0.0
  touch "$W/fail-health-v1.1.0" "$W/fail-health-v1.0.0"
  release v1.1.0; S="$(staging v1.1.0 "$W/work/v1.1.0")"
  run root_v2 "$S"
  erwarte 43 "Rückweg healthcheck v1.0.0 fehlgeschlagen"
  [ "$(aktuell)" = releases/v1.0.0 ]
}
@test "[apply-rueckweg] apply-Zeitlimit greift und führt zum Rückweg" {
  deploy_ok v1.0.0
  conf_setze apply_timeout 1; echo 5 > "$W/sleep-apply"
  release v1.1.0; S="$(staging v1.1.0 "$W/work/v1.1.0")"
  run root_v2 "$S"
  [ "$status" -eq 41 ] || [ "$status" -eq 43 ]
  [ "$(aktuell)" = releases/v1.0.0 ]
}
@test "[hook-apply] apply-Hook für andere schreibbar → abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  chmod o+w "$HOOKS/apply"
  run root_v2 "$S"
  erwarte 40 "apply_hook muss"
  [ ! -s "$W/log" ]
}
@test "[hook-apply] apply-Hook gruppenschreibbar oder nicht root-eigen → abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  chmod g+w "$HOOKS/apply"
  run root_v2 "$S"; erwarte 40 "apply_hook muss"
  chmod g-w "$HOOKS/apply"; chown dk-demo "$HOOKS/apply"
  run root_v2 "$S"; erwarte 40 "apply_hook muss"
}
@test "[hook-apply] Verzeichnis des Hooks für andere schreibbar → abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  chmod o+w "$HOOKS"
  run root_v2 "$S"
  erwarte 40 "apply_hook muss"
}
@test "[hook-health] healthcheck-Hook für andere schreibbar → abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  chmod o+w "$HOOKS/health"
  run root_v2 "$S"
  erwarte 40 "healthcheck_hook muss"
  [ -z "$(aktuell)" ]
}

# ---------------------------------------------------------------- Konfiguration
@test "[conf-unbekannt] unbekannter Konfigurationsschlüssel → abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  echo "health_url=http://example.invalid" >> /etc/deploy-kit/v2/apps/demo.conf
  run root_v2 "$S"
  erwarte 10 "unbekannter Schlüssel"
  run ssh_v2 status
  erwarte 10 "unbekannter Schlüssel"
}
@test "[conf-rechte] Konfiguration für andere schreibbar → abgelehnt" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  chmod 0666 /etc/deploy-kit/v2/apps/demo.conf
  run root_v2 "$S"
  erwarte 10 "muss root gehören"
}
@test "[conf] Konfiguration wird nicht gesourct (Befehlsersetzung bleibt Text)" {
  sed -i "s#^signer=.*#signer=\$(touch /tmp/dk-pwned-conf)#" /etc/deploy-kit/v2/apps/demo.conf
  run ssh_v2 status
  erwarte 10 "signer ungültig"
  [ ! -e /tmp/dk-pwned-conf ]
}

# ---------------------------------------------------------------- Aufbewahren
@test "[aufbewahren] keep_releases hält die letzten N, nie current/previous" {
  conf_setze keep_releases 2
  deploy_ok v1.0.0; deploy_ok v1.1.0; deploy_ok v1.2.0; deploy_ok v1.3.0
  [ "$(find /srv/deploy-kit/v2/demo/releases -mindepth 1 -maxdepth 1 -name 'v*' -printf '%f\n' | sort -V | tr '\n' ' ')" = "v1.2.0 v1.3.0 " ]
  [ "$(aktuell)" = releases/v1.3.0 ]
  [ "$(vorher)" = releases/v1.2.0 ]
}

# ---------------------------------------------------------------- Nachbesserung Prüfrunde 1
@test "[hook-sperre] Hintergrundprozess eines Hooks hält die Sperre nicht (zweiter Deploy geht durch)" {
  deploy_ok v1.0.0
  cat > "$HOOKS/apply" <<H
#!/bin/sh
echo "apply \$DEPLOY_KIT_RELEASE \$1" >> $W/log
if [ "\$DEPLOY_KIT_RELEASE" = v1.1.0 ]; then sleep 30 >/dev/null 2>&1 & fi
exit 0
H
  chmod 0755 "$HOOKS/apply"
  release v1.1.0; S="$(staging v1.1.0 "$W/work/v1.1.0")"
  run root_v2 "$S"; erwarte 0 "ergebnis=erfolgreich"
  release v1.2.0; S2="$(staging v1.2.0 "$W/work/v1.2.0")"
  run root_v2 "$S2"
  pkill -x sleep || true
  erwarte 0 "ergebnis=erfolgreich"
  [ "$(aktuell)" = releases/v1.2.0 ]
}

@test "[replay] gültiges rollback-Manifest nach neuerem Deploy erneut eingespielt → abgelehnt" {
  deploy_ok v1.0.0; deploy_ok v1.1.0
  release v1.0.0 --rollback --name rb; nutzlast "$W/work/rb"
  run ssh_v2 "deploy v1.0.0" "$W/work/rb.tar"; erwarte 0 "ergebnis=erfolgreich"
  deploy_ok v1.2.0
  run ssh_v2 "deploy v1.0.0" "$W/work/rb.tar"
  erwarte 24 "neues Manifest erzeugen und signieren"
  [ "$(aktuell)" = releases/v1.2.0 ]
}
@test "[replay] zurückgenommenes neueres Release erneut eingespielt → abgelehnt" {
  deploy_ok v1.0.0; deploy_ok v1.1.0
  cp "$W/work/v1.1.0.tar" "$W/v110.tar"
  release v1.0.0 --rollback --name rb; nutzlast "$W/work/rb"
  run ssh_v2 "deploy v1.0.0" "$W/work/rb.tar"; erwarte 0 "ergebnis=erfolgreich"
  run ssh_v2 "deploy v1.1.0" "$W/v110.tar"
  erwarte 24 "Manifest wurde bereits angewendet"
  [ "$(aktuell)" = releases/v1.0.0 ]
}
@test "[replay] neu signiertes Manifest für dasselbe Release ist erlaubt; fehlgeschlagener Deploy darf wiederholt werden" {
  deploy_ok v1.0.0; deploy_ok v1.1.0
  release v1.0.0 --rollback --name rb; nutzlast "$W/work/rb"
  run ssh_v2 "deploy v1.0.0" "$W/work/rb.tar"; erwarte 0 "ergebnis=erfolgreich"
  # bewusst neu signiert (anderes not_after) → neues Manifest, wirkt
  release v1.1.0 --not-after 2099-01-01T00:00:00Z --name neu; nutzlast "$W/work/neu"
  run ssh_v2 "deploy v1.1.0" "$W/work/neu.tar"; erwarte 0 "ergebnis=erfolgreich"
  # healthcheck scheitert → Rückweg; dasselbe Manifest danach erneut → erlaubt
  touch "$W/fail-health-v1.2.0"
  release v1.2.0; nutzlast "$W/work/v1.2.0"
  run ssh_v2 "deploy v1.2.0" "$W/work/v1.2.0.tar"; erwarte 42 "healthcheck-fehler"
  rm -f "$W/fail-health-v1.2.0"
  run ssh_v2 "deploy v1.2.0" "$W/work/v1.2.0.tar"; erwarte 0 "ergebnis=erfolgreich"
  [ "$(stat -c '%U %a' /srv/deploy-kit/v2/demo/angewendet)" = "root 644" ]
}

@test "[gleicher-tag] gleiches Tag mit anderem, gültig signiertem Inhalt → Abbruch, alter Inhalt bleibt" {
  deploy_ok v1.0.0
  cp /srv/deploy-kit/v2/demo/releases/v1.0.0/app.tar.gz "$W/alt.tar.gz"
  release v1.0.0 --groesse 99 --name anders; S="$(staging v1.0.0 "$W/work/anders")"
  : > "$W/log"
  run root_v2 "$S"
  erwarte 25 "v1.0.0 ist bereits aktiv, aber mit anderem Inhalt"
  cmp /srv/deploy-kit/v2/demo/releases/v1.0.0/app.tar.gz "$W/alt.tar.gz"
  [ ! -s "$W/log" ]
}

@test "[hook-ausgabe] Hook-Ausgabe geht nur an logger, nicht an den Aufrufer" {
  cp -a /usr/bin/logger "$BATS_TEST_TMPDIR/logger.orig"
  printf '#!/bin/sh\n{ echo "ARGS: $*"; cat; } >> %s/logger.log\n' "$W" > /usr/bin/logger; chmod 0755 /usr/bin/logger
  cat > "$HOOKS/apply" <<H
#!/bin/sh
echo "GEHEIM-AUS-HOOK=synthetisch123"
echo "STDERR-AUS-HOOK" >&2
exit 0
H
  chmod 0755 "$HOOKS/apply"
  release v1.0.0; nutzlast "$W/work/v1.0.0"
  run ssh_v2 "deploy v1.0.0" "$W/work/v1.0.0.tar"
  cp -a "$BATS_TEST_TMPDIR/logger.orig" /usr/bin/logger
  erwarte 0 "ergebnis=erfolgreich"
  [[ "$output" != *"GEHEIM-AUS-HOOK"* && "$output" != *"STDERR-AUS-HOOK"* ]]
  grep -q "GEHEIM-AUS-HOOK=synthetisch123" "$W/logger.log"
  grep -q "STDERR-AUS-HOOK" "$W/logger.log"
}

@test "[hook-symlink] Hook unter einem Symlink-Pfad → abgelehnt, Meldung nennt den Grund" {
  mkdir -p /opt/dk-echt; cp "$HOOKS/apply" /opt/dk-echt/apply; ln -sfn /opt/dk-echt /opt/dk-link
  conf_setze apply_hook /opt/dk-link/apply
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  rm -rf /opt/dk-link /opt/dk-echt
  erwarte 40 "apply_hook /opt/dk-link/apply liegt unter einem Symlink"
  [ ! -s "$W/log" ]
}

# Signiertes, aber fehlerhaftes Manifest: $1 jq-Ausdruck auf manifest.json; Ergebnis in $W/work/v1.0.0
manifest_kaputt() {
  release v1.0.0; local D="$W/work/v1.0.0"
  jq -c "$1" "$D/manifest.json" > "$D/m"; mv "$D/m" "$D/manifest.json"
  signiere "$D"; chmod a+r "$D/manifest.json" "$D/manifest.sig"
}
@test "[manifest-objekt] Manifest ist kein JSON-Objekt → abgelehnt" {
  manifest_kaputt '[.]'
  S="$(staging v1.0.0 "$W/work/v1.0.0")"; run root_v2 "$S"
  erwarte 21 "Manifest ist kein JSON-Objekt"
}
@test "[manifest-felder] unbekanntes Feld im Manifest → abgelehnt" {
  manifest_kaputt '.extra = 1'
  S="$(staging v1.0.0 "$W/work/v1.0.0")"; run root_v2 "$S"
  erwarte 21 "Manifest enthält unbekannte Felder"
}
@test "[manifest-commit] Commit nicht 40 Hex-Zeichen → abgelehnt" {
  manifest_kaputt '.commit = "abc123"'
  S="$(staging v1.0.0 "$W/work/v1.0.0")"; run root_v2 "$S"
  erwarte 21 "Manifest-Commit ungültig"
}
@test "[manifest-not-after] not_after nicht im Format YYYY-MM-DDTHH:MM:SSZ → abgelehnt" {
  manifest_kaputt '.not_after = "2099-01-01"'
  S="$(staging v1.0.0 "$W/work/v1.0.0")"; run root_v2 "$S"
  erwarte 21 "not_after ungültig"
}
@test "[manifest-rollback] rollback nicht true/false → abgelehnt" {
  manifest_kaputt '.rollback = "ja"'
  S="$(staging v1.0.0 "$W/work/v1.0.0")"; run root_v2 "$S"
  erwarte 21 "rollback muss true/false sein"
}
@test "[manifest-dateiliste] Dateiliste leer, mit Zusatzfeld oder doppeltem Namen → abgelehnt" {
  manifest_kaputt '.files = []'
  S="$(staging v1.0.0 "$W/work/v1.0.0")"; run root_v2 "$S"
  erwarte 21 "Dateiliste im Manifest ungültig"
  manifest_kaputt '.files[0].mode = "0755"'
  S="$(staging v1.0.0 "$W/work/v1.0.0")"; run root_v2 "$S"
  erwarte 21 "Dateiliste im Manifest ungültig"
  manifest_kaputt '.files += [.files[0]]'
  S="$(staging v1.0.0 "$W/work/v1.0.0")"; run root_v2 "$S"
  erwarte 21 "Dateiliste im Manifest ungültig"
}
@test "[manifest-dateiname] unzulässiger Dateiname im Manifest → abgelehnt" {
  manifest_kaputt '.files[0].name = "../app.tar.gz"'
  S="$(staging v1.0.0 "$W/work/v1.0.0")"; run root_v2 "$S"
  erwarte 21 "unzulässiger Dateiname im Manifest"
}
@test "[manifest-pruefsumme] Prüfsumme nicht 64 kleine Hex-Zeichen → abgelehnt" {
  manifest_kaputt '.files[0].sha256 |= ascii_upcase'
  S="$(staging v1.0.0 "$W/work/v1.0.0")"; run root_v2 "$S"
  erwarte 21 "Prüfsumme/Größe im Manifest ungültig"
}

# ---------------------------------------------------------------- Abbruch der Verbindung (Issue #9)
# apply für v1.1.0 schreibt die PID von deploy-kit-v2 nach $W/pid und wartet auf $W/weiter (höchstens 10 s).
# Elternprozess des Hooks ist timeout, dessen Elternprozess deploy-kit-v2.
wartender_apply() {
  cat > "$HOOKS/apply" <<H
#!/bin/sh
echo "apply \$DEPLOY_KIT_RELEASE \$1" >> $W/log
if [ "\$DEPLOY_KIT_RELEASE" = v1.1.0 ]; then
  ps -o ppid= -p \$PPID | tr -d ' ' > $W/pid.neu && mv $W/pid.neu $W/pid
  i=0; while [ ! -e $W/weiter ] && [ \$i -lt 100 ]; do sleep 0.1; i=\$((i + 1)); done
fi
exit 0
H
  chmod 0755 "$HOOKS/apply"
}
# Startet den Deploy von v1.1.0 im Hintergrund (Ausgabe $W/out), wartet auf den apply-Hook, schickt Signal $1.
deploy_mit_signal() {
  wartender_apply
  release v1.1.0; S="$(staging v1.1.0 "$W/work/v1.1.0")"
  root_v2 "$S" > "$W/out" 2>&1 &
  local pid=$!
  for _ in $(seq 100); do [ -s "$W/pid" ] && break; sleep 0.1; done
  [ -s "$W/pid" ]
  kill "-$1" "$(cat "$W/pid")"
  touch "$W/weiter"
  rc=0; wait "$pid" || rc=$?
  cat "$W/out"
}

@test "[signal-ignorieren] Leser schließt die Ausgabe, apply scheitert → Rückweg läuft trotzdem (Exit 41)" {
  deploy_ok v1.0.0
  : > "$W/log"; touch "$W/fail-apply-v1.1.0"
  release v1.1.0; S="$(staging v1.1.0 "$W/work/v1.1.0")"
  mkfifo "$W/fifo"
  root_v2 "$S" > "$W/fifo" 2>&1 &
  pid=$!
  # Leser öffnet und schließt sofort: jede spätere Ausgabe von deploy-kit-v2 trifft eine geschlossene Gegenseite.
  exec {leser}< "$W/fifo"; exec {leser}<&-  # nicht fd 3 (TAP-Ausgabe von bats)
  rc=0; wait "$pid" || rc=$?
  R=/srv/deploy-kit/v2/demo/releases
  echo "rc=$rc current=$(aktuell)"; cat "$W/log"
  [ "$(aktuell)" = releases/v1.0.0 ]
  [ ! -e "$R/v1.1.0" ]
  [ "$(cat "$W/log")" = "$(printf 'apply v1.1.0 %s/v1.1.0\napply v1.0.0 %s/v1.0.0\nhealth v1.0.0 %s/v1.0.0' "$R" "$R" "$R")" ]
  [ "$rc" -eq 41 ]
}
@test "[signal-ignorieren] HUP während des Deploys wird ignoriert → Deploy läuft zu Ende" {
  deploy_ok v1.0.0
  deploy_mit_signal HUP
  echo "rc=$rc"
  [ "$rc" -eq 0 ]
  grep -q "ergebnis=erfolgreich" "$W/out"
  [ "$(aktuell)" = releases/v1.1.0 ]
  [ "$(wc -l < /srv/deploy-kit/v2/demo/angewendet)" -eq 2 ]
}
@test "[signal-rueckweg] TERM während des Deploys → Rückweg auf den vorigen Stand (Exit 44), Sperre frei, Manifest nicht verbraucht" {
  deploy_ok v1.0.0
  : > "$W/log"
  deploy_mit_signal TERM
  R=/srv/deploy-kit/v2/demo/releases
  echo "rc=$rc"; cat "$W/log"
  [ "$(aktuell)" = releases/v1.0.0 ]
  [ -z "$(vorher)" ]
  [ ! -e "$R/v1.1.0" ]
  [ "$(cat "$W/log")" = "$(printf 'apply v1.1.0 %s/v1.1.0\napply v1.0.0 %s/v1.0.0\nhealth v1.0.0 %s/v1.0.0' "$R" "$R" "$R")" ]
  [ "$rc" -eq 44 ]
  grep -q "ergebnis=abgebrochen, zurück auf v1.0.0" "$W/out"
  [ "$(wc -l < /srv/deploy-kit/v2/demo/angewendet)" -eq 1 ]
  # Sperre frei und Manifest nicht als angewendet vermerkt: derselbe Deploy gelingt danach.
  S="$(staging v1.1.0 "$W/work/v1.1.0")"
  run root_v2 "$S"
  erwarte 0 "ergebnis=erfolgreich"
  [ "$(aktuell)" = releases/v1.1.0 ]
}

@test "[signal-hook] Hooks erben HUP/PIPE nicht als ignoriert (Standard-Signalbehandlung)" {
  # SigIgn der Hook-Shell selbst (/proc/$$, nicht die eines Kindprozesses); erwartet: kein Signal ignoriert.
  cat > "$HOOKS/apply" <<H
#!/bin/sh
echo "apply \$DEPLOY_KIT_RELEASE \$1" >> $W/log
sed -n 's/^SigIgn:[[:space:]]*//p' /proc/\$\$/status > $W/sigign
exit 0
H
  chmod 0755 "$HOOKS/apply"
  deploy_ok v1.0.0
  echo "SigIgn im apply-Hook: $(cat "$W/sigign")"
  [ "$(cat "$W/sigign")" = 0000000000000000 ]
}

# ---------------------------------------------------------------- Sperrverzeichnis (Issue #11)
@test "[sperre-ort] fremder Benutzer legt die Sperrdatei am alten Ort /run/lock an → Deploy läuft trotzdem" {
  install -d -m 1777 /run/lock
  runuser -u nobody -- sh -c ': > /run/lock/deploy-kit-v2-demo.lock'
  # Das Sperrverzeichnis selbst kann ein fremder Benutzer nicht anlegen (/run gehört root, 0755).
  run runuser -u nobody -- mkdir /run/deploy-kit-v2
  [ "$status" -ne 0 ]
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  run root_v2 "$S"
  erwarte 0 "ergebnis=erfolgreich"
  [ "$(aktuell)" = releases/v1.0.0 ]
}
@test "[sperre-verzeichnis] Sperrverzeichnis fremder Eigentümer, für andere schreibbar oder Symlink → Abbruch mit Grund" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  install -d -o nobody -m 0755 /run/deploy-kit-v2
  run root_v2 "$S"; erwarte 10 "/run/deploy-kit-v2 muss root gehören"
  chown root /run/deploy-kit-v2; chmod 0777 /run/deploy-kit-v2
  run root_v2 "$S"; erwarte 10 "/run/deploy-kit-v2 muss root gehören"
  rmdir /run/deploy-kit-v2; install -d -m 0755 "$W/anderswo"; ln -s "$W/anderswo" /run/deploy-kit-v2
  run root_v2 "$S"; erwarte 10 "/run/deploy-kit-v2 muss root gehören"
  rm /run/deploy-kit-v2
  [ -z "$(aktuell)" ]
  [ ! -s "$W/log" ]
}
@test "[sperre-verzeichnis] Sperrverzeichnis ist eine reguläre root-Datei → Abbruch mit Grund (Exit 10), nichts geändert" {
  release v1.0.0; S="$(staging v1.0.0 "$W/work/v1.0.0")"
  install -o root -g root -m 0644 /dev/null /run/deploy-kit-v2
  run root_v2 "$S"; erwarte 10 "/run/deploy-kit-v2 muss root gehören"
  [ -f /run/deploy-kit-v2 ] && [ ! -s /run/deploy-kit-v2 ]
  [ -z "$(aktuell)" ]
  [ ! -s "$W/log" ]
  [ -z "$(find /srv/deploy-kit/v2/demo/releases -mindepth 1 -maxdepth 1)" ]
}
