#!/usr/bin/env bash
# Ende-zu-Ende-Test ohne root, ohne Netz: package → sign → (Pipe statt SSH) → deploy.
# Jede Negativprüfung hat eine Positivkontrolle; gezählt wird, wie viele Prüfungen gelaufen sind.
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export DEPLOY_KIT_TESTMODE=1 DEPLOY_KIT_ETC="$T/etc" DEPLOY_KIT_LOCKDIR="$T/lock" DEPLOY_KIT_LOGDIR="$T/log" \
       DEPLOY_KIT_HEALTH_SLEEP=0 SOURCE_DATE_EPOCH=1700000000
mkdir -p "$T"/{etc/demo,lock,log,srv/demo,out}
chmod 0755 "$T/lock"  # Sperrverzeichnis: nur für den Eigentümer schreibbar (wie /run/deploy-kit)
DK="$KIT/server/deploy-kit"
GELAUFEN=0; FEHLER=0
ok()   { GELAUFEN=$((GELAUFEN+1)); echo "PASS $1"; }
nok()  { GELAUFEN=$((GELAUFEN+1)); FEHLER=$((FEHLER+1)); echo "FAIL $1"; }
pruef() { local name="$1"; shift; if "$@"; then ok "$name"; else nok "$name"; fi; }
scheitert() { local name="$1" code="$2"; shift 2; "$@" >/dev/null 2>&1; local rc=$?
  if [[ $rc -eq $code ]]; then ok "$name (exit $rc)"; else nok "$name (exit $rc, erwartet $code)"; fi; }

# Schlüssel: Freigabe (operator) und ein fremder
ssh-keygen -q -t ed25519 -N '' -C operator -f "$T/op" ; ssh-keygen -q -t ed25519 -N '' -C fremd -f "$T/fremd"
echo "operator $(cat "$T/op.pub")" > "$T/etc/demo/allowed_signers"
cat > "$T/etc/demo/app.conf" <<EOF
BASE=$T/srv/demo
HEALTH_URL=file://$T/srv/demo/current/public/index.html
KEEP=2
EOF

# Beispielprojekt (Kirby-artig)
P="$T/projekt"; mkdir -p "$P"/{public,content/home,deploy/hooks,site/cache}
echo "v-ALT" > "$P/public/index.html"; echo "Startseite" > "$P/content/home/home.txt"
printf 'shared-dir content\nshared-file site/config/.salt\nwritable site/cache\n' > "$P/deploy/manifest"
printf '#!/bin/sh\necho "pre-activate $DEPLOY_KIT_TAG" > "$DEPLOY_KIT_SHARED/hook.log"\n' > "$P/deploy/hooks/pre-activate"
chmod +x "$P/deploy/hooks/pre-activate"
git -C "$P" init -q; git -C "$P" add -A; git -C "$P" -c user.email=t@t -c user.name=t commit -qm init

baue() { # $1 tag, $2 inhalt index.html
  echo "$2" > "$P/public/index.html"; git -C "$P" -c user.email=t@t -c user.name=t commit -qam "$1"
  rm -rf "$T/out/$1"; "$KIT/ci/package.sh" demo "$1" "$P" "$T/out/$1" >/dev/null
  ssh-keygen -q -Y sign -f "$T/op" -n deploy-kit "$T/out/$1/SHA256SUMS"
}
buendel() { tar -C "$T/out/$1" -cf - "${@:2}"; }
alles() { buendel "$1" "demo-$1.tar.gz" SHA256SUMS SHA256SUMS.sig; }
aktiv() { readlink "$T/srv/demo/current"; }

baue v1.0.0 "eins"; baue v1.1.0 "zwei"; baue v1.2.0 "drei"

# 1. Reproduzierbarkeit
cp "$T/out/v1.0.0/SHA256SUMS" "$T/sum1"; git -C "$P" checkout -q HEAD~2
"$KIT/ci/package.sh" demo v1.0.0 "$P" "$T/out/repro" >/dev/null; git -C "$P" checkout -q -
pruef "Artefakt ist reproduzierbar" cmp -s "$T/sum1" "$T/out/repro/SHA256SUMS"

