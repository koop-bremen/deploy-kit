#!/usr/bin/env bash
# Rot-Grün-Nachweis (läuft im Testcontainer): je Zeile aus rot-gruen.tsv eine mutierte Kopie des Repos
# bauen (Prüfung entfernt), die Tests dieser id dagegen laufen lassen (muss ROT sein), dann gegen das
# Original (muss GRÜN sein). Ausgabe als Markdown-Tabelle.
#
#   rot-gruen.sh [<teil> <anzahl>]   nur jede <anzahl>-te Zeile ab <teil> (Aufteilung in kurze Läufe)
set -uo pipefail
SRC=/src
TEIL="${1:-1}"; ANZAHL="${2:-1}"
MUT=/tmp/mutant
fehler=0; i=0

zaehle() { # TAP-Ausgabe → "fehlgeschlagen/gesamt"
  local tap="$1"
  printf '%s/%s' "$(grep -c '^not ok' <<< "$tap")" "$(grep -cE '^(not )?ok' <<< "$tap")"
}

echo "| Nr | Testfall | id | Mutation | ohne Prüfung (rot) | mit Prüfung (grün) |"
echo "|---|---|---|---|---|---|"
while IFS=$'\t' read -r nr id datei mutation testfall; do
  [[ -z "$nr" || "$nr" == \#* ]] && continue
  i=$((i + 1)); (( (i - TEIL) % ANZAHL == 0 )) || continue
  rm -rf "$MUT"; cp -a "$SRC" "$MUT"
  case "$mutation" in
    entferne)
      treffer="$(grep -rlF "# PRUEFUNG:$id" "$MUT/v2" --include='*' | grep -v '/tests/' || true)"
      [[ -n "$treffer" ]] || { echo "| $nr | $testfall | $id | – | KEINE PRÜFZEILE | – |"; fehler=1; continue; }
      while IFS= read -r f; do
        # keine Fortsetzungszeile vor der Prüfzeile (sonst wäre die Mutation unsauber)
        if grep -q "\\\\\$" < <(grep -B1 "# PRUEFUNG:$id\$" "$f"); then echo "| $nr | $testfall | $id | – | PRÜFZEILE MEHRZEILIG | – |"; fehler=1; continue 2; fi
        sed -i "s|^.*# PRUEFUNG:$id\$|:  # MUTIERT $id|" "$f"
        bash -n "$f" || { echo "| $nr | $testfall | $id | – | MUTANT SYNTAXFEHLER | – |"; fehler=1; continue 2; }
      done <<< "$treffer"
      beschreibung="Prüfzeile entfernt" ;;
    sed:*)
      rest="${mutation#sed:}"; f="${rest%%:*}"; ausdruck="${rest#*:}"
      sed -i "$ausdruck" "$MUT/$f"
      cmp -s "$SRC/$f" "$MUT/$f" && { echo "| $nr | $testfall | $id | sed | MUTATION GRIFF NICHT | – |"; fehler=1; continue; }
      beschreibung="\`sed\` auf $f" ;;
  esac
  rot="$(DK_SRC=$MUT bats --tap --filter "^\[$id\]" "$SRC/v2/tests/$datei.bats" 2>&1)"; rc_rot=$?
  gruen="$(DK_SRC=$SRC bats --tap --filter "^\[$id\]" "$SRC/v2/tests/$datei.bats" 2>&1)"; rc_gruen=$?
  r="$(zaehle "$rot")"; g="$(zaehle "$gruen")"
  urteil_r="ROT $r fehlgeschlagen"; urteil_g="GRÜN $g fehlgeschlagen"
  if (( rc_rot == 0 )); then urteil_r="**NICHT ROT** $r"; fehler=1; fi
  if (( rc_gruen != 0 )) || [[ "$g" == 0/0 ]]; then urteil_g="**NICHT GRÜN** $g"; fehler=1; fi
  [[ "$r" != 0/0 ]] || { urteil_r="**KEIN TEST**"; fehler=1; }
  grund="$(grep -m1 -o "erhalten: exit [0-9]*" <<< "$rot" || true)"
  [[ -z "$grund" ]] || urteil_r="$urteil_r ($grund)"
  echo "| $nr | $testfall | \`$id\` | $beschreibung | $urteil_r | $urteil_g |"
done < "$SRC/v2/tests/rot-gruen.tsv"
rm -rf "$MUT"
exit "$fehler"
