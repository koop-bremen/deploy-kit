#!/usr/bin/env bash
# deploy-kit v2 – Einrichtung einer App auf dem Zielserver (Hendrik, als root, aus einer Kopie des Repos).
#
#   install-v2.sh <app> --deploy-user <name> --signer <id> --apply <pfad> --healthcheck <pfad> [--ausfuehren]
#
# Ohne --ausfuehren: Trockenlauf, zeigt nur die Schritte. Idempotent: ein zweiter Lauf ändert nichts.
# Setzt keinen Schlüssel; gibt die authorized_keys-Zeile als Vorlage aus. Fasst nichts von v1
# (/usr/local/sbin/deploy-kit, /etc/deploy-kit/<app>/, /etc/sudoers.d/deploy-kit) und nichts anderer Apps an.
# Exit: 0 ok, 1 nicht root/Programm fehlt, 2 Aufruf, 3 Datei/Benutzer weicht ab, 4 visudo, 5 vorhandene App-Konfiguration ungültig.
set -euo pipefail
export LC_ALL=C
HIER="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/deploy-kit-v2-common.sh
. "$HIER/../lib/deploy-kit-v2-common.sh"
DK_PROG=install-v2.sh

# Quelladressen des Sprungrechners falcon (Spezifikation 3.6). Einzige Stelle im Code.
# DEPLOY_KIT_V2_SSH_FROM überschreibt nur die ausgegebene Vorlage (Tests: Dokumentationsadressen).
FALCON_FROM="144.76.96.70,2a01:4f8:192:3145::5"
SSH_FROM="${DEPLOY_KIT_V2_SSH_FROM:-$FALCON_FROM}"

fehler() { echo "install-v2.sh: $1" >&2; exit "${2:-2}"; }
[[ $# -ge 1 ]] || { sed -n '2,9p' "$0" >&2; exit 2; }
APP="$1"; shift
DEPLOY_USER=""; SIGNER=""; APPLY=""; HEALTH=""; AUSFUEHREN=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deploy-user) DEPLOY_USER="${2:-}"; shift 2 ;;
    --signer)      SIGNER="${2:-}"; shift 2 ;;
    --apply)       APPLY="${2:-}"; shift 2 ;;
    --healthcheck) HEALTH="${2:-}"; shift 2 ;;
    --ausfuehren)  AUSFUEHREN=1; shift ;;
    *) fehler "unbekannte Option $1" ;;
  esac
done
[[ "$APP" =~ $DK_APP_RE ]] || fehler "ungültiger App-Name"
[[ "$DEPLOY_USER" =~ $DK_USER_RE ]] || fehler "--deploy-user fehlt oder ungültig"
[[ "$SIGNER" =~ $DK_SIGNER_RE ]] || fehler "--signer fehlt oder ungültig"
[[ "$APPLY" =~ $DK_HOOK_RE && "$APPLY" != *..* ]] || fehler "--apply muss ein absoluter Pfad sein"
[[ "$HEALTH" =~ $DK_HOOK_RE && "$HEALTH" != *..* ]] || fehler "--healthcheck muss ein absoluter Pfad sein"
if [[ $AUSFUEHREN -eq 1 ]]; then
  [[ $EUID -eq 0 ]] || fehler "mit --ausfuehren nur als root" 1
  for p in bash ssh-keygen jq flock tar sudo visudo timeout logger realpath useradd; do
    command -v "$p" >/dev/null || fehler "$p fehlt (Debian 13: apt install openssh-client jq sudo util-linux)" 1
  done
fi

schritt() { if [[ $AUSFUEHREN -eq 1 ]]; then echo "+ $*"; else echo "WÜRDE: $*"; fi; }
mach() { schritt "$*"; if [[ $AUSFUEHREN -eq 1 ]]; then "$@"; fi; }

# Datei mit genau diesem Inhalt anlegen; vorhandene gleiche Datei bleibt, abweichende → Abbruch (nichts überschreiben).
vorhanden() { # 0 = mit gleichem Inhalt vorhanden (nur Eigentümer/Rechte nachziehen), 1 = fehlt, abweichend → Abbruch
  [[ -e "$1" ]] || return 1
  [[ "$(cat "$1")" == "$3" ]] || fehler "$1 existiert mit anderem Inhalt – bitte von Hand prüfen, nichts geändert" 3
  echo "= $1 unverändert"
  mach chown root:root "$1"; mach chmod "$2" "$1"
}
datei() { # $1 Ziel, $2 Modus, $3 Inhalt, $4 "pruefe-sudoers" optional
  local ziel="$1" modus="$2" inhalt="$3" tmp
  vorhanden "$ziel" "$modus" "$inhalt" && return 0  # PRUEFUNG:install-idempotent
  schritt "$ziel anlegen (root, $modus)"
  [[ $AUSFUEHREN -eq 1 ]] || return 0
  tmp="$(mktemp)"
  printf '%s\n' "$inhalt" > "$tmp"
  if [[ "${4:-}" == pruefe-sudoers ]]; then
    visudo -cf "$tmp" >/dev/null || { rm -f "$tmp"; fehler "visudo -cf lehnt $ziel ab – nichts installiert" 4; }  # PRUEFUNG:install-visudo
  fi
  install -o root -g root -m "$modus" "$tmp" "$ziel"
  rm -f "$tmp"
}