# 2. Negativ: unsigniert, fremd signiert, manipuliert, Zusatzdatei, falscher Tag – bevor irgendetwas aktiv ist
scheitert "ohne .sig abgelehnt" 31 bash -c "$(declare -f buendel); T=$T; buendel v1.0.0 demo-v1.0.0.tar.gz SHA256SUMS | $DK deploy demo v1.0.0"
cp -R "$T/out/v1.0.0" "$T/out/fremd"; rm "$T/out/fremd/SHA256SUMS.sig"
ssh-keygen -q -Y sign -f "$T/fremd" -n deploy-kit "$T/out/fremd/SHA256SUMS"
scheitert "fremder Schlüssel abgelehnt" 20 bash -c "tar -C $T/out/fremd -cf - demo-v1.0.0.tar.gz SHA256SUMS SHA256SUMS.sig | $DK deploy demo v1.0.0"
cp -R "$T/out/v1.0.0" "$T/out/ns"; rm "$T/out/ns/SHA256SUMS.sig"
ssh-keygen -q -Y sign -f "$T/op" -n anderer-namespace "$T/out/ns/SHA256SUMS"
scheitert "falscher Namespace abgelehnt" 20 bash -c "tar -C $T/out/ns -cf - demo-v1.0.0.tar.gz SHA256SUMS SHA256SUMS.sig | $DK deploy demo v1.0.0"
cp -R "$T/out/v1.0.0" "$T/out/manip"; echo x >> "$T/out/manip/demo-v1.0.0.tar.gz"
scheitert "manipuliertes Archiv abgelehnt" 33 bash -c "tar -C $T/out/manip -cf - demo-v1.0.0.tar.gz SHA256SUMS SHA256SUMS.sig | $DK deploy demo v1.0.0"
cp -R "$T/out/v1.0.0" "$T/out/extra"; echo böse > "$T/out/extra/evil.sh"
scheitert "Zusatzdatei im Bündel abgelehnt" 31 bash -c "tar -C $T/out/extra -cf - demo-v1.0.0.tar.gz SHA256SUMS SHA256SUMS.sig evil.sh | $DK deploy demo v1.0.0"
mkdir -p "$T/out/link"; cp "$T/out/v1.0.0/demo-v1.0.0.tar.gz" "$T/out/v1.0.0/SHA256SUMS.sig" "$T/out/link/"
ln -s /etc/passwd "$T/out/link/SHA256SUMS"
scheitert "Symlink im Bündel abgelehnt" 31 bash -c "tar -C $T/out/link -cf - demo-v1.0.0.tar.gz SHA256SUMS SHA256SUMS.sig | $DK deploy demo v1.0.0"
scheitert "Bündel mit anderem Tag abgelehnt" 31 bash -c "tar -C $T/out/v1.0.0 -cf - demo-v1.0.0.tar.gz SHA256SUMS SHA256SUMS.sig | $DK deploy demo v1.1.0"
scheitert "Tag-Injektion abgelehnt" 2 "$DK" deploy demo 'v1.0.0;id'
pruef "nach allen Ablehnungen ist nichts aktiv" test ! -e "$T/srv/demo/current"

# 3. Positiv: Erstdeployment
alles v1.0.0 | "$DK" deploy demo v1.0.0 >/dev/null 2>&1; rc=$?
pruef "Erstdeployment erfolgreich (exit $rc)" test $rc -eq 0
pruef "current zeigt auf v1.0.0" test "$(aktiv)" = releases/v1.0.0
pruef "content aus Release erstbefüllt" grep -qx Startseite "$T/srv/demo/shared/content/home/home.txt"
pruef "content ist Symlink auf shared" test -L "$T/srv/demo/releases/v1.0.0/content"
pruef "pre-activate lief" grep -qx "pre-activate v1.0.0" "$T/srv/demo/shared/hook.log"
pruef "VERIFIED mit Signer" grep -qx "signer=operator" "$T/srv/demo/releases/v1.0.0/.deploy-kit/VERIFIED"

# 4. Redaktion ändert Inhalt; neues Release darf ihn nicht überschreiben
echo "Redaktion" > "$T/srv/demo/shared/content/home/home.txt"
alles v1.1.0 | "$DK" deploy demo v1.1.0 >/dev/null 2>&1
pruef "Update aktiv" test "$(aktiv)" = releases/v1.1.0
pruef "Redaktionsinhalt erhalten" grep -qx Redaktion "$T/srv/demo/shared/content/home/home.txt"
pruef "neuer Code ausgeliefert" grep -qx zwei "$T/srv/demo/current/public/index.html"

# 5. Rückschritt über deploy gesperrt, gleicher Tag ist No-op
scheitert "Downgrade über deploy abgelehnt" 25 bash -c "$(declare -f buendel alles); T=$T; alles v1.0.0 | $DK deploy demo v1.0.0"
alles v1.1.0 | "$DK" deploy demo v1.1.0 >/dev/null 2>&1; rc=$?
pruef "gleicher Tag ist No-op (exit $rc)" test $rc -eq 0

