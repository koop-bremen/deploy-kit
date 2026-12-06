# shellcheck shell=bash
# Gemeinsame Hilfen für die bats-Tests von deploy-kit v2. Läuft nur im Testcontainer (root, debian:13).
# DK_SRC zeigt auf die zu testende Kopie des Repos (Standard /src; rot-gruen.sh setzt eine mutierte Kopie).

DK_SRC="${DK_SRC:-/src}"
W=/var/tmp/dk-test              # Steuerdateien der Test-Hooks und Arbeitsdateien (für dk-demo lesbar)
HOOKS=/opt/dk-test              # Test-Hooks (root, 0755)
COMMIT=0123456789abcdef0123456789abcdef01234567
SSH_V2=/usr/local/bin/deploy-kit-ssh-v2
ROOT_V2=/usr/local/sbin/deploy-kit-v2

[[ -f /.dockerenv || "${DK_IM_CONTAINER:-}" == 1 ]] || { echo "Tests nur im Testcontainer ausführen (v2/tests/run-v2.sh)" >&2; exit 99; }

schluessel() { # einmal je Datei: Signierschlüssel (test-signer) und fremder Schlüssel (anderer)
  K="$BATS_FILE_TMPDIR/keys"
  if [[ ! -f "$K/signer" ]]; then
    mkdir -p "$K"
    ssh-keygen -q -t ed25519 -N '' -C test-signer -f "$K/signer"
    ssh-keygen -q -t ed25519 -N '' -C anderer -f "$K/anderer"
  fi
}

zuruecksetzen() {
  rm -rf /srv/deploy-kit/v2 /etc/deploy-kit/v2 /var/lib/deploy-kit/v2 /usr/local/lib/deploy-kit-v2 "$W" "$HOOKS"
  rm -rf /run/deploy-kit-v2
  rm -f /etc/sudoers.d/deploy-kit-v2-* /run/lock/deploy-kit-v2-* /usr/local/sbin/deploy-kit-v2 /usr/local/bin/deploy-kit-ssh-v2
  local u; for u in dk-demo dk-andere; do if id "$u" >/dev/null 2>&1; then userdel "$u"; fi; done
}

hooks_anlegen() {
  install -d -o root -g root -m 0755 "$HOOKS"
  install -d -m 0755 "$W" "$W/work"
  local h
  for h in apply health; do
    cat > "$HOOKS/$h" <<EOF
#!/bin/sh
echo "$h \$DEPLOY_KIT_RELEASE \$1" >> $W/log
if [ -e $W/sleep-$h ]; then sleep "\$(cat $W/sleep-$h)"; fi
if [ -e "$W/fail-$h-\$DEPLOY_KIT_RELEASE" ]; then exit 1; fi
exit 0
EOF
    chown root:root "$HOOKS/$h"; chmod 0755 "$HOOKS/$h"
  done
  : > "$W/log"
}

installieren() { # App demo mit Deploy-User dk-demo
  "$DK_SRC/v2/server/install-v2.sh" demo --deploy-user dk-demo --signer test-signer \
    --apply "$HOOKS/apply" --healthcheck "$HOOKS/health" --ausfuehren >/dev/null
  printf 'test-signer %s\nanderer %s\n' "$(cat "$K/signer.pub")" "$(cat "$K/anderer.pub")" > /etc/deploy-kit/v2/allowed_signers
}

standard_setup() { schluessel; zuruecksetzen; hooks_anlegen; installieren; }

conf_setze() { # $1 Schlüssel, $2 Wert (ersetzt oder ergänzt)
  local c=/etc/deploy-kit/v2/apps/demo.conf
  if grep -q "^$1=" "$c"; then sed -i "s#^$1=.*#$1=$2#" "$c"; else echo "$1=$2" >> "$c"; fi
}

