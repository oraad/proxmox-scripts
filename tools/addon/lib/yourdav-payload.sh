#!/usr/bin/env bash
# Copyright (c) 2026 Proxmox Custom Scripts contributors
# License: MIT
# Source: https://github.com/FuzzyMistborn/YourDAV
#
# YourDAV payload. Runs INSIDE an existing Davis LXC (Debian 13) as root.
# The host entry point (tools/addon/add-yourdav.sh) pushes and runs it; the
# container's /usr/local/bin/update-yourdav re-fetches and runs it again.
#
# Inputs (environment):
#   YOURDAV_MODE=install|update|remove   (default install)
#   YOURDAV_PORT=3000                    listen port
#   YOURDAV_HTTPS=yes|no                 yes: a TLS reverse proxy fronts the app
#                                        (Secure cookie, TRUST_PROXY=true);
#                                        no: plain-HTTP LAN use (NODE_ENV=development)
#   YOURDAV_TAG=vX.Y.Z                   release to install (default latest)
#   YOURDAV_DAV_URL=http://127.0.0.1/dav/ the Davis DAV endpoint
#   YOURDAV_NODE_MAJOR=26                Node.js major (matches upstream's image)
#   YOURDAV_FORCE=1                      update: rebuild even if already on the latest tag
#   REPO_RAW=...                         where update-yourdav fetches this file

set -Eeuo pipefail

REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/oraad/proxmox-scripts/main}"
YOURDAV_MODE="${YOURDAV_MODE:-install}"
YOURDAV_PORT="${YOURDAV_PORT:-3000}"
YOURDAV_HTTPS="${YOURDAV_HTTPS:-no}"
YOURDAV_TAG="${YOURDAV_TAG:-}"
YOURDAV_DAV_URL="${YOURDAV_DAV_URL:-http://127.0.0.1/dav/}"
YOURDAV_NODE_MAJOR="${YOURDAV_NODE_MAJOR:-26}"
YOURDAV_PAYLOAD_URL="${YOURDAV_PAYLOAD_URL:-${REPO_RAW}/tools/addon/lib/yourdav-payload.sh}"

APP_DIR="${YOURDAV_APP_DIR:-/opt/yourdav}"
NODE_DIR="${YOURDAV_NODE_DIR:-/opt/yourdav-node}"
ENV_FILE="${YOURDAV_ENV_FILE:-/etc/yourdav/yourdav.env}"
DATA_DIR="${YOURDAV_DATA_DIR:-/var/lib/yourdav}"
UNIT_FILE="${YOURDAV_UNIT_FILE:-/etc/systemd/system/yourdav.service}"
UPDATE_BIN="${YOURDAV_UPDATE_BIN:-/usr/local/bin/update-yourdav}"
SVC_USER="yourdav"
BUILD_PKGS=(python3 make g++)
MIN_FREE_MB=2500
MIN_MEM_MB=1800

STEP=0
STEPS=9
info() { printf '[yourdav] %s\n' "$*"; }
step() {
  STEP=$((STEP + 1))
  printf '\n[yourdav] [%d/%d] %s\n' "$STEP" "$STEPS" "$*"
}
# Never exit silently: say which line failed.
trap 'printf "[yourdav] ERROR: failed (exit %s) at line %s: %s\n" "$?" "$LINENO" "$BASH_COMMAND" >&2' ERR
warn() { printf '[yourdav] WARN: %s\n' "$*" >&2; }
die() {
  printf '[yourdav] ERROR: %s\n' "$*" >&2
  exit 1
}

