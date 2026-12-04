#!/usr/bin/env bats
# Ende zu Ende über den Forced Command deploy-kit-ssh-v2 (SSH wird nicht aufgebaut: SSH_ORIGINAL_COMMAND + stdin).
# Testnamen beginnen mit [id]; die id verknüpft den Test mit der Prüfung "# PRUEFUNG:<id>" (rot-gruen.tsv).

load helpers

setup() { standard_setup; }

@test "[gueltig] gültiger Deploy: Release abgelegt, current/previous, Hooks, Rechte, staging leer" {
  deploy_ok v1.0.0
  release v1.1.0; nutzlast "$W/work/v1.1.0"
  run ssh_v2 "deploy v1.1.0" "$W/work/v1.1.0.tar"
  erwarte 0 "ergebnis=erfolgreich"
  [[ "$output" == *"app=demo release=v1.1.0 commit=$COMMIT"* ]]
  [ "$(aktuell)" = releases/v1.1.0 ]
  [ "$(vorher)" = releases/v1.0.0 ]
  R=/srv/deploy-kit/v2/demo/releases/v1.1.0
  cmp "$R/app.tar.gz" "$W/work/v1.1.0/app.tar.gz"
  [ "$(stat -c '%U %a' "$R")" = "root 755" ]
  [ "$(stat -c '%U %a' "$R/app.tar.gz")" = "root 644" ]
  grep -qx "apply v1.1.0 $R" "$W/log"
  grep -qx "health v1.1.0 $R" "$W/log"
  [ -z "$(ls -A /var/lib/deploy-kit/v2/demo/staging)" ]
  run ssh_v2 status
  [ "$status" -eq 0 ]
  [ "$output" = "$(printf 'current=v1.1.0\nprevious=v1.0.0')" ]
}

@test "[gueltig] gleiches Release erneut: unverändert, kein Hook" {
  deploy_ok v1.0.0
  : > "$W/log"
  run ssh_v2 "deploy v1.0.0" "$W/work/v1.0.0.tar"
  erwarte 0 "bereits aktiv"
  [ ! -s "$W/log" ]
}

kommando_abgelehnt() {
  release v1.0.0; nutzlast "$W/work/v1.0.0"
  run ssh_v2 "$1" "$W/work/v1.0.0.tar"
  erwarte 2 "deploy-kit-ssh-v2: demo FEHLER: Kommando nicht erlaubt"
  [ ! -e /tmp/dk-pwned ]
  [ -z "$(aktuell)" ]
  [ -z "$(ls -A /var/lib/deploy-kit/v2/demo/staging)" ]
}
@test "[ssh-kommando] Injection mit ;" { kommando_abgelehnt 'deploy v1.0.0;touch /tmp/dk-pwned'; }
@test "[ssh-kommando] Injection mit \$( )" { kommando_abgelehnt 'deploy $(touch /tmp/dk-pwned)'; }
@test "[ssh-kommando] Injection mit Zeilenumbruch" { kommando_abgelehnt "$(printf 'deploy v1.0.0\ntouch /tmp/dk-pwned')"; }
@test "[ssh-kommando] zweites Argument" { kommando_abgelehnt 'deploy v1.0.0 v1.0.1'; }
@test "[ssh-kommando] Backticks und Pipe" { kommando_abgelehnt 'deploy `touch /tmp/dk-pwned`|sh'; }
@test "[ssh-kommando] fremdes Kommando (rollback, Shell, leer, status mit Argument)" {
  for k in rollback 'sh -c id' '' 'status demo' 'deploy'; do kommando_abgelehnt "$k"; done
}

@test "[ssh-app-regex] App-Name aus authorized_keys mit Sonderzeichen abgelehnt" {
  run ssh_v2 status /dev/null 'demo;id'
  erwarte 2 "ungültiger App-Name"
}
@test "[ssh-app-conf] App ohne Konfiguration abgelehnt" {
  run ssh_v2 status /dev/null andere
  erwarte 2 "App nicht eingerichtet"
}

@test "[ssh-tag-regex] Tag ohne vX.Y.Z-Form abgelehnt (v1.0, 1.0.0, v1.0.0-rc1, V1.0.0)" {
  release v1.0.0; nutzlast "$W/work/v1.0.0"
  for t in v1.0 1.0.0 v1.0.0-rc1 V1.0.0 v1.0.0.0 v1.0.x "v1.0.0;id" "\$(id)"; do
    run ssh_v2 "deploy $t" "$W/work/v1.0.0.tar"
    erwarte 2 "deploy-kit-ssh-v2: demo FEHLER: ungültiger Tag"
  done
  [ -z "$(aktuell)" ]
}

