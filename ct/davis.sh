#!/usr/bin/env bash
# Copyright (c) 2026 Proxmox Custom Scripts contributors
# License: MIT
# Source: https://github.com/tchapi/davis | Github: https://github.com/tchapi/davis

REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/oraad/proxmox-scripts/main}"
source <(curl -fsSL "${REPO_RAW}/misc/build.func")

APP="Davis"
NSAPP="davis"
var_tags="${var_tags:-calendar;contacts;caldav;carddav;native}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-1024}"
var_disk="${var_disk:-4}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_unprivileged="${var_unprivileged:-1}"
apply_debian13_lxc_defaults
var_arm64="${var_arm64:-yes}"

header_info "$APP"
variables
NSAPP="davis"
var_install="davis-install"
color
catch_errors

function davis_primary_ipv4() {
  local ip="${LOCAL_IP:-${IP:-}}"
  if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ && "$ip" != "127.0.0.1" ]]; then
    printf '%s\n' "$ip"
    return 0
  fi
  ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}')"
  if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ && "$ip" != "127.0.0.1" ]]; then
    printf '%s\n' "$ip"
    return 0
  fi
  if declare -f get_current_ip >/dev/null 2>&1; then
    ip="$(get_current_ip)"
    ip="${ip%% *}"
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ && "$ip" != "127.0.0.1" && "$ip" != "Unknown" ]]; then
      printf '%s\n' "$ip"
      return 0
    fi
  fi
  ip="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -m1 -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || true)"
  [[ -n "$ip" && "$ip" != "127.0.0.1" ]] || ip="127.0.0.1"
  printf '%s\n' "$ip"
}

function davis_show_url() {
  local ip
  ip="$(davis_primary_ipv4)"
  echo -e "${INFO}${YW} Access the Davis web UI at:${CL}"
  echo -e "${TAB}${GATEWAY}${BGN}http://${ip}/${CL}"
  echo -e "${INFO}${YW} CalDAV/CardDAV base URL:${CL} http://${ip}/dav/"
}

function davis_php_service() {
  printf 'php%s-fpm\n' "$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')"
}

function update_script() {
  header_info
  check_container_storage
  check_container_resources

  if [[ ! -f /opt/davis/version.txt ]]; then
    msg_error "No ${APP} Installation Found!"
    exit
  fi

  UPD=$(msg_menu "${APP} Update Options" \
    "1" "Update ${APP}" \
    "2" "Remove Unused Packages" \
    "3" "Restart ${APP}")

  if [[ "$UPD" == "1" ]]; then
    msg_info "Updating base system"
    $STD apt update
    $STD apt -y upgrade
    msg_ok "Base system updated"

    local current latest tag backup php_svc
    current="$(cat /opt/davis/version.txt)"
    tag="$(curl -fsSL https://api.github.com/repos/tchapi/davis/releases/latest | jq -r '.tag_name')"
    if [[ ! "$tag" =~ ^v[0-9][0-9A-Za-z._-]*$ ]]; then
      msg_error "Could not determine the latest ${APP} release"
      exit 1
    fi
    latest="${tag#v}"
    if [[ "$current" == "$latest" ]]; then
      msg_ok "${APP} is already up to date (${current})"
      exit
    fi

    msg_info "Updating ${APP} to ${latest}"
    backup="$(mktemp -d)"
    php_svc="$(davis_php_service)"
    systemctl stop nginx "$php_svc"
    cp -a /opt/davis/.env.local "$backup/.env.local"
    cp -a /opt/davis/var/data.db* "$backup/" 2>/dev/null || true

    if ! curl -fsSL "https://github.com/tchapi/davis/archive/refs/tags/${tag}.tar.gz" -o "$backup/davis.tar.gz"; then
      systemctl start "$php_svc" nginx
      msg_error "Download failed; ${APP} left unchanged"
      exit 1
    fi
    find /opt/davis -mindepth 1 -maxdepth 1 ! -name var -exec rm -rf {} +
    tar -xzf "$backup/davis.tar.gz" --strip-components=1 -C /opt/davis
    echo "$current" >/opt/davis/version.txt
    cp -a "$backup/.env.local" /opt/davis/.env.local

    mkdir -p /opt/davis/var/log /opt/davis/var/cache
    cd /opt/davis || exit 1
    if ! { env COMPOSER_ALLOW_SUPERUSER=1 APP_ENV=prod composer install --no-dev --optimize-autoloader --no-interaction >/dev/null 2>&1 &&
      chown -R www-data:www-data /opt/davis/var &&
      chown root:www-data /opt/davis/.env.local &&
      runuser -u www-data -- php bin/console doctrine:migrations:migrate --no-interaction >/dev/null 2>&1 &&
      runuser -u www-data -- php bin/console cache:clear >/dev/null 2>&1 &&
      chown -R www-data:www-data /opt/davis/var; }; then
      systemctl start "$php_svc" nginx
      msg_error "Update failed; backup kept in ${backup} (.env.local, data.db). Re-run update after fixing."
      exit 1
    fi
    echo "$latest" >/opt/davis/version.txt
    systemctl start "$php_svc" nginx
    rm -rf "$backup"
    msg_ok "Updated ${APP} to ${latest}"

    msg_ok "Updated successfully!"
    davis_show_url
    exit
  fi

  if [[ "$UPD" == "2" ]]; then
    msg_info "Removing unused packages"
    $STD apt -y autoremove
    $STD apt clean
    msg_ok "Removed unused packages"
    exit
  fi

  if [[ "$UPD" == "3" ]]; then
    msg_info "Restarting ${APP}"
    systemctl restart "$(davis_php_service)" nginx
    msg_ok "Restarted ${APP}"
    davis_show_url
    exit
  fi
}

function prompt_admin_details() {
  [[ -n "${var_admin_user+x}" ]] && return 0
  is_unattended && return 0

  stop_spinner
  var_admin_user="$(prompt_input "Davis admin username:" "admin" 40)"
  var_admin_user="${var_admin_user:-admin}"
  if [[ ! "$var_admin_user" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
    msg_warn "Invalid username '${var_admin_user}' — falling back to 'admin'"
    var_admin_user="admin"
  fi
  export var_admin_user
}

# Ensure Silent/Verbose/Cancel menu works (start() requires whiptail)
if ! command -v pveversion &>/dev/null && ! command -v whiptail &>/dev/null; then
  apt-get update -qq >/dev/null 2>&1 || true
  apt-get install -y -qq whiptail >/dev/null 2>&1 || true
fi

start
prompt_admin_details
build_container
description

msg_ok "Completed successfully!\n"
echo -e "${CREATING}${GN}${APP} setup has been successfully initialized!${CL}"
echo -e "${INFO}${YW} Admin credentials (created at install):${CL} saved to /etc/davis/credentials.txt (mode 0600)"
echo -e "${INFO}${YW} Admin username:${CL} ${var_admin_user:-admin}"
davis_show_url
