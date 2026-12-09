#!/usr/bin/env bash
# Test für bin/shellcheck: Dateiauswahl über `git ls-files` und durchgereichter Exit-Code.
# Baut je Fall ein kleines Git-Repo mit einer Kopie von bin/shellcheck. Braucht Docker (gepinntes Image), kein root.
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
GELAUFEN=0; FEHLER=0
ok()  { GELAUFEN=$((GELAUFEN+1)); echo "PASS $1"; }
nok() { GELAUFEN=$((GELAUFEN+1)); FEHLER=$((FEHLER+1)); echo "FAIL $1"; }
BEFUND='cp -r a b'   # SC2336 (warning)
STIL=$'x=`pwd`\necho "$x"'   # SC2006 (style)

repo() { # $1 Name; danach Paare <pfad> <inhalt>; legt ein committetes Repo mit bin/shellcheck und dem Image-Pin an
  local r="$T/$1"; shift
  mkdir -p "$r/bin" "$r/tools/shellcheck"; cp "$KIT/bin/shellcheck" "$r/bin/shellcheck"
  cp "$KIT/tools/shellcheck/Dockerfile" "$r/tools/shellcheck/Dockerfile"
  while (( $# )); do mkdir -p "$r/$(dirname "$1")"; printf '%s\n' "$2" > "$r/$1"; shift 2; done
  git -C "$r" init -q; git -C "$r" add -A; git -C "$r" -c user.email=t@t -c user.name=t commit -qm c
  echo "$r"
}
exitcode() { # $1 Name, $2 erwarteter Exit-Code, $3 Repo
  "$3/bin/shellcheck" >/dev/null 2>&1; local rc=$?
  if [[ $rc -eq $2 ]]; then ok "$1 (exit $rc)"; else nok "$1 (exit $rc, erwartet $2)"; fi
}

exitcode "sauberes Repo" 0 "$(repo sauber a.sh $'#!/usr/bin/env bash\ntrue')"
exitcode "Befund in .sh" 1 "$(repo sh a.sh $'#!/usr/bin/env bash\n'"$BEFUND")"
exitcode "Befund in .bash" 1 "$(repo bash lib/a.bash $'# shellcheck shell=bash\n'"$BEFUND")"
exitcode "Befund ohne Endung, bash-Shebang" 1 "$(repo ohne-bash werkzeug $'#!/usr/bin/env bash\n'"$BEFUND")"
exitcode "Befund ohne Endung, sh-Shebang unter templates/" 1 "$(repo ohne-sh templates/x/hook $'#!/bin/sh\n'"$BEFUND")"
exitcode "ohne Endung und ohne Shell-Shebang wird nicht geprüft" 0 \
  "$(repo kein-shebang a.sh $'#!/usr/bin/env bash\ntrue' daten "$BEFUND" skript $'#!/usr/bin/env python3\n'"$BEFUND")"
exitcode "andere Endung wird nicht geprüft" 0 "$(repo endung a.sh $'#!/usr/bin/env bash\ntrue' b.bats $'#!/usr/bin/env bats\n'"$BEFUND")"
exitcode "nicht committete Datei wird nicht geprüft" 0 \
  "$(r="$(repo untracked a.sh $'#!/usr/bin/env bash\ntrue')"; printf '#!/bin/sh\n%s\n' "$BEFUND" > "$r/neu.sh"; echo "$r")"
exitcode "source wird relativ zum Skript verfolgt" 0 \
  "$(repo source s/a $'#!/usr/bin/env bash\n# shellcheck source=../lib/l.sh\n. /irgendwo/l.sh\necho "$wert"' lib/l.sh $'# shellcheck shell=bash\nexport wert=1')"
exitcode "style-Befund unter v2/ (Standard-Severity)" 1 "$(repo stil-v2 v2/a.sh $'#!/usr/bin/env bash\n'"$STIL")"
exitcode "style-Befund außerhalb von v2/, server/, ci/ (ab warning)" 0 "$(repo stil-sonst tests/a.sh $'#!/usr/bin/env bash\n'"$STIL")"
exitcode "Dockerfile-Zeile ohne Digest" 2 \
  "$(repo ohne-digest a.sh $'#!/usr/bin/env bash\ntrue' tools/shellcheck/Dockerfile 'FROM koalaman/shellcheck:v0.12.0')"
exitcode "Dockerfile ohne FROM-Zeile" 2 "$(repo ohne-from a.sh $'#!/usr/bin/env bash\ntrue' tools/shellcheck/Dockerfile '# leer')"
exitcode "Dockerfile mit zwei FROM-Zeilen" 2 \
  "$(repo zwei-from a.sh $'#!/usr/bin/env bash\ntrue' tools/shellcheck/Dockerfile "$(grep '^FROM ' "$KIT/tools/shellcheck/Dockerfile")"$'\n'"$(grep '^FROM ' "$KIT/tools/shellcheck/Dockerfile")")"
exitcode "nicht startbares Image (docker run scheitert) wird als Exit 2 gemeldet" 2 \
  "$(repo kein-image a.sh $'#!/usr/bin/env bash\ntrue' tools/shellcheck/Dockerfile "FROM localhost/gibt-es-nicht:v0@sha256:$(printf '0%.0s' {1..64})")"

echo "----"; echo "gelaufen: $GELAUFEN, fehlgeschlagen: $FEHLER"
[[ $FEHLER -eq 0 && $GELAUFEN -eq 15 ]] || { echo "ERWARTET: 15 Prüfungen, 0 Fehler"; exit 1; }