valid_tag() { [[ "${1:-}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
valid_port() { [[ "${1:-}" =~ ^[0-9]+$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535)); }
valid_https() { [[ "${1:-}" == yes || "${1:-}" == no ]]; }

# Write the env file body for the given settings. Pure: no side effects, so
# the test suite can call it. Usage: render_env <https> <port> <secret> <tz> <tag> <dav_url>
render_env() {
  local https="$1" port="$2" secret="$3" tz="$4" tag="$5" dav_url="$6" node_env trust dav_host
  if [[ "$https" == yes ]]; then
    node_env=production
    trust=true
  else
    # NODE_ENV=production marks the session cookie Secure, which browsers drop
    # on plain HTTP at a non-localhost address (login then 401s on every call).
    node_env=development
    trust=false
  fi
  dav_host="${dav_url#*://}"
  dav_host="${dav_host%%[/:]*}"
  cat <<EOF
NODE_ENV=${node_env}
PORT=${port}
SESSION_SECRET=${secret}
DAV_SERVER_URL=${dav_url}
ALLOWED_DAV_HOSTS=${dav_host}
TRUST_PROXY=${trust}
CACHE_ENABLED=false
SQLITE_PATH=${DATA_DIR}/cache.db
DEFAULT_TIMEZONE=${tz}
APP_VERSION=${tag}
EOF
}

# Missing file or key is not an error (fresh install): never fail under pipefail.
env_get() { { sed -n "s/^$1=//p" "$ENV_FILE" 2>/dev/null | head -n1; } || true; }

require_davis() {
  [[ -f /etc/alpine-release ]] && die "Debian 13 only."
  [[ -f /opt/davis/version.txt ]] || die "No Davis installation found in this container (/opt/davis/version.txt missing)."
  command -v systemctl >/dev/null 2>&1 || die "systemd is required."
}

check_resources() {
  local free_mb mem_mb
  free_mb="$(df -Pm /opt | awk 'NR==2{print $4}')"
  if [[ "$free_mb" =~ ^[0-9]+$ ]] && ((free_mb < MIN_FREE_MB)); then
    die "Only ${free_mb} MB free; the build needs about ${MIN_FREE_MB} MB. Grow the disk first (pct resize <CTID> rootfs +2G)."
  fi
  mem_mb="$(awk '/^MemTotal:/{print int($2/1024)}' /proc/meminfo)"
  if [[ "$mem_mb" =~ ^[0-9]+$ ]] && ((mem_mb < MIN_MEM_MB)); then
    warn "Only ${mem_mb} MB RAM; the build may be killed. Raise it first (pct set <CTID> -memory 2048)."
  fi
}

resolve_tag() {
  local tag="${YOURDAV_TAG:-}"
  if [[ -z "$tag" ]]; then
    tag="$(curl -fsSL https://api.github.com/repos/FuzzyMistborn/YourDAV/releases/latest | jq -r '.tag_name')"
  fi
  valid_tag "$tag" || die "Could not determine a valid YourDAV release tag (got '${tag}')."
  printf '%s\n' "$tag"
}

install_packages() {
  local pkg
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq >/dev/null
  apt-get install -y -qq curl ca-certificates openssl jq xz-utils >/dev/null
  for pkg in "${BUILD_PKGS[@]}"; do
    dpkg -s "$pkg" >/dev/null 2>&1 || echo "$pkg" >>"$1"
  done
  apt-get install -y -qq "${BUILD_PKGS[@]}" >/dev/null
}

install_node() {
  local arch sums file sha version tmp
  case "$(uname -m)" in
    x86_64) arch=x64 ;;
    aarch64) arch=arm64 ;;
    *) die "Unsupported architecture $(uname -m)." ;;
  esac
  sums="$(curl -fsSL "https://nodejs.org/dist/latest-v${YOURDAV_NODE_MAJOR}.x/SHASUMS256.txt")"
  file="$(awk -v s="-linux-${arch}.tar.xz" 'index($2, s) && substr($2, length($2) - length(s) + 1) == s {print $2; exit}' <<<"$sums")"
  [[ -n "$file" ]] || die "No Node.js ${YOURDAV_NODE_MAJOR} build found for ${arch}."
  sha="$(awk -v f="$file" '$2 == f {print $1; exit}' <<<"$sums")"
  version="${file#node-}"
  version="${version%%-linux*}"
  if [[ -x "${NODE_DIR}/bin/node" && "$("${NODE_DIR}/bin/node" -v)" == "$version" ]]; then
    info "Node.js ${version} already installed."
    return 0
  fi
  info "Installing Node.js ${version}"
  tmp="$(mktemp -d)"
  curl -fsSL "https://nodejs.org/dist/latest-v${YOURDAV_NODE_MAJOR}.x/${file}" -o "${tmp}/${file}"
  (cd "$tmp" && printf '%s  %s\n' "$sha" "$file" | sha256sum -c --quiet -) || die "Node.js checksum mismatch."
  mkdir -p "${NODE_DIR}.new"
  tar -xJf "${tmp}/${file}" --strip-components=1 -C "${NODE_DIR}.new"
  rm -rf "$tmp" "${NODE_DIR}.old"
  [[ -d "$NODE_DIR" ]] && mv "$NODE_DIR" "${NODE_DIR}.old"
  mv "${NODE_DIR}.new" "$NODE_DIR"
  rm -rf "${NODE_DIR}.old"
}

