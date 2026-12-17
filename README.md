# Proxmox Custom Scripts

Community-scripts-compatible Proxmox VE helper scripts for applications **not** found in the [main community-scripts collection](https://github.com/community-scripts/ProxmoxVE).

**Website:** https://oraad.github.io/proxmox-scripts/

Browse the catalog for install commands, resource defaults, and per-script notes.

## What is this?

One-command LXC installations for self-hosted applications missing from community-scripts. Paste a command into your Proxmox shell, answer a few prompts, and the container is ready.

Current scripts:

- [Music Assistant](https://oraad.github.io/proxmox-scripts/scripts) — Docker server with host networking
- [ProxCenter](https://oraad.github.io/proxmox-scripts/scripts) — multi-cluster Proxmox VE / PBS management UI
- [HA MCP](https://oraad.github.io/proxmox-scripts/scripts) — ha-mcp HTTP endpoint for MCP clients
- [agentgateway](https://oraad.github.io/proxmox-scripts/scripts) — MCP federation proxy in front of multiple mcp (or other Streamable HTTP) backends
- [NetAlertX](https://oraad.github.io/proxmox-scripts/scripts) — network visibility via Docker with host networking (privileged LXC)
- [Coder Code Server](https://oraad.github.io/proxmox-scripts/scripts) — VS Code in the browser, native Debian package in an LXC
- [OpenChamber](https://oraad.github.io/proxmox-scripts/scripts) — web/PWA UI for the OpenCode AI agent, native Node.js install in an LXC
- [Pangolin Site](https://oraad.github.io/proxmox-scripts/scripts) — dedicated LXC for the Pangolin tunnel agent (CLI site mode, the Newt replacement)
- [Pangolin Addon](https://oraad.github.io/proxmox-scripts/scripts) — install the Pangolin CLI (Site tunnel and/or Machine client) on the Proxmox host and/or existing LXCs; one run may install multiple targets and multiple site connectors per target
- [Davis](https://oraad.github.io/proxmox-scripts/scripts) — self-hosted CalDAV/CardDAV server (sabre/dav), native PHP + nginx + SQLite in an LXC
- [YourDAV Addon](https://oraad.github.io/proxmox-scripts/scripts) — optional web calendar and contacts client installed natively next to Davis in an existing Davis LXC (run on the Proxmox host)
- [PVE LXC Apps Updater](https://oraad.github.io/proxmox-scripts/scripts) — batch-update community-scripts and custom LXCs

## Getting started

1. Go to **[oraad.github.io/proxmox-scripts](https://oraad.github.io/proxmox-scripts/)**
2. Open the script you want and copy the one-line install command
3. Run it on your **Proxmox host** (not inside a VM or container)
4. Choose **Default** or **Advanced** in the wizard and follow the prompts

### Quick example (Music Assistant)

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/oraad/proxmox-scripts/main/ct/musicassistant.sh)"
```

Alpine LXC:

```bash
var_os=alpine var_version=3.24 bash -c "$(curl -fsSL https://raw.githubusercontent.com/oraad/proxmox-scripts/main/ct/musicassistant.sh)"
```

Per-script install details, ports, warnings, and troubleshooting live on each script page in the catalog (`json/<slug>.json` powers the site).

## How scripts work

**Default mode** — Sensible resource defaults with minimal prompts.

**Advanced mode** — Full control over container settings before install, then an optional prompt to add extra LXC NICs (net1–net9). Default and unattended installs keep the single net0 adapter.

After installation, each container includes an **`update`** command (also via `pct exec <CTID> -- update` from the host) to pull the latest application version.

### Batch update (community-scripts + custom)

On the Proxmox host, update all tagged helper-script LXCs in one pass — including apps from this repo (musicassistant, proxcenter, ha-mcp, pangolin-site) and from community-scripts. The tool reads each container’s `/usr/bin/update` URL and loads `ct/<service>.sh` from the matching repository.

Interactive:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/oraad/proxmox-scripts/main/tools/pve/update-apps.sh)"
```

Unattended (all running containers):

```bash
var_backup=no var_container=all_running var_unattended=yes var_skip_confirm=yes \
  bash -c "$(curl -fsSL https://raw.githubusercontent.com/oraad/proxmox-scripts/main/tools/pve/update-apps.sh)"
```

## Repository layout

```text
ct/                 Host-side LXC creation scripts
install/            In-container install scripts
defaults/           App-specific wizard defaults
json/               Script metadata for the website (per-script docs)
misc/build.func     Loads the community-scripts core engine (community-scripts/core)
                    and points ct/ + install/ resolution at this repo
tools/pve/          Host-side Proxmox tools (update-apps)
tools/addon/        Add-ons for the Proxmox host or existing LXCs
frontend/           GitHub Pages catalog (Next.js static export)
```

## Adding a new script

1. Add `ct/<app>.sh` and `install/<app>-install.sh`
2. Add `json/<app>.json` metadata — description, notes, links (see `json/musicassistant.json`)
3. Optionally add `defaults/<app>.vars` and `ct/headers/<app>`
4. Push to `main` — GitHub Actions rebuilds the site automatically

## Configuration

Repo URLs are set for `oraad/proxmox-scripts` in `misc/build.func`, `ct/*.sh`, `install/*-install.sh`, `tools/pve/update-apps.sh`, and `frontend/src/config/site-config.ts`.

## GitHub Pages

Enable **Settings → Pages → Build and deployment → GitHub Actions** after pushing to GitHub.

## License

MIT — see [LICENSE](LICENSE).
