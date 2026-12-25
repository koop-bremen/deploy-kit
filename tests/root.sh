#!/usr/bin/env bash
# Prüfungen, die nur als root aussagekräftig sind (echtes runuser, chown, Eigentümer). Läuft ausschließlich im
# Wegwerf-Container über tests/run-root.sh, nie auf einem echten Host.
#
#   tests/root.sh [<pfad zu server/deploy-kit>]   Standard: das deploy-kit dieses Repos
#
# Jede Negativprüfung hat eine Positivkontrolle; gezählt wird, wie viele Prüfungen gelaufen sind.
set -uo pipefail
[[ $EUID -eq 0 && -f /.dockerenv ]] || { echo "nur als root im Container (tests/run-root.sh)" >&2; exit 2; }
KIT="$(cd "$(dirname "$0")/.." && pwd)"
DK="${1:-$KIT/server/deploy-kit}"
T=/tmp/rt; rm -rf "$T"; mkdir -p "$T"/{etc,out,wrap}
export DEPLOY_KIT_TESTMODE=0 DEPLOY_KIT_ETC="$T/etc" DEPLOY_KIT_LOGDIR=/nirgends DEPLOY_KIT_HEALTH_SLEEP=0 \
       SOURCE_DATE_EPOCH=1700000000
unset DEPLOY_KIT_LOCKDIR   # Standard-Sperrverzeichnis prüfen
GELAUFEN=0; FEHLER=0
ok()   { GELAUFEN=$((GELAUFEN+1)); echo "PASS $1"; }
nok()  { GELAUFEN=$((GELAUFEN+1)); FEHLER=$((FEHLER+1)); echo "FAIL $1"; }
pruef() { local name="$1"; shift; if "$@"; then ok "$name"; else nok "$name"; fi; }
scheitert() { local name="$1" code="$2"; shift 2; "$@" >/dev/null 2>&1; local rc=$?
  if [[ $rc -eq $code ]]; then ok "$name (exit $rc)"; else nok "$name (exit $rc, erwartet $code)"; fi; }
eig() { stat -c %U "$1"; }

id app >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin app
ssh-keygen -q -t ed25519 -N '' -C operator -f "$T/op"

app_neu() { # $1 App, $2 Manifest → Einrichtung wie install.sh, Release v1.0.0 gebaut und signiert
  local a="$1" q="$T/p-$1" b="/srv/$1"
  rm -rf "$b"; install -d -o root -g app -m 0750 "$b" "$b/releases"; install -d -o app -g app -m 0750 "$b/shared"
  mkdir -p "$T/etc/$a" "$q"/{public,content/home,deploy}
  echo "operator $(cat "$T/op.pub")" > "$T/etc/$a/allowed_signers"
  printf 'BASE=%s\nRUN_USER=app\nHEALTH_URL=file://%s/current/public/index.html\nKEEP=2\n' "$b" "$b" > "$T/etc/$a/app.conf"
  echo ok > "$q/public/index.html"; echo Startseite > "$q/content/home/home.txt"
  printf '%s\n' "$2" > "$q/deploy/manifest"
  git -C "$q" init -q; git -C "$q" add -A; git -C "$q" -c user.email=t@t -c user.name=t commit -qm init
  "$KIT/ci/package.sh" "$a" v1.0.0 "$q" "$T/out/$a" >/dev/null
  ssh-keygen -q -Y sign -f "$T/op" -n deploy-kit "$T/out/$a/SHA256SUMS"
}
deploy_app() { tar -C "$T/out/$1" -cf - "$1-v1.0.0.tar.gz" SHA256SUMS SHA256SUMS.sig | "$DK" deploy "$1" v1.0.0; }

# 1. Erstbefüllung als root: shared/ und writable gehören dem Laufzeitnutzer, Code root; Sperrverzeichnis root 0755
rm -rf /run/deploy-kit
app_neu r-neu $'shared-dir content\nshared-file site/config/.salt\nwritable site/cache'
deploy_app r-neu >/dev/null 2>&1; rc=$?; S=/srv/r-neu
pruef "Erstbefüllung als root (exit $rc)" test $rc -eq 0
pruef "shared/content und Inhalt gehören app" test "$(stat -c %U "$S/shared/content" "$S/shared/content/home/home.txt" | sort -u)" = app
pruef "shared/site/config gehört app" test "$(eig "$S/shared/site/config")" = app
pruef "Code gehört root:app, für andere nicht lesbar" test "$(stat -c '%U:%G %a' "$S/current/public/index.html")" = "root:app 640"
pruef "writable site/cache gehört app" test "$(eig "$S/current/site/cache")" = app
pruef "Sperrverzeichnis /run/deploy-kit: root 755" test "$(stat -c '%U %a' /run/deploy-kit)" = "root 755"

# 2. Prüfbericht Befund 1: writable vor shared-dir, shared/content zeigt auf ein fremdes Verzeichnis
rm -rf /opt/aussen; mkdir -p /opt/aussen/cache; echo geheim > /opt/aussen/cache/datei; chmod 0400 /opt/aussen/cache/datei
app_neu r-umgekehrt $'writable content/cache\nshared-dir content'
ln -s /opt/aussen /srv/r-umgekehrt/shared/content; chown -h app:app /srv/r-umgekehrt/shared/content
scheitert "writable vor shared-dir über Symlink: abgelehnt" 34 deploy_app r-umgekehrt
pruef "fremdes Verzeichnis unverändert (root 400)" test "$(stat -c '%U %a' /opt/aussen/cache /opt/aussen/cache/datei | sort -u | tr '\n' ' ')" = "root 400 root 755 "