# 6. Health-Check scheitert → automatisch zurück
sed -i "s#^HEALTH_URL=.*#HEALTH_URL=file:///gibt/es/nicht#" "$T/etc/demo/app.conf"
scheitert "Health-Fehler meldet Fehler" 41 bash -c "$(declare -f buendel alles); T=$T; alles v1.2.0 | $DK deploy demo v1.2.0"
pruef "nach Health-Fehler wieder v1.1.0" test "$(aktiv)" = releases/v1.1.0
sed -i "s#^HEALTH_URL=.*#HEALTH_URL=file://$T/srv/demo/current/public/index.html#" "$T/etc/demo/app.conf"
alles v1.2.0 | "$DK" deploy demo v1.2.0 >/dev/null 2>&1
pruef "Positivkontrolle: gleiches Release mit gesundem Check aktiv" test "$(aktiv)" = releases/v1.2.0

# 7. Aufräumen (KEEP=2) und Rollback am Server
pruef "KEEP=2 hält aktuell + vorher" test "$(find "$T/srv/demo/releases" -mindepth 1 -maxdepth 1 -name 'v*' | wc -l)" -eq 2
"$DK" rollback demo >/dev/null 2>&1
pruef "rollback ohne Tag → Vorgänger v1.1.0" test "$(aktiv)" = releases/v1.1.0
pruef "Redaktionsinhalt nach Rollback unverändert" grep -qx Redaktion "$T/srv/demo/shared/content/home/home.txt"

# 8. SSH-Wrapper
W="$KIT/server/deploy-kit-ssh"; export DEPLOY_KIT_BIN="$DK"
scheitert "Wrapper: fremde App abgelehnt" 2 env SSH_ORIGINAL_COMMAND="status andere" "$W" demo
scheitert "Wrapper: rollback nicht erlaubt" 2 env SSH_ORIGINAL_COMMAND="rollback demo" "$W" demo
scheitert "Wrapper: Zusatzargumente abgelehnt" 2 env SSH_ORIGINAL_COMMAND="deploy demo v1.0.0 x" "$W" demo
pruef "Wrapper: status erlaubt (Positivkontrolle)" env SSH_ORIGINAL_COMMAND="status demo" "$W" demo

# 9. Symlinks unter shared/ und im Release: root folgt keinem (Exit 36); Manifest vorab geprüft (Exit 34);
#    Sperre (Exit 60); fehlende Rechte (Exit 37); Erstbefüllung und bestehende Ziele wie bisher.
# Jeder Fall ist eine eigene App mit eigenem Manifest, damit kein Zustand aus einem anderen Fall mitspielt.
app_neu() { # $1 App, $2 Manifest → baut und signiert $1 v1.0.0
  local a="$1" q="$T/p-$1"
  mkdir -p "$T/etc/$a" "$T/srv/$a" "$q"/{public,content/home,deploy}
  cp "$T/etc/demo/allowed_signers" "$T/etc/$a/"
  printf 'BASE=%s\nHEALTH_URL=file://%s/public/index.html\nKEEP=2\n' "$T/srv/$a" "$T/srv/$a/current" > "$T/etc/$a/app.conf"
  echo ok > "$q/public/index.html"; echo Startseite > "$q/content/home/home.txt"
  printf '%s\n' "$2" > "$q/deploy/manifest"
  git -C "$q" init -q; git -C "$q" add -A; git -C "$q" -c user.email=t@t -c user.name=t commit -qm init
  "$KIT/ci/package.sh" "$a" v1.0.0 "$q" "$T/out/$a" >/dev/null
  ssh-keygen -q -Y sign -f "$T/op" -n deploy-kit "$T/out/$a/SHA256SUMS"
}
deploy_app() { tar -C "$T/out/$1" -cf - "$1-v1.0.0.tar.gz" SHA256SUMS SHA256SUMS.sig | "$DK" deploy "$1" v1.0.0; }
mkdir -p "$T/linkziel/a" "$T/linkziel/b"

app_neu sl-shared 'shared-dir content'; ln -s "$T/linkziel/a" "$T/srv/sl-shared/shared"
scheitert "shared/ ist Symlink: abgelehnt" 36 deploy_app sl-shared
pruef "shared/ ist Symlink: nichts am Linkziel angelegt" test -z "$(ls -A "$T/linkziel/a")"

