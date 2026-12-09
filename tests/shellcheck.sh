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

repo() { # $1 Name; danach Paare <pfad> <inhalt>; legt ein committetes Repo mit bin/shellcheck an
  local r="$T/$1"; shift
  mkdir -p "$r/bin"; cp "$KIT/bin/shellcheck" "$r/bin/shellcheck"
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

echo "----"; echo "gelaufen: $GELAUFEN, fehlgeschlagen: $FEHLER"
[[ $FEHLER -eq 0 && $GELAUFEN -eq 9 ]] || { echo "ERWARTET: 9 Prüfungen, 0 Fehler"; exit 1; }
