#!/usr/bin/env bats
# install-v2.sh: Trockenlauf, Idempotenz, visudo-Prüfung, v1 bleibt unverändert, Vorlage der authorized_keys-Zeile.

load helpers

INST() { "$DK_SRC/v2/server/install-v2.sh" demo --deploy-user dk-demo --signer test-signer \
  --apply "$HOOKS/apply" --healthcheck "$HOOKS/health" "$@"; }

# Fingerabdruck aller Pfade, die install-v2.sh anlegt (Inhalt, Eigentümer, Rechte, Symlinks)
zustand() {
  { getent passwd dk-demo || true
    getent shadow dk-demo | cut -d: -f1,2 || true
    find /etc/deploy-kit /etc/sudoers.d /var/lib/deploy-kit /srv/deploy-kit /usr/local/lib/deploy-kit-v2 \
         /usr/local/sbin /usr/local/bin -xdev -printf '%p %u:%g %m %y %l\n' 2>/dev/null | sort
    find /etc/deploy-kit /etc/sudoers.d /usr/local/lib/deploy-kit-v2 /usr/local/sbin /usr/local/bin \
         -xdev -type f -exec sha256sum {} + 2>/dev/null | sort -k2
  }
}

setup() { schluessel; zuruecksetzen; hooks_anlegen; }

@test "[install-trocken] ohne --ausfuehren ändert nichts und zeigt die Schritte" {
  vorher="$(zustand)"
  run INST
  [ "$status" -eq 0 ]
  [[ "$output" == *"WÜRDE: useradd"* ]]
  [[ "$output" == *"Trockenlauf – nichts geändert"* ]]
  [ "$(zustand)" = "$vorher" ]
  ! id dk-demo
}

@test "[install-idempotent] zweimal hintereinander: zweiter Lauf ändert nichts" {
  run INST --ausfuehren
  [ "$status" -eq 0 ]
  eins="$(zustand)"
  run INST --ausfuehren
  [ "$status" -eq 0 ]
  [ "$(zustand)" = "$eins" ]
  [[ "$output" == *"= /etc/deploy-kit/v2/apps/demo.conf unverändert"* ]]
  [[ "$output" == *"= /etc/sudoers.d/deploy-kit-v2-demo unverändert"* ]]
  [[ "$output" == *"= Benutzer dk-demo existiert"* ]]
}

@test "[install-ergebnis] angelegte Dateien: sudoers genau eine Zeile (visudo -cf ok), Rechte, Benutzer" {
  run INST --ausfuehren
  [ "$status" -eq 0 ]
  [ "$(cat /etc/sudoers.d/deploy-kit-v2-demo)" = "dk-demo ALL=(root) NOPASSWD: /usr/local/sbin/deploy-kit-v2 deploy demo *" ]
  visudo -cf /etc/sudoers.d/deploy-kit-v2-demo
  [ "$(stat -c '%U %a' /etc/sudoers.d/deploy-kit-v2-demo)" = "root 440" ]
  [ "$(stat -c '%U %a' /etc/deploy-kit/v2/apps/demo.conf)" = "root 644" ]
  [ "$(stat -c '%U %a' /etc/deploy-kit/v2/allowed_signers)" = "root 644" ]
  [ "$(stat -c '%U %a' /var/lib/deploy-kit/v2/demo)" = "root 755" ]
  [ "$(stat -c '%U %a' /var/lib/deploy-kit/v2/demo/.ssh/authorized_keys)" = "root 644" ]
  [ ! -s /var/lib/deploy-kit/v2/demo/.ssh/authorized_keys ]
  [ "$(stat -c '%U %a' /var/lib/deploy-kit/v2/demo/staging)" = "dk-demo 700" ]
  [ "$(stat -c '%U %a' /srv/deploy-kit/v2/demo/releases)" = "root 755" ]
  [ "$(getent passwd dk-demo | cut -d: -f6,7)" = "/var/lib/deploy-kit/v2/demo:/bin/sh" ]
  [ "$(getent shadow dk-demo | cut -d: -f2)" = "*" ]
  # dk-demo darf über sudo genau deploy-kit-v2 deploy demo …, sonst nichts
  runuser -u dk-demo -- sudo -n -l /usr/local/sbin/deploy-kit-v2 deploy demo /x
  ! runuser -u dk-demo -- sudo -n -l /usr/local/sbin/deploy-kit-v2 deploy andere /x
  ! runuser -u dk-demo -- sudo -n -l /bin/sh
}

@test "[install-visudo] visudo -cf lehnt ab → sudoers wird nicht installiert, Abbruch" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho "visudo: Syntaxfehler (Test)" >&2\nexit 1\n' > "$BATS_TEST_TMPDIR/bin/visudo"
  chmod +x "$BATS_TEST_TMPDIR/bin/visudo"
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run INST --ausfuehren
  [ "$status" -eq 4 ]
  [[ "$output" == *"visudo -cf lehnt"* ]]
  [ ! -e /etc/sudoers.d/deploy-kit-v2-demo ]
}

@test "[install-abweichung] vorhandene Konfiguration mit anderem Inhalt wird nicht überschrieben" {
  INST --ausfuehren >/dev/null
  echo "# von Hand" >> /etc/deploy-kit/v2/apps/demo.conf
  vorher="$(sha256sum /etc/deploy-kit/v2/apps/demo.conf)"
  run INST --ausfuehren
  [ "$status" -eq 3 ]
  [ "$(sha256sum /etc/deploy-kit/v2/apps/demo.conf)" = "$vorher" ]
}