ensure_user() {
  id "$SVC_USER" >/dev/null 2>&1 ||
    useradd --system --home-dir "$DATA_DIR" --shell /usr/sbin/nologin "$SVC_USER"
  install -d -m 0750 -o "$SVC_USER" -g "$SVC_USER" "$DATA_DIR"
}

# Upstream's initials() takes the first character of the first and last
# whitespace-separated words, so a flag/emoji prefix or suffix ("🇱🇧 Omar Raad")
# becomes the avatar text. Replace it with a version that skips words that have
# no letter or digit. Applied to the unbuilt source; if upstream changed the
# function we warn and leave it alone rather than fail the install.
patch_initials() {
  local file="$1/client/src/lib/labels.ts" node="${NODE_DIR}/bin/node"
  [[ -x "$node" ]] || node="$(command -v node || true)"
  [[ -f "$file" && -n "$node" ]] || {
    warn "Avatar patch skipped (labels.ts or node not found)."
    return 0
  }
  YOURDAV_LABELS="$file" "$node" -e '
const fs = require("fs")
const f = process.env.YOURDAV_LABELS
const src = fs.readFileSync(f, "utf8")
const old = `export function initials(name: string): string {
  const parts = name.trim().split(/\\s+/).filter(Boolean)
  if (parts.length === 0) return \x27?\x27
  const a = parts[0].charAt(0)
  const b = parts.length > 1 ? parts[parts.length - 1].charAt(0) : \x27\x27
  return (a + b).toLocaleUpperCase()
}`
const next = `export function initials(name: string): string {
  const words = name.trim().split(/\\s+/).filter(Boolean)
  // Words with no letter/digit (flags, emoji, symbols) are not initials.
  const real = words.filter((w) => /[\\p{L}\\p{N}]/u.test(w))
  const parts = real.length > 0 ? real : words
  if (parts.length === 0) return \x27?\x27
  const first = (w: string) => Array.from(w.replace(/^[^\\p{L}\\p{N}]+/u, \x27\x27) || w)[0]
  const a = first(parts[0])
  const b = parts.length > 1 ? first(parts[parts.length - 1]) : \x27\x27
  return (a + b).toLocaleUpperCase()
}`
if (!src.includes(old)) process.exit(3)
fs.writeFileSync(f, src.replace(old, next))
' || {
    warn "Avatar initials patch did not apply (upstream changed labels.ts); emoji in names may show in avatars."
    return 0
  }
  info "Applied the avatar initials patch."
}

# Build the release into ${APP_DIR}.new as the service user, then root-own it.
build_release() {
  local tag="$1" stage="${APP_DIR}.new" tarball
  rm -rf "$stage"
  mkdir -p "$stage"
  tarball="$(mktemp)"
  curl -fsSL "https://github.com/FuzzyMistborn/YourDAV/archive/refs/tags/${tag}.tar.gz" -o "$tarball"
  tar -xzf "$tarball" --strip-components=1 -C "$stage"
  rm -f "$tarball"
  patch_initials "$stage"
  chown -R "$SVC_USER:$SVC_USER" "$stage"
  info "Building ${tag} (this takes a few minutes)"
  runuser -u "$SVC_USER" -- env HOME="$DATA_DIR" PATH="${NODE_DIR}/bin:/usr/local/bin:/usr/bin:/bin" \
    NODE_OPTIONS=--max-old-space-size=1024 \
    bash -c "cd '$stage' && npm ci --no-audit --no-fund && npm run build && npm prune --omit=dev" ||
    {
      rm -rf "$stage"
      die "Build failed; the running install (if any) was left unchanged."
    }
  echo "${tag#v}" >"${stage}/version.txt"
  chown -R root:root "$stage"
}

