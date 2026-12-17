# Davis script and leaner catalog Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a native-PHP Davis (CalDAV/CardDAV) LXC script and cut catalog notes and frontend chrome down to what a user needs.

**Architecture:** Davis follows the `inventree`/`code-server` pattern (`ct/` host script sourcing `misc/build.func`, `install/` in-container script, `json/` catalog entry, `defaults/` vars). Verbosity is cut at the data (JSON notes deleted) and at render (`script-detail.tsx`).

**Tech Stack:** bash, Debian 13 (PHP 8.4, php-fpm, nginx, composer), SQLite, Next.js 16 / React 19 / Tailwind.

**Spec:** `docs/superpowers/specs/2026-12-17-davis-and-lean-catalog-design.md`

## Global Constraints

- Debian 13 only; 1 CPU / 1024 MB RAM / 4 GB disk; port 80; unprivileged LXC.
- Davis has no release assets: install from the GitHub release tag source tarball (`https://github.com/tchapi/davis/archive/refs/tags/<tag>.tar.gz`), then `composer install --no-dev --optimize-autoloader`. Latest tag from `https://api.github.com/repos/tchapi/davis/releases/latest` (currently v5.6.4).
- Required PHP: >=8.2 with ctype, gd, iconv, zip, intl, xml, mbstring, curl, pdo_sqlite.
- Config via `/opt/davis/.env.local`: `APP_ENV=prod`, `APP_SECRET` generated, `DATABASE_DRIVER=sqlite`, `DATABASE_URL=sqlite:///%kernel.project_dir%/var/data.db`, `ADMIN_LOGIN`, `ADMIN_PASSWORD`. Never change `AUTH_REALM`.
- Credentials file `/etc/davis/credentials.txt`, mode 0600. Unattended vars: `var_admin_user` (default `admin`), `var_admin_password` (generated if unset).
- Catalog `json/davis.json`: category 7 (Business & Productivity), at most 3 notes, one sentence each.
- Notes rule: keep only security/data-loss warnings and what is needed to get a working install; delete notes repeating the description, the web UI URL, generic `update` instructions, Alpine template recipes, minor caveats.
- Commit style: conventional commits, scope `davis` / `catalog`.

## Review Focus

- Re-running `update` must keep `.env.local` and `var/data.db` (data loss otherwise).
- Unattended install with no `var_admin_password` must still produce a working login and a saved credentials file.
- `/.well-known/caldav` and `/.well-known/carddav` must redirect to `/dav/` (iOS/macOS discovery).
- `var_admin_user` with unsafe characters must fall back to `admin`.
- Deleted notes must not drop a security warning (HTTPS/credentials).

---

### Task 1: Davis install and host scripts

**Files:**
- Create: `install/davis-install.sh`, `ct/davis.sh`, `defaults/davis.vars`
- Reference patterns: `install/inventree-install.sh`, `ct/inventree.sh`, `defaults/proxcenter.vars`

**Interfaces:**
- Produces: `/opt/davis` app, `/etc/davis/credentials.txt`, `/opt/davis/.env.local`, `/opt/davis/version.txt` (tag without `v`), services `php8.4-fpm` and `nginx`, `update` command via `ct/davis.sh` `update_script`.