app_neu sl-weg 'shared-file site/config/.salt'; mkdir -p "$T/srv/sl-weg/shared"; ln -s "$T/linkziel/b" "$T/srv/sl-weg/shared/site"
scheitert "Symlink auf dem Weg (shared/site): abgelehnt" 36 deploy_app sl-weg
pruef "Symlink auf dem Weg: nichts am Linkziel angelegt" test ! -e "$T/linkziel/b/config"

app_neu sl-ziel 'shared-dir content'; mkdir -p "$T/srv/sl-ziel/shared"; ln -s "$T/linkziel/c" "$T/srv/sl-ziel/shared/content"
scheitert "Ziel ist Symlink ins Leere: abgelehnt" 36 deploy_app sl-ziel
pruef "Ziel ist Symlink ins Leere: Linkziel nicht angelegt" test ! -e "$T/linkziel/c"

app_neu sl-innen $'shared-dir content\nshared-file content/home/home.txt'
mkdir -p "$T/srv/sl-innen/shared/content/home"; echo Redaktion > "$T/srv/sl-innen/shared/content/home/home.txt"
scheitert "Manifest: shared-file unter shared-dir abgelehnt" 34 deploy_app sl-innen
pruef "shared-file unter shared-dir: Redaktionsinhalt erhalten" grep -qx Redaktion "$T/srv/sl-innen/shared/content/home/home.txt"

app_neu sl-schreib $'shared-dir content\nwritable content/cache'
scheitert "Manifest: writable unter shared-dir abgelehnt" 34 deploy_app sl-schreib
pruef "writable unter shared-dir: nichts in shared/ angelegt" test ! -e "$T/srv/sl-schreib/shared/content"

# Umgekehrte Reihenfolge (Prüfbericht Befunde 1 und 2): gleiches Ergebnis, Abbruch vor jeder Änderung.
mkdir -p "$T/linkziel/d/cache"; echo geheim > "$T/linkziel/d/cache/datei"; chmod 0400 "$T/linkziel/d/cache/datei"
app_neu sl-umgekehrt $'writable content/cache\nshared-dir content'
mkdir -p "$T/srv/sl-umgekehrt/shared"; ln -s "$T/linkziel/d" "$T/srv/sl-umgekehrt/shared/content"
scheitert "Manifest: writable vor shared-dir (umgekehrt) abgelehnt" 34 deploy_app sl-umgekehrt
pruef "writable vor shared-dir: Rechte am Linkziel unverändert (0400)" test "$(stat -c %a "$T/linkziel/d/cache/datei")" = 400
app_neu sl-umgekehrt2 $'shared-file content/home/home.txt\nshared-dir content'
scheitert "Manifest: shared-file vor shared-dir (umgekehrt) abgelehnt" 34 deploy_app sl-umgekehrt2
pruef "shared-file vor shared-dir: nichts in shared/ angelegt" test ! -e "$T/srv/sl-umgekehrt2/shared/content"

# Fehlende Rechte unter shared/: eigener Exit 37, Meldung nennt das Verzeichnis
app_neu sl-rechte 'shared-dir a/x'; mkdir -p "$T/srv/sl-rechte/shared/a"; chmod 0555 "$T/srv/sl-rechte/shared/a"
deploy_app sl-rechte >/dev/null 2> "$T/rechte.err"; rc=$?
pruef "shared/a nicht beschreibbar: abgelehnt (exit $rc, erwartet 37)" test $rc -eq 37
pruef "shared/a nicht beschreibbar: Meldung nennt shared/a" grep -q "nicht anlegen: shared/a ist" "$T/rechte.err"
chmod 0755 "$T/srv/sl-rechte/shared/a"; deploy_app sl-rechte >/dev/null 2>&1; rc=$?
pruef "Positivkontrolle: mit Rechten deployt (exit $rc)" test $rc -eq 0

echo wichtig > "$T/opfer"; app_neu sl-lock 'shared-dir content'; ln -s "$T/opfer" "$T/lock/deploy-kit-sl-lock.lock"
scheitert "Sperrdatei ist Symlink: abgelehnt" 60 deploy_app sl-lock
pruef "Sperrdatei ist Symlink: Linkziel unverändert" grep -qx wichtig "$T/opfer"
rm "$T/lock/deploy-kit-sl-lock.lock"; deploy_app sl-lock >/dev/null 2>&1; rc=$?
pruef "Positivkontrolle: ohne Symlink-Sperre deployt (exit $rc)" test $rc -eq 0

