#!/usr/bin/env bash
# Testläufe für deploy-kit v2 in Wegwerf-Containern (debian:13, Image deploy-kit-v2-test:local).
#
#   v2/tests/run-v2.sh [teil ...]   Teile: shellcheck 10-ssh 20-root 30-install 40-werkzeuge rot-gruen-1 … rot-gruen-4 (Standard: alle)
#
# Je Teil ein eigener `docker run --rm` (kein Netz, kein Port, Repo nur lesend), damit jeder Lauf kurz bleibt.
# Vor jedem Lauf wird freier Arbeitsspeicher geprüft (Regel des Hosts: available >= 1200 MB).
set -euo pipefail
KIT="$(cd "$(dirname "$0")/../.." && pwd)"
IMAGE=deploy-kit-v2-test:local
MIN_MB="${DK_MIN_MB:-1200}"
TEILE=("$@"); [[ ${#TEILE[@]} -gt 0 ]] || TEILE=(shellcheck 10-ssh 20-root 30-install 40-werkzeuge rot-gruen-1 rot-gruen-2 rot-gruen-3 rot-gruen-4)

docker image inspect "$IMAGE" >/dev/null 2>&1 || docker build -q -t "$IMAGE" "$KIT/v2/tests" >/dev/null

warte_ram() {
  local frei
  while frei="$(free -m | awk '/^Mem:/ { print $7 }')"; (( frei < MIN_MB )); do
    echo "Warte auf RAM (available ${frei} MB < ${MIN_MB} MB)" >&2; sleep 20
  done
}

gesamt=0
for teil in "${TEILE[@]}"; do
  warte_ram
  case "$teil" in
    rot-gruen-[1-4]) cmd=(/src/v2/tests/rot-gruen.sh "${teil#rot-gruen-}" 4) ;;
    shellcheck) cmd=(shellcheck -x -P /src/v2/lib /src/v2/server/deploy-kit-v2 /src/v2/server/deploy-kit-ssh-v2
                      /src/v2/server/install-v2.sh /src/v2/bin/deploy-kit-v2-manifest /src/v2/bin/deploy-kit-v2-sign
                      /src/v2/lib/deploy-kit-v2-common.sh /src/v2/tests/run-v2.sh /src/v2/tests/rot-gruen.sh
                      /src/v2/tests/helpers.bash) ;;
    *) [[ -f "$KIT/v2/tests/$teil.bats" ]] || { echo "unbekannter Teil $teil" >&2; exit 2; }
       cmd=(bats --print-output-on-failure "/src/v2/tests/$teil.bats") ;;
  esac
  echo "==== $teil"
  rc=0
  timeout 300 docker run --rm --name "deploy-kit-v2-${teil}" --hostname localhost --network none -v "$KIT:/src:ro" "$IMAGE" "${cmd[@]}" || rc=$?
  echo "==== $teil: exit $rc"
  (( rc == 0 )) || gesamt=1
done
exit "$gesamt"