@test "[ssh-groesse] Nutzlast über max_payload_mb abgelehnt" {
  conf_setze max_payload_mb 1
  release v1.0.0 --groesse 1100000; nutzlast "$W/work/v1.0.0"
  run ssh_v2 "deploy v1.0.0" "$W/work/v1.0.0.tar"
  erwarte 31 "deploy-kit-ssh-v2: demo FEHLER: Nutzlast größer als 1 MiB"
  [ -z "$(aktuell)" ]
}
@test "[ssh-groesse] Positivkontrolle: knapp unter der Grenze geht durch" {
  conf_setze max_payload_mb 1
  release v1.0.0 --groesse 1000000; nutzlast "$W/work/v1.0.0"
  run ssh_v2 "deploy v1.0.0" "$W/work/v1.0.0.tar"
  erwarte 0 "ergebnis=erfolgreich"
}

@test "[ssh-tar-name] tar mit ../ abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"; mkdir -p "$D/sub"
  tar -C "$D/sub" -P -cf "$D.tar" ../manifest.json ../manifest.sig ../app.tar.gz ../VERSION.txt
  run ssh_v2 "deploy v1.0.0" "$D.tar"
  erwarte 30 "deploy-kit-ssh-v2: demo FEHLER: unzulässiger Name"
  [ ! -e /var/lib/deploy-kit/v2/demo/manifest.json ]
}
@test "[ssh-tar-name] tar mit absolutem Pfad abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"
  tar -P -cf "$D.tar" "$D/manifest.json" "$D/manifest.sig" "$D/app.tar.gz" "$D/VERSION.txt"
  run ssh_v2 "deploy v1.0.0" "$D.tar"
  erwarte 30 "deploy-kit-ssh-v2: demo FEHLER: unzulässiger Name"
}
@test "[ssh-tar-name] tar mit Unterverzeichnis abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"; mkdir -p "$D/x"; cp "$D/VERSION.txt" "$D/x/"
  tar -C "$D" -cf "$D.tar" manifest.json manifest.sig app.tar.gz VERSION.txt x/VERSION.txt
  run ssh_v2 "deploy v1.0.0" "$D.tar"
  erwarte 30 "deploy-kit-ssh-v2: demo FEHLER: unzulässiger Name"
}
@test "[ssh-tar-typ] tar mit Symlink abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"; rm "$D/VERSION.txt"; ln -s /etc/shadow "$D/VERSION.txt"
  nutzlast "$D"
  run ssh_v2 "deploy v1.0.0" "$D.tar"
  erwarte 30 "deploy-kit-ssh-v2: demo FEHLER: Nutzlast enthält Nicht-Dateien"
}
@test "[ssh-tar-typ] tar mit Hardlink abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"; rm "$D/VERSION.txt"; ln "$D/app.tar.gz" "$D/VERSION.txt"
  nutzlast "$D"
  tar -tvf "$D.tar" | grep -q '^h'
  run ssh_v2 "deploy v1.0.0" "$D.tar"
  erwarte 30 "deploy-kit-ssh-v2: demo FEHLER: Nutzlast enthält Nicht-Dateien"
}
@test "[ssh-tar-typ] tar mit Gerätedatei abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"; rm "$D/VERSION.txt"; mknod "$D/VERSION.txt" c 1 3
  nutzlast "$D"
  run ssh_v2 "deploy v1.0.0" "$D.tar"
  erwarte 30 "deploy-kit-ssh-v2: demo FEHLER: Nutzlast enthält Nicht-Dateien"
}

@test "[ssh-zusatz] zusätzliche Datei in der Nutzlast abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"; echo böse > "$D/evil.sh"
  nutzlast "$D" manifest.json manifest.sig app.tar.gz VERSION.txt evil.sh
  run ssh_v2 "deploy v1.0.0" "$D.tar"
  erwarte 30 "deploy-kit-ssh-v2: demo FEHLER: Datei nicht im Manifest"
  [ -z "$(aktuell)" ]
}
@test "[ssh-fehlt] fehlende Datei in der Nutzlast abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"
  nutzlast "$D" manifest.json manifest.sig app.tar.gz
  run ssh_v2 "deploy v1.0.0" "$D.tar"
  erwarte 30 "deploy-kit-ssh-v2: demo FEHLER: Datei aus dem Manifest fehlt"
}
@test "[ssh-fehlt] fehlende Signatur in der Nutzlast abgelehnt" {
  release v1.0.0; D="$W/work/v1.0.0"
  nutzlast "$D" manifest.json app.tar.gz VERSION.txt
  run ssh_v2 "deploy v1.0.0" "$D.tar"
  erwarte 30 "deploy-kit-ssh-v2: demo FEHLER: Datei aus dem Manifest fehlt"
  [ -z "$(aktuell)" ]
}

@test "[staging-weg] staging wird auch bei Ablehnung durch deploy-kit-v2 entfernt" {
  release v1.0.0 --ns deploy-kit-v2@andere; nutzlast "$W/work/v1.0.0"
  run ssh_v2 "deploy v1.0.0" "$W/work/v1.0.0.tar"
  erwarte 20 "deploy-kit-v2: demo FEHLER: Signatur ungültig"
  [ -z "$(ls -A /var/lib/deploy-kit/v2/demo/staging)" ]
}