bundle_cmd() { echo "tar -C $T/out/$1 -cf - $1-v1.0.0.tar.gz SHA256SUMS SHA256SUMS.sig | $DK deploy $1 v1.0.0"; }
app_neu sl-fifo 'shared-dir content'; mkfifo "$T/lock/deploy-kit-sl-fifo.lock"
scheitert "Sperrdatei ist FIFO: abgelehnt, kein Hängen" 60 timeout 20 bash -c "$(bundle_cmd sl-fifo)"
rm "$T/lock/deploy-kit-sl-fifo.lock"; deploy_app sl-fifo >/dev/null 2>&1; rc=$?
pruef "Positivkontrolle: ohne FIFO deployt (exit $rc)" test $rc -eq 0

app_neu sl-belegt 'shared-dir content'
: > "$T/lock/deploy-kit-sl-belegt.lock"; chmod 0644 "$T/lock/deploy-kit-sl-belegt.lock"
exec 8>> "$T/lock/deploy-kit-sl-belegt.lock"; flock -n 8  # Sperre halten wie ein anderes Deployment
DEPLOY_KIT_LOCK_WAIT=1 timeout 20 bash -c "$(bundle_cmd sl-belegt)" >/dev/null 2> "$T/belegt.err"; rc=$?
exec 8>&-
pruef "gehaltene Sperre: nach Zeitlimit abgebrochen (exit $rc, erwartet 60)" test $rc -eq 60
pruef "gehaltene Sperre: Meldung nennt Zeitlimit" grep -q "seit 1 s von einem anderen Prozess gehalten" "$T/belegt.err"
deploy_app sl-belegt >/dev/null 2>&1; rc=$?
pruef "Positivkontrolle: freigegebene Sperre, deployt (exit $rc)" test $rc -eq 0

app_neu sl-sperrdir 'shared-dir content'; mkdir -p "$T/lock-offen"; chmod 0777 "$T/lock-offen"
scheitert "Sperrverzeichnis für andere beschreibbar: abgelehnt" 60 env DEPLOY_KIT_LOCKDIR="$T/lock-offen" bash -c "$(bundle_cmd sl-sperrdir)"
pruef "Sperrverzeichnis für andere beschreibbar: keine Sperrdatei angelegt" test -z "$(ls -A "$T/lock-offen")"

S="$T/srv/ok-neu"
app_neu ok-neu $'shared-dir content\nshared-dir site/logs\nshared-file site/config/.salt\nwritable site/cache'
deploy_app ok-neu >/dev/null 2>&1; rc=$?
pruef "Erstbefüllung ohne shared/: erfolgreich (exit $rc)" test $rc -eq 0
pruef "Erstbefüllung: shared/ angelegt, content aus dem Release" grep -qx Startseite "$S/shared/content/home/home.txt"
pruef "Erstbefüllung: shared-dir ohne Vorlage als leeres Verzeichnis" test -d "$S/shared/site/logs"
pruef "Erstbefüllung: shared-file ohne Vorlage – Verzeichnis da, Datei nicht" test -d "$S/shared/site/config" -a ! -e "$S/shared/site/config/.salt"
pruef "Erstbefüllung: Release verweist auf shared/" test "$(readlink "$S/current/site/config/.salt")" = "$S/shared/site/config/.salt"
pruef "Erstbefüllung: writable ist Verzeichnis im Release" test -d "$S/current/site/cache" -a ! -L "$S/current/site/cache"

mkdir -p "$T/extern/content/home"; echo Extern > "$T/extern/content/home/home.txt"
app_neu ok-extern 'shared-dir content'; mkdir -p "$T/srv/ok-extern/shared"; ln -s "$T/extern/content" "$T/srv/ok-extern/shared/content"
deploy_app ok-extern >/dev/null 2>&1; rc=$?
pruef "bestehendes Ziel (Symlink auf vorhandenes Verzeichnis): erfolgreich (exit $rc)" test $rc -eq 0
pruef "bestehendes Ziel: Symlink und Inhalt unverändert" test "$(readlink "$T/srv/ok-extern/shared/content")" = "$T/extern/content" -a "$(cat "$T/extern/content/home/home.txt")" = Extern