write_unit() {
  cat >"$UNIT_FILE" <<EOF
[Unit]
Description=YourDAV (CalDAV/CardDAV web client)
After=network-online.target nginx.service
Wants=network-online.target

[Service]
Type=simple
User=${SVC_USER}
Group=${SVC_USER}
WorkingDirectory=${APP_DIR}
EnvironmentFile=${ENV_FILE}
ExecStart=${NODE_DIR}/bin/node server/dist/index.js
Restart=on-failure
RestartSec=3
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF
  chmod 644 "$UNIT_FILE"
  systemctl daemon-reload
}

# A commit-pinned REPO_RAW (used to dodge the raw CDN cache) must not be baked
# into update-yourdav, or updates would re-fetch that old payload forever.
update_repo_raw() {
  local repo="$1"
  if [[ "$repo" =~ ^(https://raw\.githubusercontent\.com/[^/]+/[^/]+)/[0-9a-f]{40}$ ]]; then
    printf '%s/main\n' "${BASH_REMATCH[1]}"
  else
    printf '%s\n' "$repo"
  fi
}

write_update_bin() {
  local repo_raw payload_url
  repo_raw="$(update_repo_raw "$REPO_RAW")"
  payload_url="${repo_raw}/tools/addon/lib/yourdav-payload.sh"
  [[ "$YOURDAV_PAYLOAD_URL" == "${REPO_RAW}/tools/addon/lib/yourdav-payload.sh" ]] || payload_url="$YOURDAV_PAYLOAD_URL"
  cat >"$UPDATE_BIN" <<EOF
#!/usr/bin/env bash
# Generated by the YourDAV addon. Re-fetches the payload and updates in place.
set -a
[ -f /etc/profile.d/90-http-proxy.sh ] && . /etc/profile.d/90-http-proxy.sh
set +a
export REPO_RAW="${repo_raw}"
export YOURDAV_MODE=update
bash -c "\$(curl -fsSL "${payload_url}")"
EOF
  chmod 755 "$UPDATE_BIN"
}

wait_healthy() {
  local port="$1" i
  for ((i = 0; i < 30; i++)); do
    curl -fsS --max-time 3 "http://127.0.0.1:${port}/api/session/config" >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

container_ip() {
  hostname -I 2>/dev/null | tr ' ' '\n' | grep -m1 -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || echo '<container-ip>'
}

swap_in() {
  local port="$1"
  systemctl stop yourdav 2>/dev/null || true
  rm -rf "${APP_DIR}.old"
  [[ -d "$APP_DIR" ]] && mv "$APP_DIR" "${APP_DIR}.old"
  mv "${APP_DIR}.new" "$APP_DIR"
  systemctl enable -q yourdav
  systemctl restart yourdav
  if wait_healthy "$port"; then
    rm -rf "${APP_DIR}.old"
    return 0
  fi
  warn "YourDAV did not become healthy; rolling back."
  systemctl stop yourdav 2>/dev/null || true
  rm -rf "$APP_DIR"
  if [[ -d "${APP_DIR}.old" ]]; then
    mv "${APP_DIR}.old" "$APP_DIR"
    systemctl start yourdav || true
  fi
  journalctl -u yourdav -n 20 --no-pager >&2 || true
  return 1
}

purge_build_tools() {
  local added="$1"
  [[ -s "$added" ]] || return 0
  # shellcheck disable=SC2046
  apt-get purge -y -qq $(cat "$added") >/dev/null 2>&1 || true
  apt-get autoremove -y -qq >/dev/null 2>&1 || true
}

do_install_or_update() {
  local mode="$1" tag port https tz secret added current davis_tz
  step "Checking Davis and resources"
  require_davis
  check_resources

  if [[ "$mode" == update ]]; then
    [[ -f "${APP_DIR}/version.txt" && -f "$ENV_FILE" ]] || die "YourDAV is not installed; run the addon first."
    port="$(env_get PORT)"
    [[ "$(env_get NODE_ENV)" == production ]] && https=yes || https=no
    tz="$(env_get DEFAULT_TIMEZONE)"
    secret="$(env_get SESSION_SECRET)"
    current="$(cat "${APP_DIR}/version.txt")"
  else
    valid_port "$YOURDAV_PORT" || die "Invalid YOURDAV_PORT '${YOURDAV_PORT}'."
    valid_https "$YOURDAV_HTTPS" || die "YOURDAV_HTTPS must be yes or no."
    port="$((10#$YOURDAV_PORT))"
    https="$YOURDAV_HTTPS"
    davis_tz="$({ sed -n 's/^APP_TIMEZONE=//p' /opt/davis/.env.local 2>/dev/null | head -n1; } || true)"
    tz="${davis_tz:-UTC}"
    secret="$(env_get SESSION_SECRET)"
    [[ -n "$secret" ]] || secret="$(openssl rand -hex 32)"
    current="$([[ -f "${APP_DIR}/version.txt" ]] && cat "${APP_DIR}/version.txt" || true)"
  fi

  step "Resolving the YourDAV release"
  tag="$(resolve_tag)"
  info "Release: ${tag}"
  if [[ "$mode" == update && "$current" == "${tag#v}" && "${YOURDAV_FORCE:-0}" != 1 ]]; then
    info "YourDAV is already up to date (${current})."
    return 0
  fi

  added="$(mktemp)"
  step "Installing system packages (build tools)"
  install_packages "$added"
  step "Installing Node.js ${YOURDAV_NODE_MAJOR}"
  install_node
  step "Creating the service user"
  ensure_user
  step "Downloading and building ${tag}"
  build_release "$tag"

  step "Writing configuration and service"
  install -d -m 0755 "$(dirname "$ENV_FILE")"
  render_env "$https" "$port" "$secret" "$tz" "$tag" "$YOURDAV_DAV_URL" >"${ENV_FILE}.tmp"
  chown "root:${SVC_USER}" "${ENV_FILE}.tmp"
  chmod 640 "${ENV_FILE}.tmp"
  mv "${ENV_FILE}.tmp" "$ENV_FILE"
  write_unit
  write_update_bin

  step "Starting YourDAV (health check, rolls back on failure)"
  if ! swap_in "$port"; then
    purge_build_tools "$added"
    rm -f "$added"
    die "Install failed; previous version restored if one existed."
  fi
  step "Cleaning up build tools"
  purge_build_tools "$added"
  rm -f "$added"

  if [[ "$mode" == install ]]; then
    {
      printf '\nYourDAV (web calendar and contacts client)\n'
      printf '  Web UI: http://%s:%s/\n' "$(container_ip)" "$port"
      printf '  Login: any Davis user (sign in with that user'\''s Davis username and password)\n'
      printf '  Config: %s\n  Update: update-yourdav\n' "$ENV_FILE"
    } >>/etc/davis/credentials.txt 2>/dev/null || true
  fi
  info "YourDAV ${tag#v} is running on port ${port}."
  info "Open: http://$(container_ip):${port}/"
  [[ "$https" == yes ]] || info "Plain-HTTP mode (NODE_ENV=development). For internet use, front it with TLS and re-run with YOURDAV_HTTPS=yes."
}

do_remove() {
  systemctl disable --now yourdav 2>/dev/null || true
  rm -f "$UNIT_FILE" "$UPDATE_BIN"
  systemctl daemon-reload
  rm -rf "$APP_DIR" "${APP_DIR}.new" "${APP_DIR}.old" "$NODE_DIR" "$(dirname "$ENV_FILE")" "$DATA_DIR"
  id "$SVC_USER" >/dev/null 2>&1 && userdel "$SVC_USER" 2>/dev/null || true
  info "YourDAV removed (Davis untouched)."
}

main() {
  [[ "${EUID:-$(id -u)}" -eq 0 ]] || die "Run as root."
  case "$YOURDAV_MODE" in
    install | update) do_install_or_update "$YOURDAV_MODE" ;;
    remove) do_remove ;;
    *) die "Unknown YOURDAV_MODE '${YOURDAV_MODE}'." ;;
  esac
}

if [[ "${YOURDAV_TEST:-0}" != 1 ]]; then
  main "$@"
fi
