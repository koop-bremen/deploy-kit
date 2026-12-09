#!/usr/bin/env bash
# Startet tests/root.sh als root in einem Wegwerf-Container (Image wie v2/tests/run-v2.sh: <ordner>-test:local).
#
#   tests/run-root.sh
#
# Kein Netz, kein Port, Repo nur lesend eingebunden. Vor dem Lauf wird freier Arbeitsspeicher geprüft.
set -euo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
ORDNER="$(basename "$KIT" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_.\n-' '-')"
IMAGE="${DK_TEST_IMAGE:-$ORDNER-test:local}"  # gleiches Dockerfile wie v2/tests; DK_TEST_IMAGE nutzt ein vorhandenes
MIN_MB="${DK_MIN_MB:-1200}"
frei="$(free -m | awk '/^Mem:/ { print $7 }')"
(( frei >= MIN_MB )) || { echo "zu wenig RAM (available ${frei} MB < ${MIN_MB} MB)" >&2; exit 3; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || docker build -q -t "$IMAGE" "$KIT/v2/tests" >/dev/null
name="$ORDNER-root"; rc=0
timeout 300 docker run --rm --name "$name" --network none -v "$KIT:/src:ro" "$IMAGE" bash /src/tests/root.sh "$@" || rc=$?
if (( rc == 124 )); then echo "Zeitüberschreitung – stoppe $name" >&2; docker stop -t 5 "$name" >/dev/null 2>&1 || true; fi
exit "$rc"
