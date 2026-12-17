#!/usr/bin/env bash
# Copyright (c) 2026 Proxmox Custom Scripts contributors
# License: MIT
# Source: https://github.com/FuzzyMistborn/YourDAV
#
# YourDAV addon entry point. Run on the Proxmox host. Installs YourDAV (a web
# calendar and contacts client) natively into an existing Davis LXC, next to
# Davis, and points it at that Davis. The install logic lives in the payload
# (tools/addon/lib/yourdav-payload.sh), which runs inside the container.
#
# Unattended:
#   var_target=<CTID>        the Davis container (menu when unset)
#   var_mode=install|update|remove   (default install)
#   var_yourdav_port=3000
#   var_yourdav_https=yes|no (default no: plain-HTTP LAN use; yes: a TLS
#                             reverse proxy fronts the app, Secure cookie)
#   var_yourdav_version=vX.Y.Z   (default latest release)
#   var_yes=1                skip confirmations
#   var_debug=1              trace the payload (bash -x) and keep the log

set -Eeuo pipefail

REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/oraad/proxmox-scripts/main}"
YOURDAV_PAYLOAD_URL="${YOURDAV_PAYLOAD_URL:-${REPO_RAW}/tools/addon/lib/yourdav-payload.sh}"
YOURDAV_PAYLOAD_FILE="${YOURDAV_PAYLOAD_FILE:-}"

var_mode="${var_mode:-install}"
var_yourdav_port="${var_yourdav_port:-3000}"
var_yourdav_https="${var_yourdav_https:-}"
var_yourdav_version="${var_yourdav_version:-}"
var_yes="${var_yes:-0}"
var_debug="${var_debug:-0}"

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}
say() { printf '%s\n' "$*"; }
interactive() { [[ -t 0 && -t 1 && "$var_yes" != 1 ]]; }

command -v pct >/dev/null 2>&1 || die "Run this on the Proxmox VE host (pct not found)."
[[ "${EUID:-$(id -u)}" -eq 0 ]] || die "Run as root."
case "$var_mode" in install | update | remove) ;; *) die "var_mode must be install, update or remove." ;; esac
[[ "$var_yourdav_port" =~ ^[0-9]+$ ]] && ((var_yourdav_port >= 1 && var_yourdav_port <= 65535)) ||
  die "var_yourdav_port must be 1-65535."