HOME_DIR="$DK_VAR/$APP"

# Vorhandene App-Konfiguration gilt: wird nie überschrieben, nur geprüft – vor jeder Änderung.
# Ungültig (Rechte, Pflichtschlüssel, Werte, anderer deploy_user) → Exit 5, nichts geändert.
CONF="$DK_ETC/apps/$APP.conf"
declare -A VORSCHLAG=([deploy_user]="$DEPLOY_USER" [signer]="$SIGNER" [apply_hook]="$APPLY" [healthcheck_hook]="$HEALTH"
  [max_payload_mb]=512 [keep_releases]=5 [apply_timeout]=600 [healthcheck_timeout]=120)
CONF_INHALT=""
for k in $DK_CONF_SCHLUESSEL; do CONF_INHALT+="$k=${VORSCHLAG[$k]}"$'\n'; done
CONF_INHALT="${CONF_INHALT%$'\n'}"
CONF_VORHANDEN=0
ungueltig() { fehler "vorhandene $CONF ungültig: $1 – nichts geändert" 5; }
if [[ -e "$CONF" || -L "$CONF" ]]; then
  CONF_VORHANDEN=1
  { [[ -f "$CONF" ]] && dk_root_safe "$CONF" && (( (8#$(stat -c %a "$CONF") & 8#004) != 0 )); } || ungueltig "muss eine Datei sein, root gehören, nur für root schreibbar und für den Deploy-User lesbar (0644)"  # PRUEFUNG:install-conf
  for k in deploy_user signer apply_hook healthcheck_hook; do grep -q "^$k=" "$CONF" || ungueltig "Pflichtschlüssel $k fehlt"; done  # PRUEFUNG:install-conf
  ( dk_load_conf "$APP" ) || ungueltig "siehe Meldung davor"  # PRUEFUNG:install-conf
  dk_load_conf "$APP"
  [[ "$CONF_deploy_user" == "$DEPLOY_USER" ]] || ungueltig "deploy_user passt nicht zu --deploy-user (Benutzer, sudoers und staging gelten für --deploy-user)"  # PRUEFUNG:install-conf
fi

# 1. Programme (gleicher Inhalt → install ist idempotent)
mach install -d -o root -g root -m 0755 /usr/local/lib/deploy-kit-v2
mach install -o root -g root -m 0644 "$HIER/../lib/deploy-kit-v2-common.sh" /usr/local/lib/deploy-kit-v2/common.sh
mach install -o root -g root -m 0755 "$HIER/deploy-kit-v2" /usr/local/sbin/deploy-kit-v2
mach install -o root -g root -m 0755 "$HIER/deploy-kit-ssh-v2" /usr/local/bin/deploy-kit-ssh-v2

# 2. Verzeichnisse
mach install -d -o root -g root -m 0755 /etc/deploy-kit /etc/deploy-kit/v2 "$DK_ETC/apps" "$DK_VAR" "$DK_SRV" \
  "$DK_SRV/$APP" "$DK_SRV/$APP/releases"

# 3. Deploy-User: Systemuser ohne Passwort ('*' statt '!', sonst lehnt sshd ohne PAM den Schlüssel ab)
BENUTZER_DA=0
id "$DEPLOY_USER" >/dev/null 2>&1 && BENUTZER_DA=1  # PRUEFUNG:install-idempotent
if [[ $BENUTZER_DA -eq 1 ]]; then
  echo "= Benutzer $DEPLOY_USER existiert"
  [[ "$(getent passwd "$DEPLOY_USER" | cut -d: -f6)" == "$HOME_DIR" ]] \
    || fehler "Benutzer $DEPLOY_USER existiert mit anderem Home – nichts geändert" 3
else
  mach useradd --system --user-group --no-create-home --home-dir "$HOME_DIR" --shell /bin/sh "$DEPLOY_USER"
  mach usermod -p '*' "$DEPLOY_USER"
fi
# Home und .ssh gehören root: der Deploy-User kann seine authorized_keys nicht ändern.
mach install -d -o root -g root -m 0755 "$HOME_DIR" "$HOME_DIR/.ssh"
if [[ -e "$HOME_DIR/.ssh/authorized_keys" ]]; then echo "= $HOME_DIR/.ssh/authorized_keys vorhanden – unverändert"
else mach install -o root -g root -m 0644 /dev/null "$HOME_DIR/.ssh/authorized_keys"; fi
mach install -d -o "$DEPLOY_USER" -g "$DEPLOY_USER" -m 0700 "$HOME_DIR/staging"

# 4. Konfiguration, allowed_signers, sudoers
if [[ $CONF_VORHANDEN -eq 0 ]]; then datei "$CONF" 0644 "$CONF_INHALT"
elif [[ "$(cat "$CONF")" == "$CONF_INHALT" ]]; then echo "= $CONF unverändert"
else
  # Nur Schlüsselnamen ausgeben, keine Werte.
  abweichend=""
  for k in $DK_CONF_SCHLUESSEL; do v="CONF_$k"; [[ "${!v}" == "${VORSCHLAG[$k]}" ]] || abweichend+=" $k"; done
  if [[ -n "$abweichend" ]]; then abweichend="abweichend vom Vorschlag:$abweichend"; else abweichend="Werte wie Vorschlag"; fi
  echo "HINWEIS: vorhandene Konfiguration $CONF übernommen, nicht geändert; $abweichend"
fi
# Ab hier gelten die Werte der vorhandenen Konfiguration (Hinweise zu Hooks und allowed_signers).
if [[ $CONF_VORHANDEN -eq 1 ]]; then SIGNER="$CONF_signer"; APPLY="$CONF_apply_hook"; HEALTH="$CONF_healthcheck_hook"; fi
if [[ -e "$DK_ETC/allowed_signers" ]]; then echo "= $DK_ETC/allowed_signers vorhanden – unverändert"; mach chmod 0644 "$DK_ETC/allowed_signers"
else mach install -o root -g root -m 0644 /dev/null "$DK_ETC/allowed_signers"; fi
datei "/etc/sudoers.d/deploy-kit-v2-$APP" 0440 \
  "$DEPLOY_USER ALL=(root) NOPASSWD: /usr/local/sbin/deploy-kit-v2 deploy $APP *" pruefe-sudoers
if [[ $AUSFUEHREN -eq 1 ]]; then
  visudo -cf "/etc/sudoers.d/deploy-kit-v2-$APP" >/dev/null || fehler "visudo -cf lehnt /etc/sudoers.d/deploy-kit-v2-$APP ab" 4
fi

# 5. Hinweise (Hooks prüft deploy-kit-v2 bei jedem Deploy erneut)
for h in "$APPLY" "$HEALTH"; do
  if [[ -f "$h" && -x "$h" ]] && dk_root_safe_pfad "$h"; then echo "= Hook $h in Ordnung"
  else echo "HINWEIS: Hook $h fehlt oder ist nicht root-eigen/ausführbar/nur für root schreibbar – Deploy bricht sonst ab"; fi
done
# Empfehlung: eine Zeile je Signer mit namespaces="deploy-kit-v2@*" (gilt für alle v2-Apps, nicht für v1).
# Hinweis, solange keine Zeile des Signers den Namespace dieser App erlaubt.
signer_zeile_da() {
  local zeile ns
  while IFS= read -r zeile; do
    [[ "$zeile" == "$SIGNER "* && "$zeile" =~ namespaces=\"([^\"]*)\" ]] || continue
    ns=",${BASH_REMATCH[1]},"
    if [[ "$ns" == *",deploy-kit-v2@*,"* || "$ns" == *",deploy-kit-v2@$APP,"* ]]; then return 0; fi
  done < "$DK_ETC/allowed_signers"
  return 1
}
if ! signer_zeile_da 2>/dev/null; then  # PRUEFUNG:install-signers
  echo "HINWEIS: $DK_ETC/allowed_signers braucht für $APP eine Zeile (empfohlen, gilt für alle v2-Apps):"
  echo "  $SIGNER namespaces=\"deploy-kit-v2@*\" <öffentlicher-signierschlüssel>"
fi
echo "Vorlage für $HOME_DIR/.ssh/authorized_keys (Schlüssel setzt Hendrik):"
echo "restrict,from=\"$SSH_FROM\",command=\"/usr/local/bin/deploy-kit-ssh-v2 $APP\" <öffentlicher-schlüssel>"
if [[ $AUSFUEHREN -eq 0 ]]; then echo "Trockenlauf – nichts geändert. Ausführen mit --ausfuehren."; fi