# Release-Verzeichnis $W/work/<name> mit zwei Artefakten, Manifest und Signatur.
# Optionen: --app X, --release X, --rollback, --not-after ISO, --ns NAMESPACE, --key DATEI, --groesse BYTES
release() {
  local tag="$1"; shift
  local app=demo rel="$tag" rb="" na="" ns="" key="$K/signer" groesse=64 name="$tag"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --app) app="$2"; shift 2 ;; --release) rel="$2"; shift 2 ;; --rollback) rb=--rollback; shift ;;
      --not-after) na="$2"; shift 2 ;; --ns) ns="$2"; shift 2 ;; --key) key="$2"; shift 2 ;;
      --groesse) groesse="$2"; shift 2 ;; --name) name="$2"; shift 2 ;;
      *) echo "release: unbekannt $1" >&2; return 1 ;;
    esac
  done
  local d="$W/work/$name"
  rm -rf "$d"; mkdir -p "$d"
  head -c "$groesse" /dev/urandom > "$d/app.tar.gz"
  echo "$tag" > "$d/VERSION.txt"
  # shellcheck disable=SC2086
  "$DK_SRC/v2/bin/deploy-kit-v2-manifest" $rb "$app" "$rel" "$COMMIT" "$d/app.tar.gz" "$d/VERSION.txt" > "$d/manifest.json"
  if [[ -n "$na" ]]; then jq -S -c --arg na "$na" '.not_after = $na' "$d/manifest.json" > "$d/m" && mv "$d/m" "$d/manifest.json"; fi
  signiere "$d" "${ns:-deploy-kit-v2@$app}" "$key"
  chmod -R a+rX "$d"
}

signiere() { # $1 Verzeichnis, $2 Namespace, $3 Schlüssel
  rm -f "$1/manifest.sig"
  ssh-keygen -q -Y sign -f "${3:-$K/signer}" -n "${2:-deploy-kit-v2@demo}" < "$1/manifest.json" > "$1/manifest.sig"
}

nutzlast() { # $1 Verzeichnis, weitere Argumente: Einträge (Standard: alle drei Standarddateien)
  local d="$1"; shift
  if [[ $# -eq 0 ]]; then set -- manifest.json manifest.sig app.tar.gz VERSION.txt; fi
  tar -C "$d" -cf "$d.tar" "$@"
  chmod a+r "$d.tar"
}

# Über den Forced Command (wie sshd ihn aufruft): $1 SSH_ORIGINAL_COMMAND, $2 Nutzlast-Datei (oder /dev/null)
ssh_v2() { runuser -u dk-demo -- env -i PATH=/usr/bin:/bin SSH_ORIGINAL_COMMAND="$1" "$SSH_V2" "${3:-demo}" < "${2:-/dev/null}"; }

# stagingdir wie der Forced Command anlegen (als dk-demo) und Dateien hineinkopieren; gibt den Pfad aus.
staging() { # $1 Tag, $2 Quellverzeichnis, weitere: Dateien (Standard: alle)
  local tag="$1" src="$2" s f; shift 2
  if [[ $# -eq 0 ]]; then set -- manifest.json manifest.sig app.tar.gz VERSION.txt; fi
  s="$(runuser -u dk-demo -- mktemp -d "/var/lib/deploy-kit/v2/demo/staging/$tag.XXXXXXXX")"
  for f in "$@"; do runuser -u dk-demo -- cp "$src/$f" "$s/$f"; done
  echo "$s"
}

# Root-Programm über das echte sudo als dk-demo
root_v2() { runuser -u dk-demo -- sudo -n "$ROOT_V2" deploy demo "$1" < /dev/null; }

aktuell() { readlink /srv/deploy-kit/v2/demo/current || true; }
vorher() { readlink /srv/deploy-kit/v2/demo/previous || true; }

deploy_ok() { # Release bauen und über den Forced Command ausrollen; muss gelingen
  release "$1" "${@:2}"; nutzlast "$W/work/$1"
  ssh_v2 "deploy $1" "$W/work/$1.tar" >/dev/null 2>&1 || { echo "Vorbereitung: deploy $1 fehlgeschlagen" >&2; return 1; }
}

# Prüft Exit-Code und Meldung; bei Abweichung Ausgabe zeigen.
# shellcheck disable=SC2154  # status und output setzt bats (run)
erwarte() { # $1 Exit-Code, $2 fester Text in der Ausgabe
  if [[ "$status" -ne "$1" ]] || [[ "$output" != *"$2"* ]]; then
    echo "erwartet: exit $1 mit »$2«; erhalten: exit $status" >&2; echo "$output" >&2; return 1
  fi
}
