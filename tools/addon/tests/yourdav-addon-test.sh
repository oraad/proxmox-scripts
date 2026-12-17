#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export YOURDAV_TEST=1
# shellcheck source=../lib/yourdav-payload.sh
source "$ROOT/lib/yourdav-payload.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
assert_contains() { grep -qxF -- "$2" <<<"$1" || fail "expected line [$2] in:"$'\n'"$1"; }
assert_lacks() { ! grep -qxF -- "$2" <<<"$1" || fail "unexpected line [$2] in:"$'\n'"$1"; }

# Tag, port and https validation.
valid_tag v0.11.0 || fail "v0.11.0 should be a valid tag"
for t in "" 0.11.0 v0.11 v0.11.0-rc1 'v1.2.3;rm'; do
  ! valid_tag "$t" || fail "tag [$t] should be rejected"
done
valid_port 3000 || fail "3000 should be a valid port"
for p in "" 0 65536 abc 30x00; do
  ! valid_port "$p" || fail "port [$p] should be rejected"
done
valid_https yes && valid_https no || fail "yes/no should be valid"
! valid_https true || fail "https=true should be rejected"

# Plain-HTTP mode must not set a Secure cookie (NODE_ENV=production does).
out="$(render_env no 3000 abc123 Asia/Beirut v0.11.0 http://127.0.0.1/dav/)"
assert_contains "$out" "NODE_ENV=development"
assert_contains "$out" "TRUST_PROXY=false"
assert_contains "$out" "PORT=3000"
assert_contains "$out" "SESSION_SECRET=abc123"
assert_contains "$out" "DAV_SERVER_URL=http://127.0.0.1/dav/"
assert_contains "$out" "ALLOWED_DAV_HOSTS=127.0.0.1"
assert_contains "$out" "DEFAULT_TIMEZONE=Asia/Beirut"
assert_contains "$out" "APP_VERSION=v0.11.0"

# Behind a TLS proxy: Secure cookie and trusted proxy headers.
out="$(render_env yes 8081 s UTC v0.11.0 http://127.0.0.1/dav/)"
assert_contains "$out" "NODE_ENV=production"
assert_contains "$out" "TRUST_PROXY=true"
assert_lacks "$out" "NODE_ENV=development"

# Allowed host is the bare hostname of a URL with a port or path.
out="$(render_env no 3000 s UTC v0.11.0 https://dav.example.com:8443/dav)"
assert_contains "$out" "ALLOWED_DAV_HOSTS=dav.example.com"

# Regression: a fresh install has no env file; env_get must return empty and
# exit 0, otherwise pipefail + set -e silently kills the payload.
ENV_FILE="$(mktemp -u)"
v="$(env_get SESSION_SECRET)" || fail "env_get must not fail when the env file is missing"
[[ -z "$v" ]] || fail "env_get should be empty for a missing file"
printf 'PORT=3000\n' >"$ENV_FILE"
v="$(env_get PORT)"; [[ "$v" == 3000 ]] || fail "env_get PORT"
v="$(env_get NOPE)" || fail "env_get must not fail for a missing key"
rm -f "$ENV_FILE"

bash -n "$ROOT/add-yourdav.sh" || fail "entry script syntax"
bash -n "$ROOT/lib/yourdav-payload.sh" || fail "payload syntax"

echo "yourdav addon tests passed"