@test "[install-v1] v1-Installation bleibt unverändert (Prüfsummen), andere v2-App auch" {
  # v1 wie dokumentiert einrichten
  ssh-keygen -q -t ed25519 -N '' -C ci -f "$BATS_TEST_TMPDIR/ci"
  echo "operator $(cat "$K/signer.pub")" > "$BATS_TEST_TMPDIR/signers"
  "$DK_SRC/server/install.sh" kit >/dev/null
  mkdir -p /srv/demo1
  "$DK_SRC/server/install.sh" app demo1 --base /srv/demo1 --run-user demo1 \
    --ci-key "$BATS_TEST_TMPDIR/ci.pub" --signer "$BATS_TEST_TMPDIR/signers" >/dev/null
  # zweite v2-App
  "$DK_SRC/v2/server/install-v2.sh" zweite --deploy-user dk-andere --signer test-signer \
    --apply "$HOOKS/apply" --healthcheck "$HOOKS/health" --ausfuehren >/dev/null
  v1() { find /usr/local/sbin/deploy-kit /usr/local/bin/deploy-kit-ssh /etc/sudoers.d/deploy-kit /etc/deploy-kit/demo1 \
           /home/deploy /srv/demo1 /var/log/deploy-kit -printf '%p %u:%g %m\n' | sort
         find /usr/local/sbin/deploy-kit /usr/local/bin/deploy-kit-ssh /etc/sudoers.d/deploy-kit /etc/deploy-kit/demo1 \
           /home/deploy -type f -exec sha256sum {} + | sort -k2
         find /etc/deploy-kit/v2/apps/zweite.conf /etc/sudoers.d/deploy-kit-v2-zweite /var/lib/deploy-kit/v2/zweite \
           /srv/deploy-kit/v2/zweite -printf '%p %u:%g %m\n' | sort
         sha256sum /etc/deploy-kit/v2/apps/zweite.conf /etc/sudoers.d/deploy-kit-v2-zweite; }
  vorher="$(v1)"
  run INST --ausfuehren; [ "$status" -eq 0 ]
  run INST --ausfuehren; [ "$status" -eq 0 ]
  [ "$(v1)" = "$vorher" ]
  # v1-Programme sind weiterhin die aus dem Repo
  cmp "$DK_SRC/server/deploy-kit" /usr/local/sbin/deploy-kit
  cmp "$DK_SRC/server/deploy-kit-ssh" /usr/local/bin/deploy-kit-ssh
  rm -rf /etc/deploy-kit/demo1 /srv/demo1 /home/deploy /var/log/deploy-kit /etc/sudoers.d/deploy-kit \
         /usr/local/sbin/deploy-kit /usr/local/bin/deploy-kit-ssh
  userdel deploy; userdel demo1
}

@test "[install-vorlage] gibt die authorized_keys-Zeile als Vorlage aus und setzt keinen Schlüssel" {
  DEPLOY_KIT_V2_SSH_FROM="192.0.2.10,2001:db8::5" run INST --ausfuehren
  [ "$status" -eq 0 ]
  [[ "$output" == *'restrict,from="192.0.2.10,2001:db8::5",command="/usr/local/bin/deploy-kit-ssh-v2 demo" <öffentlicher-schlüssel>'* ]]
  [ ! -s /var/lib/deploy-kit/v2/demo/.ssh/authorized_keys ]
}

@test "[install-eingaben] ungültige Eingaben werden abgelehnt" {
  run "$DK_SRC/v2/server/install-v2.sh" 'demo;id' --deploy-user dk-demo --signer s --apply /a --healthcheck /h
  [ "$status" -eq 2 ]
  run "$DK_SRC/v2/server/install-v2.sh" demo --deploy-user 'x y' --signer s --apply /a --healthcheck /h
  [ "$status" -eq 2 ]
  run "$DK_SRC/v2/server/install-v2.sh" demo --deploy-user dk-demo --signer s --apply rel/pfad --healthcheck /h
  [ "$status" -eq 2 ]
  run "$DK_SRC/v2/server/install-v2.sh" demo --deploy-user dk-demo --signer s --apply /a/../b --healthcheck /h
  [ "$status" -eq 2 ]
}

@test "[install-signers] Hinweis zu allowed_signers je App: fehlt die passende Zeile, kommt der Hinweis auch bei der zweiten App" {
  INST --ausfuehren >/dev/null
  # Zeile nur für demo (nicht die Empfehlung) → für die zweite App muss der Hinweis kommen
  echo "test-signer namespaces=\"deploy-kit-v2@demo\" $(cat "$K/signer.pub")" > /etc/deploy-kit/v2/allowed_signers
  run INST --ausfuehren
  [[ "$output" != *"HINWEIS: /etc/deploy-kit/v2/allowed_signers"* ]]
  run "$DK_SRC/v2/server/install-v2.sh" zweite --deploy-user dk-andere --signer test-signer \
    --apply "$HOOKS/apply" --healthcheck "$HOOKS/health" --ausfuehren
  [ "$status" -eq 0 ]
  [[ "$output" == *"HINWEIS: /etc/deploy-kit/v2/allowed_signers braucht für zweite eine Zeile"* ]]
  [[ "$output" == *'test-signer namespaces="deploy-kit-v2@*" <öffentlicher-signierschlüssel>'* ]]
  # empfohlene Zeile gilt für alle Apps → kein Hinweis
  echo "test-signer namespaces=\"deploy-kit-v2@*\" $(cat "$K/signer.pub")" > /etc/deploy-kit/v2/allowed_signers
  run "$DK_SRC/v2/server/install-v2.sh" zweite --deploy-user dk-andere --signer test-signer \
    --apply "$HOOKS/apply" --healthcheck "$HOOKS/health" --ausfuehren
  [ "$status" -eq 0 ]
  [[ "$output" != *"HINWEIS: /etc/deploy-kit/v2/allowed_signers"* ]]
}
