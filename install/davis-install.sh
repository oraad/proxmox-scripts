#!/usr/bin/env bash

# Copyright (c) 2026 Proxmox Custom Scripts contributors
# License: MIT
# Source: https://github.com/tchapi/davis | Github: https://github.com/tchapi/davis

REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/oraad/proxmox-scripts/main}"

source /dev/stdin <<<"$FUNCTIONS_FILE_PATH"
color
verb_ip6
catch_errors

if [[ -f /etc/alpine-release ]]; then
  msg_error "Davis is installed on Debian 13 only — use the default template."
  exit 1
fi

setting_up_container
network_check
update_os

msg_info "Installing update menu dependencies"
$STD apt-get install -y whiptail
msg_ok "Installed update menu dependencies"

msg_info "Installing dependencies"
$STD apt-get install -y curl ca-certificates openssl jq unzip nginx composer \
  php-fpm php-cli php-sqlite3 php-gd php-zip php-intl php-xml php-mbstring php-curl
msg_ok "Installed dependencies"

PHP_VER="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')"
PHP_SOCK="/run/php/php${PHP_VER}-fpm.sock"

msg_info "Installing ${APPLICATION:-Davis}"
DAVIS_TAG="$(curl -fsSL https://api.github.com/repos/tchapi/davis/releases/latest | jq -r '.tag_name')"
if [[ ! "$DAVIS_TAG" =~ ^v[0-9][0-9A-Za-z._-]*$ ]]; then
  msg_error "Could not determine the latest Davis release"
  exit 1
fi
mkdir -p /opt/davis
curl -fsSL "https://github.com/tchapi/davis/archive/refs/tags/${DAVIS_TAG}.tar.gz" | tar -xz --strip-components=1 -C /opt/davis
echo "${DAVIS_TAG#v}" >/opt/davis/version.txt

admin_user="${var_admin_user:-admin}"
if [[ ! "$admin_user" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  msg_warn "Invalid admin username '${admin_user}' — falling back to 'admin'"
  admin_user="admin"
fi
admin_password="${var_admin_password:-$(openssl rand -base64 18 | tr -d '/+=' | head -c 24)}"
if [[ "$admin_password" == *"'"* || "$admin_password" == *$'\n'* ]]; then
  msg_warn "var_admin_password contains a quote or newline — generating a password instead"
  admin_password="$(openssl rand -base64 18 | tr -d '/+=' | head -c 24)"
fi

app_timezone="${var_timezone:-$(cat /etc/timezone 2>/dev/null || true)}"
if [[ -z "$app_timezone" || "$app_timezone" == "Etc/UTC" ]] || ! [[ -e "/usr/share/zoneinfo/${app_timezone}" ]]; then
  app_timezone="UTC"
fi

cat >/opt/davis/.env.local <<EOF
APP_ENV=prod
APP_SECRET=$(openssl rand -hex 32)
DATABASE_DRIVER=sqlite
DATABASE_URL=sqlite:///%kernel.project_dir%/var/data.db
ADMIN_LOGIN=${admin_user}
ADMIN_PASSWORD='${admin_password}'
APP_TIMEZONE=${app_timezone}
EOF
chmod 640 /opt/davis/.env.local

cd /opt/davis || exit 1
$STD env COMPOSER_ALLOW_SUPERUSER=1 APP_ENV=prod composer install --no-dev --optimize-autoloader --no-interaction
mkdir -p /opt/davis/var/log /opt/davis/var/cache
chown -R www-data:www-data /opt/davis/var
chown root:www-data /opt/davis/.env.local
$STD runuser -u www-data -- php bin/console doctrine:migrations:migrate --no-interaction
$STD runuser -u www-data -- php bin/console cache:clear
# anything root created above (composer scripts, first log write) must belong to the web user
chown -R www-data:www-data /opt/davis/var
msg_ok "Installed ${APPLICATION:-Davis} ${DAVIS_TAG}"

msg_info "Configuring nginx"
cat >/etc/nginx/sites-available/davis <<EOF
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    root /opt/davis/public;
    index index.php;
    client_max_body_size 64m;

    location = /.well-known/caldav  { return 301 /dav/; }
    location = /.well-known/carddav { return 301 /dav/; }

    location / {
        try_files \$uri /index.php\$is_args\$args;
    }

    location ~ ^/index\.php(/|\$) {
        fastcgi_pass unix:${PHP_SOCK};
        fastcgi_split_path_info ^(.+\.php)(/.*)\$;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        fastcgi_param DOCUMENT_ROOT \$realpath_root;
        internal;
    }

    location ~ \.php\$ { return 404; }
}
EOF
rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/davis /etc/nginx/sites-enabled/davis
nginx -t
systemctl enable -q --now "php${PHP_VER}-fpm" nginx
systemctl restart nginx
msg_ok "Configured nginx"

CT_IP="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -m1 -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || true)"
CT_IP="${CT_IP:-<container-ip>}"

mkdir -p /etc/davis
cat >/etc/davis/credentials.txt <<EOF
Davis admin account
  Web UI: http://${CT_IP}/
  CalDAV/CardDAV base URL: http://${CT_IP}/dav/
  Username: ${admin_user}
  Password: ${admin_password}

Config: /opt/davis/.env.local
Data: /opt/davis/var/data.db (SQLite)
Timezone: APP_TIMEZONE in /opt/davis/.env.local (currently ${app_timezone})
EOF
chmod 600 /etc/davis/credentials.txt

echo -e "${INFO}${YW} Admin username:${CL} ${admin_user}"
echo -e "${INFO}${YW} Admin password (shown once):${CL} ${admin_password}"
echo -e "${INFO}${YW} Credentials saved to:${CL} /etc/davis/credentials.txt"

motd_ssh
customize

cat <<EOF >/usr/bin/update
#!/usr/bin/env bash
# Update entrypoint (generated) — resolves this app's ct script from its source repo.
export SCRIPT_SLUG="davis"
export UPDATE_SCRIPT_NAME="davis"
export COMMUNITY_SCRIPTS_URL="${REPO_RAW}"
set -a
[ -f /etc/profile.d/90-http-proxy.sh ] && . /etc/profile.d/90-http-proxy.sh
set +a
bash -c "\$(curl -fsSL "\${COMMUNITY_SCRIPTS_URL}/ct/davis.sh")"
EOF
chmod +x /usr/bin/update

cleanup_lxc