# 3. Verschachtelte writable, Hardlink-Fall (Prüfbericht Befund 4): Die Hüllen für chown/chmod spielen den Angreifer
#    im ungünstigsten Moment. Läuft root rekursiv durch einen Baum, in dem schon etwas app gehört, legen sie dort einen
#    Hardlink auf eine root-Datei an (wie bei fs.protected_hardlinks=0) und vermerken die Verletzung.
for w in chown chmod; do
  cat > "$T/wrap/$w" <<'EOF'
#!/bin/bash
r=0; for a in "$@"; do [[ "$a" == -R ]] && r=1; done
if (( r )); then
  for a in "$@"; do
    [[ "$a" == /srv/* && -d "$a" ]] || continue
    d="$(find "$a" -mindepth 1 -type d -user app -print -quit)"
    if [[ -n "$d" ]]; then echo "$(basename "$0") $*" >> /tmp/rt/verletzung; ln -f /opt/opfer "$d/hardlink"; fi
  done
fi
exec "/usr/bin/$(basename "$0")" "$@"
EOF
  chmod 0755 "$T/wrap/$w"
done
rm -f "$T/verletzung"; echo root-datei > /opt/opfer; chown root:root /opt/opfer; chmod 0600 /opt/opfer
app_neu r-tief $'writable a/b\nwritable a'
PATH="$T/wrap:$PATH" deploy_app r-tief >/dev/null 2>&1; rc=$?
pruef "verschachtelte writable: erfolgreich (exit $rc)" test $rc -eq 0
pruef "verschachtelte writable: root nie rekursiv durch app-eigenen Baum" test ! -e "$T/verletzung"
pruef "Hardlink-Ziel unverändert (root 600)" test "$(stat -c '%U %a' /opt/opfer)" = "root 600"
pruef "a und a/b gehören app" test "$(stat -c %U /srv/r-tief/current/a /srv/r-tief/current/a/b | sort -u)" = app

# 4. Sperre (Prüfbericht Befund 3): Datei und Verzeichnis müssen root gehören
app_neu r-sperre 'shared-dir content'
install -o app -g app -m 0644 /dev/null /run/deploy-kit/deploy-kit-r-sperre.lock
scheitert "Sperrdatei gehört app: abgelehnt" 60 deploy_app r-sperre
rm -f /run/deploy-kit/deploy-kit-r-sperre.lock; chown app /run/deploy-kit
scheitert "Sperrverzeichnis gehört app: abgelehnt" 60 deploy_app r-sperre
chown root /run/deploy-kit; deploy_app r-sperre >/dev/null 2>&1; rc=$?
pruef "Positivkontrolle: Sperre root-eigen, deployt (exit $rc)" test $rc -eq 0

# 5. Zweite Linie: Symlinkprüfung abgeschaltet (Symlink entsteht erst nach der Prüfung) – geschrieben wird als app,
#    darum landet nichts in einem root-Verzeichnis.
rm -rf /opt/ziel; mkdir -m 0755 /opt/ziel
( app_neu r-spaet 'shared-dir weg/neu' >/dev/null
  ln -s /opt/ziel /srv/r-spaet/shared/weg; chown -h app:app /srv/r-spaet/shared/weg
  # shellcheck disable=SC1090
  source <(sed -n '1,/^# -* Befehle/p' "$DK")
  # shellcheck disable=SC2034  # APP wird vom geladenen deploy-kit benutzt
  APP=r-spaet; load_conf
  # shellcheck disable=SC2317  # ersetzt die Prüfung im geladenen deploy-kit
  kein_symlink() { :; }
  rel=/srv/r-spaet/releases/.v1.0.0.new; mkdir -p "$rel/weg/neu"; echo x > "$rel/weg/neu/f"
  link_shared "$rel" dir weg/neu ) >/dev/null 2>&1; rc=$?
pruef "Symlink nach der Prüfung: abgebrochen (exit $rc)" test $rc -ne 0
pruef "Symlink nach der Prüfung: /opt/ziel leer" test -z "$(ls -A /opt/ziel)"

# 6. Artefakt mit Gerätedatei: Nur root könnte sie wirklich anlegen (PRUEF-03 B3).
app_neu r-geraet 'shared-dir content'
g="$T/geraet"; mkdir "$g"; tar -xzf "$T/out/r-geraet/r-geraet-v1.0.0.tar.gz" -C "$g"; mknod "$g/public/null" c 1 3
tar -C "$g" -czf "$T/out/r-geraet/r-geraet-v1.0.0.tar.gz" .
(cd "$T/out/r-geraet" && sha256sum r-geraet-v1.0.0.tar.gz > SHA256SUMS && rm SHA256SUMS.sig)
ssh-keygen -q -Y sign -f "$T/op" -n deploy-kit "$T/out/r-geraet/SHA256SUMS"
scheitert "Zeichengerät im Artefakt als root: abgelehnt" 34 deploy_app r-geraet
pruef "keine Gerätedatei angelegt" test -z "$(find /srv/r-geraet -type c)"

echo "----"; echo "gelaufen: $GELAUFEN, fehlgeschlagen: $FEHLER"
[[ $FEHLER -eq 0 && $GELAUFEN -eq 19 ]] || { echo "ERWARTET: 19 Prüfungen, 0 Fehler"; exit 1; }
