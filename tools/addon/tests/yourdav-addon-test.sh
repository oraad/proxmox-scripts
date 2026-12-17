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

# Avatar initials patch: applies to upstream's exact function, behaves, and is
# a no-op (warning, exit 0) when upstream's text changed.
if command -v node >/dev/null 2>&1; then
  # shellcheck disable=SC2034 # read by patch_initials
  NODE_DIR=/nonexistent
  ptmp="$(mktemp -d)"
  mkdir -p "$ptmp/client/src/lib"
  cat >"$ptmp/client/src/lib/labels.ts" <<'TS'
export function initials(name: string): string {
  const parts = name.trim().split(/\s+/).filter(Boolean)
  if (parts.length === 0) return '?'
  const a = parts[0].charAt(0)
  const b = parts.length > 1 ? parts[parts.length - 1].charAt(0) : ''
  return (a + b).toLocaleUpperCase()
}

/** Stable hue from a string, so a contact keeps its avatar colour. */
export function hueFor(s: string): number { return 0 }
TS
  patch_initials "$ptmp" >/dev/null 2>&1 || fail "patch_initials should succeed"
  grep -q 'hueFor' "$ptmp/client/src/lib/labels.ts" || fail "patch must keep the rest of the file"
  # Strip TS annotations so node can run it.
  sed -e 's/export //' -e 's/(name: string): string/(name)/' -e 's/(s: string): number/(s)/' -e 's/(w: string)/(w)/' \
    "$ptmp/client/src/lib/labels.ts" >"$ptmp/labels.mjs"
  printf '\nexport { initials }\n' >>"$ptmp/labels.mjs"
  got="$(node --input-type=module -e "
import { initials } from '$ptmp/labels.mjs'
const c = ['🇱🇧 Omar Raad', 'Omar Raad 🇱🇧', 'Omar 🇱🇧 Raad', 'Omar', 'Émile Zola', '  ']
console.log(c.map(initials).join(','))")"
  [[ "$got" == "OR,OR,OR,O,ÉZ,?" ]] || fail "initials results: $got"
  printf 'export function initials(x: string) { return x }\n' >"$ptmp/client/src/lib/labels.ts"
  patch_initials "$ptmp" >/dev/null 2>&1 || fail "patch_initials must not fail on changed upstream"
  grep -qF 'return x' "$ptmp/client/src/lib/labels.ts" || fail "changed upstream file must be left alone"
  rm -rf "$ptmp"
fi

# A commit-pinned REPO_RAW must not be baked into update-yourdav.
sha=0123456789abcdef0123456789abcdef01234567
[[ "$(update_repo_raw "https://raw.githubusercontent.com/o/r/$sha")" == "https://raw.githubusercontent.com/o/r/main" ]] || fail "sha-pinned REPO_RAW should map to main"
[[ "$(update_repo_raw "https://raw.githubusercontent.com/o/r/main")" == "https://raw.githubusercontent.com/o/r/main" ]] || fail "main REPO_RAW unchanged"
[[ "$(update_repo_raw "https://raw.githubusercontent.com/o/r/feat/x")" == "https://raw.githubusercontent.com/o/r/feat/x" ]] || fail "branch REPO_RAW unchanged"

bash -n "$ROOT/add-yourdav.sh" || fail "entry script syntax"
bash -n "$ROOT/lib/yourdav-payload.sh" || fail "payload syntax"

echo "yourdav addon tests passed"
