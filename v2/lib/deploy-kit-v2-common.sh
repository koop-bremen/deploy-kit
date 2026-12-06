# shellcheck shell=bash
# shellcheck disable=SC2034  # Konstanten werden von den einbindenden Programmen genutzt
# deploy-kit v2 – gemeinsame Prüfungen für deploy-kit-ssh-v2 und deploy-kit-v2 (Serverseite).
# Wird nach /usr/local/lib/deploy-kit-v2/common.sh installiert (root, 0644) und von beiden Programmen
# über diesen festen Pfad geladen. Keine Umgebungsvariable verändert Pfade oder Prüfungen.
#
# Zeilen mit "# PRUEFUNG:<id>" sind einzelne Sicherheitsprüfungen. v2/tests/rot-gruen.sh ersetzt genau
# diese Zeile durch ":" und weist nach, dass der zugehörige Test dann fehlschlägt.

DK_ETC=/etc/deploy-kit/v2
DK_VAR=/var/lib/deploy-kit/v2
DK_SRV=/srv/deploy-kit/v2
DK_LOCKDIR=/run/deploy-kit-v2   # Sperren je App; root, 0755 (legt deploy-kit-v2 an, nicht das weltbeschreibbare /run/lock)
DK_LIBEXEC=/usr/local/sbin/deploy-kit-v2

DK_APP_RE='^[a-z][a-z0-9-]{1,30}$'
DK_TAG_RE='^v[0-9]+\.[0-9]+\.[0-9]+$'
# Spezifikation 3.1: nur [A-Za-z0-9._-]; zusätzlich kein führender Punkt/Bindestrich (kein ".", "..",
# keine versteckten Dateien, keine Verwechslung mit Optionen) und höchstens 128 Zeichen.
DK_NAME_RE='^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$'
DK_USER_RE='^[a-z_][a-z0-9_-]{0,31}$'
DK_SIGNER_RE='^[A-Za-z0-9_][A-Za-z0-9._@+-]{0,127}$'
DK_HOOK_RE='^/[A-Za-z0-9._/-]+$'
DK_RESERVIERT=(manifest.json manifest.sig)
DK_CONF_SCHLUESSEL="deploy_user signer apply_hook healthcheck_hook max_payload_mb keep_releases apply_timeout healthcheck_timeout"

DK_PROG="${DK_PROG:-deploy-kit-v2}"
DK_APP=""

dk_log() {
  local zeile="${DK_APP:-?} $*"
  # Ausgabe an den Aufrufer ist nie tödlich (geschlossene Gegenseite nach Verbindungsabbruch, Issue #9).
  printf '%s: %s\n' "$DK_PROG" "$zeile" >&2 || true
  logger -t deploy-kit-v2 -- "$DK_PROG $zeile" 2>/dev/null || true
}
dk_die() { dk_log "FEHLER: $1"; exit "${2:-1}"; }

# Datei oder Verzeichnis gehört root und ist weder für die Gruppe noch für andere schreibbar; kein Symlink.
dk_root_safe() {
  local p="$1" eig modus
  [[ -e "$p" && ! -L "$p" ]] || return 1
  eig="$(stat -c %u "$p")"; modus="$(stat -c %a "$p")"
  [[ "$eig" == 0 ]] || return 1
  (( (8#$modus & 8#022) == 0 ))
}

# Wie dk_root_safe, zusätzlich alle übergeordneten Verzeichnisse (Ersetzen über das Verzeichnis ausgeschlossen).
dk_root_safe_pfad() {
  local p="$1"
  dk_root_safe "$p" || return 1
  p="$(dirname "$p")"
  while [[ "$p" != / ]]; do dk_root_safe "$p" || return 1; p="$(dirname "$p")"; done
}

# Konfiguration /etc/deploy-kit/v2/apps/<app>.conf: Schlüssel=Wert, wird geparst, nie gesourct.
dk_load_conf() {
  local app="$1" conf zeile key val
  conf="$DK_ETC/apps/$app.conf"
  [[ -f "$conf" ]] || dk_die "keine Konfiguration für '$app'" 10
  dk_root_safe "$conf" || dk_die "$conf muss root gehören und darf nur für root schreibbar sein" 10  # PRUEFUNG:conf-rechte
  CONF_deploy_user=""; CONF_signer=""; CONF_apply_hook=""; CONF_healthcheck_hook=""
  CONF_max_payload_mb=512; CONF_keep_releases=5; CONF_apply_timeout=600; CONF_healthcheck_timeout=120
  local -A gesehen=()
  while IFS= read -r zeile || [[ -n "$zeile" ]]; do
    [[ -z "$zeile" || "$zeile" == \#* ]] && continue
    [[ "$zeile" == *=* ]] || dk_die "Zeile ohne '=' in $conf" 10
    key="${zeile%%=*}"; val="${zeile#*=}"
    [[ " $DK_CONF_SCHLUESSEL " == *" $key "* ]] || dk_die "unbekannter Schlüssel in $conf" 10  # PRUEFUNG:conf-unbekannt
    [[ -z "${gesehen[$key]:-}" ]] || dk_die "Schlüssel '$key' doppelt in $conf" 10
    gesehen[$key]=1
    printf -v "CONF_$key" '%s' "$val"
  done < "$conf"
  [[ "$CONF_deploy_user" =~ $DK_USER_RE ]] || dk_die "deploy_user ungültig" 10
  [[ "$CONF_signer" =~ $DK_SIGNER_RE ]] || dk_die "signer ungültig" 10
  [[ "$CONF_apply_hook" =~ $DK_HOOK_RE && "$CONF_apply_hook" != *..* ]] || dk_die "apply_hook ungültig" 10
  [[ "$CONF_healthcheck_hook" =~ $DK_HOOK_RE && "$CONF_healthcheck_hook" != *..* ]] || dk_die "healthcheck_hook ungültig" 10
  dk_zahl "$CONF_max_payload_mb" 1 4096 || dk_die "max_payload_mb ungültig (1–4096)" 10
  dk_zahl "$CONF_keep_releases" 2 100 || dk_die "keep_releases ungültig (2–100)" 10
  dk_zahl "$CONF_apply_timeout" 1 86400 || dk_die "apply_timeout ungültig" 10
  dk_zahl "$CONF_healthcheck_timeout" 1 86400 || dk_die "healthcheck_timeout ungültig" 10
  DK_MAX_BYTES=$(( CONF_max_payload_mb * 1024 * 1024 ))
}

dk_zahl() { [[ "$1" =~ ^[1-9][0-9]{0,5}$ ]] && (( $1 >= $2 && $1 <= $3 )); }

dk_name_ok() {
  local n="$1" r
  [[ "$n" =~ $DK_NAME_RE ]] || return 1
  for r in "${DK_RESERVIERT[@]}"; do [[ "$n" != "$r" ]] || return 1; done
}

# Release-Kennung, auf die ein Zeiger (current/previous) zeigt; leer, wenn keiner.
dk_zeiger() {
  local z
  z="$(readlink "$DK_SRV/$DK_APP/$1" 2>/dev/null || true)"
  z="${z##*/}"
  if [[ "$z" =~ $DK_TAG_RE ]]; then printf '%s' "$z"; fi
}

# Erwartete Einträge (sortiert): manifest.json, manifest.sig und alle Dateinamen aus dem Manifest.
# Liest ein noch NICHT geprüftes Manifest – Ergebnis dient nur dem Mengenvergleich.
dk_erwartet() {
  { printf '%s\n' "${DK_RESERVIERT[@]}"; jq -r '.files[]?.name? // empty | strings' "$1" 2>/dev/null; } | LC_ALL=C sort
}