# 10. .deploy-kit/RELEASE muss zu App und Tag des Aufrufs passen (Exit 34), auch bei gültiger Signatur
rel_fremd() { # $1 App, $2 App im RELEASE, $3 Tag im RELEASE → signiertes Bündel $1 v1.0.0
  local o="$T/out/$1"
  app_neu "$1" 'writable site/cache'
  rm -rf "$o" "$T/rel-$1"; "$KIT/ci/package.sh" "$2" "$3" "$T/p-$1" "$T/rel-$1" >/dev/null
  mkdir -p "$o"; mv "$T/rel-$1/$2-$3.tar.gz" "$o/$1-v1.0.0.tar.gz"
  (cd "$o" && sha256sum "$1-v1.0.0.tar.gz" > SHA256SUMS)
  ssh-keygen -q -Y sign -f "$T/op" -n deploy-kit "$o/SHA256SUMS"
}
rel_fremd rel-app andere-app v1.0.0
scheitert "RELEASE mit fremder App abgelehnt" 34 deploy_app rel-app
rel_fremd rel-tag rel-tag v9.9.9
scheitert "RELEASE mit fremdem Tag abgelehnt" 34 deploy_app rel-tag

# Artefakt-Inhalt: nur reguläre Dateien, Verzeichnisse und Symlinks, die im Release bleiben (PRUEF-03 B3).
praepariert() { # $1 = Tag, ab $2 Einträge für tarmit.py → gebaut und signiert wie ein echtes Release
  local tag="$1" o="$T/out/$1"; shift; mkdir -p "$o"
  python3 -I "$KIT/tests/tarmit.py" "$T/out/v1.0.0/demo-v1.0.0.tar.gz" "$o/demo-$tag.tar.gz" "$tag" "$@"
  (cd "$o" && sha256sum "demo-$tag.tar.gz" > SHA256SUMS)
  ssh-keygen -q -Y sign -f "$T/op" -n deploy-kit "$o/SHA256SUMS"
}
abgelehnt() { # $1 = Name, $2 = Tag, ab $3 Einträge
  local name="$1" tag="$2" vorher; shift 2; vorher="$(aktiv)"
  praepariert "$tag" "$@"
  alles "$tag" | "$DK" deploy demo "$tag" >/dev/null 2>&1; local rc=$?
  pruef "$name: abgelehnt (exit $rc, erwartet 34), nichts angelegt oder umgeschaltet" \
    test "$rc" -eq 34 -a "$(aktiv)" = "$vorher" -a ! -e "$T/srv/demo/releases/$tag" -a ! -e "$T/srv/demo/releases/.$tag.new"
}
abgelehnt "FIFO im Artefakt" v9.0.1 fifo:./public/rohr
abgelehnt "Zeichengerät im Artefakt" v9.0.2 char:./public/null
abgelehnt "Blockgerät im Artefakt" v9.0.3 block:./public/platte
abgelehnt "Hardlink im Artefakt" v9.0.4 hard:./public/hart:./public/index.html
abgelehnt "Symlink mit absolutem Ziel" v9.0.5 sym:./public/abs:/etc/passwd
abgelehnt "Symlink relativ aus dem Release heraus" v9.0.6 sym:./public/raus:../../../shared
abgelehnt "Symlink-Kette aus dem Release heraus" v9.0.7 sym:./public/hoch:.. sym:./public/raus:hoch/../draussen
praepariert v9.1.0 sym:./public/start:index.html sym:./public/seiten:../content
alles v9.1.0 | "$DK" deploy demo v9.1.0 >/dev/null 2>&1; rc=$?
pruef "Gegenprobe: Symlinks innerhalb des Releases werden deployt (exit $rc)" \
  test "$rc" -eq 0 -a "$(readlink "$T/srv/demo/current/public/start")" = index.html
# Ein Build-Schritt kann Hardlinks erzeugen: ci/package.sh legt sie als normale Dateien ab.
printf '#!/bin/sh\nln public/index.html public/kopie.html\n' > "$P/deploy/build.sh"; chmod +x "$P/deploy/build.sh"
git -C "$P" add -A; baue v9.2.0 "vier"
alles v9.2.0 | "$DK" deploy demo v9.2.0 >/dev/null 2>&1; rc=$?
pruef "Hardlink im Build: Artefakt wird deployt, beide Dateien vorhanden (exit $rc)" \
  test "$rc" -eq 0 -a -f "$T/srv/demo/current/public/kopie.html" -a -f "$T/srv/demo/current/public/index.html"

echo "----"; echo "gelaufen: $GELAUFEN, fehlgeschlagen: $FEHLER"
[[ $FEHLER -eq 0 && $GELAUFEN -eq 77 ]] || { echo "ERWARTET: 77 Prüfungen, 0 Fehler"; exit 1; }
