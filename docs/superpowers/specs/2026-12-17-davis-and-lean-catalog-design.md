# Davis script and leaner catalog notes

## Intent
Add Davis (CalDAV/CardDAV server, tchapi/davis) as a native-PHP LXC script, and make the catalog pages less verbose, like the upstream community-scripts site.

## Goals
- `ct/davis.sh`, `install/davis-install.sh`, `json/davis.json`, `defaults/davis.vars`, README entry.
- Catalog `notes` in every `json/*.json` reduced to what a user needs: remove unnecessary, redundant and minor warnings (deleted, not relocated).
- Frontend shows less by default.

## Non-goals
- No Docker variant, no Alpine variant of Davis.
- No change to install behaviour of existing scripts.

## Approaches
1. Native PHP-FPM + nginx, SQLite default, optional MariaDB/Postgres. **Chosen** (user pick; matches community-scripts, simple `update`).
2. Docker standalone image. Rejected: needs nesting/keyctl, heavier updates.
For verbosity: trim JSON and frontend both (user pick). Trimming only the frontend rejected: long text would remain.

## Design
Davis
- Debian 13, 1 CPU / 1 GB RAM / 4 GB disk, port 80.
- Latest GitHub release into `/opt/davis`, config in `.env.local`, generated admin password saved to `/etc/davis/credentials.txt` (0600); `var_admin_user`/`var_admin_password` for unattended.
- `update`: fetch release, composer install, migrate, clear cache; keep `.env.local` and DB.
- Notes (max 3): DAV URL `/dav/` plus `.well-known` redirects, credentials file, put behind HTTPS.

Catalog
- JSON: max ~3 one-sentence notes per script. Keep security/data-loss warnings and anything needed to get a working install. Delete notes that repeat the description, the Web UI URL, the generic `update` instructions, Alpine template recipes, and other minor caveats.
- Frontend (`script-detail.tsx`): show first 2 notes, rest behind "More notes"; clamp long description with expand; drop minor chrome.

## Left to builder
Exact Davis PHP extension list, nginx vhost, release asset naming, which existing notes count as minor (apply the rule above).