- [ ] **Step 1:** `install/davis-install.sh`: install nginx, php-fpm and the extensions above, composer, curl, jq, whiptail (update menu), following `code-server-install.sh` header and `$STD` conventions.
- [ ] **Step 2:** Download the latest tag tarball into `/opt/davis`, write `/opt/davis/version.txt`, run `composer install --no-dev --optimize-autoloader` with `APP_ENV=prod`.
- [ ] **Step 3:** Write `.env.local` (values in Global Constraints). Admin user validated against `^[a-z_][a-z0-9_-]*$`, else `admin`. Save credentials file (0600). `chown -R www-data:www-data /opt/davis/var`.
- [ ] **Step 4:** Run `php bin/console doctrine:migrations:migrate --no-interaction` and `cache:clear` as www-data.
- [ ] **Step 5:** nginx vhost `/etc/nginx/sites-available/davis` on port 80, root `/opt/davis/public`, Symfony `try_files` front controller to php-fpm socket, plus `location = /.well-known/caldav` and `/.well-known/carddav` returning `301 /dav/`. Enable it, remove the default site, `nginx -t`, enable and restart services.
- [ ] **Step 6:** `ct/davis.sh` mirroring `ct/inventree.sh`: `APP="Davis"`, `NSAPP="davis"`, `var_tags="${var_tags:-calendar;contacts;caldav;carddav;native}"`, cpu 1 / ram 1024 / disk 4, debian 13, `prompt_admin_details` (admin user only; password generated), `davis_show_url` printing `http://<ip>/` and `http://<ip>/dav/`. `update_script`: menu Update / Remove unused packages / Restart; Update compares `version.txt` to latest tag, backs up `.env.local` and `var/data.db` to a temp dir, replaces the tree, restores both, composer install, migrate, cache clear, restart php-fpm, write new version.
- [ ] **Step 7:** `defaults/davis.vars` with cpu/ram/disk/os/version/hostname/tags in the format of `defaults/proxcenter.vars`.
- [ ] **Step 8:** Verify: `bash -n ct/davis.sh install/davis-install.sh` (no output) and `shellcheck ct/davis.sh install/davis-install.sh` (only findings already present in sibling scripts).
- [ ] **Step 9:** Commit `feat(davis): add native PHP Davis CalDAV/CardDAV script`.

### Task 2: Davis catalog entry and README

**Files:**
- Create: `json/davis.json`
- Modify: `README.md` (add a "Davis" bullet in the Current scripts list)

**Interfaces:**
- Consumes: Task 1 script names and paths.

- [ ] **Step 1:** `json/davis.json` in the `inventree.json` shape: slug `davis`, categories `[7]`, `date_created` `2026-12-17`, `interface_port` 80, `config_path` `/opt/davis/.env.local`, website/documentation `https://github.com/tchapi/davis`, `default_credentials` username `admin`, password null, one install method (debian 13, 1/1024/4).
- [ ] **Step 2:** Notes (3): warning "Admin password is generated at install and saved to /etc/davis/credentials.txt."; warning "HTTP only; put it behind an HTTPS reverse proxy."; info "CalDAV/CardDAV base URL is http://<ip>/dav/; /.well-known redirects are preconfigured."
- [ ] **Step 3:** README bullet; verify `jq . json/davis.json` succeeds.
- [ ] **Step 4:** Commit `feat(davis): add catalog entry and README line`.

### Task 3: Trim JSON notes

**Files:**
- Modify: `json/*.json` except `metadata.json` (13 files with notes)

- [ ] **Step 1:** For each file, rewrite `notes` per the notes rule: at most 3 notes, one sentence, warnings first. Delete (do not move) redundant and minor ones.
- [ ] **Step 2:** Verify: `for f in json/*.json; do jq -e '.notes|length<=3' $f >/dev/null || echo $f; done` prints nothing; `jq . json/*.json >/dev/null` succeeds. Confirm by eye that every file that had an auth/exposure warning still has one.
- [ ] **Step 3:** Commit `docs(catalog): drop redundant and minor script notes`.

### Task 4: Lean frontend detail page

**Files:**
- Modify: `frontend/src/components/scripts/script-detail.tsx` (note slicing at `sortedNotes.slice(0, 4)`, description paragraph, "Details" config block, Updateable chrome)

- [ ] **Step 1:** Change visible notes to the first 2 (`slice(0, 2)`), remainder behind the existing "More notes" details.
- [ ] **Step 2:** Clamp the description to 3 lines (`line-clamp-3`) with a small "Show more" toggle shown only when long; local state in the component.
- [ ] **Step 3:** Fold the config path into the resource line (`Config <path>` item hidden on small screens is not needed): remove the separate "Details" block and the standalone "Updateable" label (the badge row keeps its type badges).
- [ ] **Step 4:** Verify: `cd frontend && npm run lint && npm run build` both succeed; open the built `/scripts?id=davis` and one other script in a browser or via `npm run dev` and confirm 2 notes show.
- [ ] **Step 5:** Commit `feat(catalog): show fewer notes and a clamped description`.

---

## Self-Review

- Spec coverage: Davis files, DB default, admin credentials, update, notes, JSON trim and frontend trim each map to a task. README is in Task 2.
- Alpine/Docker variants are explicit non-goals.
- Not verified here: running Davis on a real Proxmox host. The install script can only be syntax-checked and linted in this sandbox; a real LXC test is the user's step.