[[ -z "$var_yourdav_version" || "$var_yourdav_version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
  die "var_yourdav_version must look like v0.11.0."

# Running containers that hold a Davis install.
find_davis_cts() {
  local id
  while read -r id; do
    [[ "$id" =~ ^[0-9]+$ ]] || continue
    pct exec "$id" -- test -f /opt/davis/version.txt >/dev/null 2>&1 && printf '%s\n' "$id"
  done < <(pct list | awk 'NR>1 && $2=="running"{print $1}')
}

pick_target() {
  local -a cts menu
  local id name choice
  if [[ -n "${var_target:-}" ]]; then
    [[ "$var_target" =~ ^[0-9]+$ ]] || die "var_target must be a numeric CTID."
    printf '%s\n' "$var_target"
    return 0
  fi
  mapfile -t cts < <(find_davis_cts)
  ((${#cts[@]} > 0)) || die "No running container with Davis found. Install Davis first (ct/davis.sh) or set var_target."
  if ((${#cts[@]} == 1)); then
    printf '%s\n' "${cts[0]}"
    return 0
  fi
  interactive || die "Several Davis containers found (${cts[*]}); set var_target."
  for id in "${cts[@]}"; do
    name="$(pct config "$id" | awk '/^hostname:/{print $2}')"
    menu+=("$id" "${name:-ct${id}}")
  done
  choice="$(whiptail --title "YourDAV Addon" --menu "Select the Davis container" 16 60 6 "${menu[@]}" 3>&1 1>&2 2>&3)" ||
    die "Cancelled."
  printf '%s\n' "$choice"
}

CTID="$(pick_target)"
pct status "$CTID" 2>/dev/null | grep -q running || die "Container ${CTID} is not running."
pct exec "$CTID" -- test -f /opt/davis/version.txt || die "Container ${CTID} has no Davis install."

if [[ "$var_mode" == install && -z "$var_yourdav_https" ]]; then
  var_yourdav_https=no
  if interactive; then
    if whiptail --title "YourDAV Addon" --yesno \
      "Will a TLS (HTTPS) reverse proxy front YourDAV?\n\nYes: Secure session cookie, proxy headers trusted.\nNo: plain-HTTP LAN use. The cookie is not marked Secure, otherwise\nbrowsers drop it and login fails." 14 66; then
      var_yourdav_https=yes
    fi
  fi
fi
[[ -z "$var_yourdav_https" ]] && var_yourdav_https=no
[[ "$var_yourdav_https" == yes || "$var_yourdav_https" == no ]] || die "var_yourdav_https must be yes or no."

if [[ "$var_mode" == remove ]] && interactive; then
  whiptail --title "YourDAV Addon" --yesno "Remove YourDAV from container ${CTID}? Davis is not touched." 8 60 ||
    die "Cancelled."
fi

# Raise container memory for the build, restore it afterwards.
ORIG_MEM=""
restore_mem() {
  if [[ -n "$ORIG_MEM" ]]; then
    pct set "$CTID" -memory "$ORIG_MEM" >/dev/null 2>&1 || say "WARN: could not restore memory to ${ORIG_MEM} MB on ${CTID}."
  fi
}
trap restore_mem EXIT
if [[ "$var_mode" != remove ]]; then
  cur_mem="$(pct config "$CTID" | awk '/^memory:/{print $2}')"
  if [[ "$cur_mem" =~ ^[0-9]+$ ]] && ((cur_mem < 2048)); then
    say "Raising memory on ${CTID} from ${cur_mem} MB to 2048 MB for the build (restored afterwards)."
    pct set "$CTID" -memory 2048 >/dev/null
    ORIG_MEM="$cur_mem"
  fi
fi

TMP_PAYLOAD="$(mktemp)"
cleanup() {
  rm -f "$TMP_PAYLOAD"
  pct exec "$CTID" -- rm -f /root/.yourdav-payload.sh >/dev/null 2>&1 || true
  restore_mem
  ORIG_MEM=""
}
trap cleanup EXIT

if [[ -n "$YOURDAV_PAYLOAD_FILE" ]]; then
  cp "$YOURDAV_PAYLOAD_FILE" "$TMP_PAYLOAD"
else
  curl -fsSL "$YOURDAV_PAYLOAD_URL" -o "$TMP_PAYLOAD" || die "Could not download the payload from ${YOURDAV_PAYLOAD_URL}."
fi
bash -n "$TMP_PAYLOAD" || die "Downloaded payload failed a syntax check."

BASH_FLAGS=()
[[ "$var_debug" == 1 ]] && BASH_FLAGS=(-x)
pct push "$CTID" "$TMP_PAYLOAD" /root/.yourdav-payload.sh --perms 0700
say "Running YourDAV ${var_mode} in container ${CTID}..."
pct exec "$CTID" -- env \
  REPO_RAW="$REPO_RAW" \
  YOURDAV_PAYLOAD_URL="$YOURDAV_PAYLOAD_URL" \
  YOURDAV_MODE="$var_mode" \
  YOURDAV_PORT="$var_yourdav_port" \
  YOURDAV_HTTPS="$var_yourdav_https" \
  YOURDAV_TAG="$var_yourdav_version" \
  bash "${BASH_FLAGS[@]}" /root/.yourdav-payload.sh || {
  rc=$?
  die "YourDAV ${var_mode} failed in container ${CTID} (exit ${rc}); see the output above."
}
say "Done. Memory on ${CTID} is restored to its original value."
