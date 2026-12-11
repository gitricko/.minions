# .minions

> **Portable, oh-my-zsh-style bootstrap for a complete AI coding stack in `~/.minions`.**

<p align="center">
    <picture>
        <img height="300" alt="hermes-webtop-title-logo" src="./docs/ai-minions.jpg" />
    </picture>
</p>

<p align="center">

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](./LICENSE)
[![Shell](https://img.shields.io/badge/shell-bash-1f425f.svg)](./install.sh)
[![Platform](https://img.shields.io/badge/platform-linux_(x86__64%2Farm64)-brightgreen.svg)](#requirements)
[![Hermes Agent](https://img.shields.io/badge/Hermes%20Agent-0.23.6-purple?logo=github)](https://github.com/NousResearch/hermes-agent)
[![PI Agent](https://img.shields.io/badge/PI%20Agent-1.10.0-brown?logo=github)](https://pi.dev)
[![Claude Code](https://img.shields.io/badge/Claude%20Code-2.1.341-orange?logo=claude)](https://www.npmjs.com/package/@anthropic-ai/claude-code)
[![OmniRoute](https://img.shields.io/badge/OmniRoute-3.8.55-orange?logo=npm)](https://www.npmjs.com/package/omniroute)
[![9Router](https://img.shields.io/badge/9Router-0.6.1-green?logo=npm)](https://www.npmjs.com/package/9router)
[![Ollama](https://img.shields.io/badge/Ollama-0.40.22-yellow?logo=ollama)](https://github.com/ollama/ollama)
[![Mnemon](https://img.shields.io/badge/Mnemon-0.2.15-pink?logo=github)](https://github.com/mnemon-dev/mnemon)
[![Node.js](https://img.shields.io/badge/Node.js-26.15.0-brightgreen?logo=node.js)](https://nodejs.org)
[![uv](https://img.shields.io/badge/uv-0.13.14-blue?logo=astral)](https://github.com/astral-sh/uv)
[![herdr](https://img.shields.io/badge/herdr-0.9.5-red?logo=github)](https://github.com/herdrdev/herdr)
[![hc](https://img.shields.io/badge/hc-0.1.23-teal?logo=github)](https://github.com/herdrdev/herdr-core)

<a href="https://github.com/gitricko/.minions/actions/workflows/ci.yml">
    <img src="https://github.com/gitricko/.minions/actions/workflows/ci.yml/badge.svg" alt="Latest CI Status">
</a>

</p>

`.minions` installs and configures a complete local AI coding stack in one command. Add it to your Codespace's `.devcontainer` setup or run it from `devcontainer.json` lifecycle events to give any GitHub project its own ready-to-use coding agent.

---

## Why `.minions`?

| You want... | `.minions` gives you... |
|---|---|
| Fast setup, no yak-shaving | One installer (`install.sh`) + one runtime entrypoint (`boot.sh`) |
| Free-model routing with OpenAI-compatible APIs | **OmniRoute** (`:20128/v1`) + **9Router** (`:7352/v1`) |
| Agent tooling ready out of the box | **Pi Agent** + **Hermes CLI** preconfigured |
| Durable context across sessions | **Mnemon** installed and seeded |
| Safe, reproducible behavior | Version pins, health checks, PID-based process control |

---

## What gets installed

- **OmniRoute** (persistent proxy)
- **9Router** (persistent proxy)
- **Pi Agent** (CLI)
- **Claude Code** (CLI)
- **Hermes** (CLI)
- **Mnemon** (memory layer)
- **Skills/Wikis** (Useful skills and llm-wiki)
- **Tailscale** (default, userspace -- `ts` wrapper; opt-out with `--no-tailscale`)
- **herdr** (herdr CLI 0.9.5 -- terminal agent runtime; opt-out with `--no-herdr`)
- **hc** (herd-core 0.1.23 -- herdr's core engine, installed as `hc`; opt-out with `--no-hc`)

---

## Quick Start

### Install

```bash
# published installer
curl -fsSL https://github.com/gitricko/.minions/raw/refs/heads/main/install.sh | bash

# or from this repo
./install.sh
```

### Boot

```bash
~/.minions/boot.sh
```

### Verify

```bash
~/.minions/status.sh
```

### Stop

```bash
~/.minions/stop.sh
```

---

## DevContainer setup

file: `.devcontainer/devcontainer.json`
```
{
  "name": "<project-name>",
  "customizations": {
    "vscode": {
      "extensions": [
        "joverina.rina-hermes-acp",
        "anthropic.claude-code"
      ]
    }
  },
  "postCreateCommand": "curl -fsSL https://github.com/gitricko/.minions/raw/refs/heads/main/install.sh | bash",
  "postStartCommand":  "bash $HOME/.minions/boot.sh >> /tmp/.minions.log 2>&1"
}
```
---

## Branch install (PR/dev testing)

```bash
export INSTALL_URL="https://github.com/gitricko/.minions/raw/refs/heads/<branch>/install.sh"
bash -c "$(curl -fsSL "$INSTALL_URL")"
```

Use `bash -c "$(curl ...)"` so environment variables like `HOME` and `INSTALL_URL` are preserved correctly during bootstrap.

---

## Configuration

`.minions` is configurable through environment variables:

```bash
OMNIROUTE_PORT=20128
NINEROUTER_PORT=7352
```

Example custom ports:

```bash
export OMNIROUTE_PORT=20129
export NINEROUTER_PORT=7353
./install.sh
~/.minions/boot.sh
```

---

## Common commands

```bash
~/.minions/boot.sh --doctor   # attempt repair
~/.minions/status.sh          # health + readiness checks
~/.minions/stop.sh            # stop running services
enable-fm                     # first run: clone firstmate-codespace into ~/.firstmate; later runs: cd there (alias: fm)
```

---

## Tailscale

Installed by default. `boot.sh` auto-detects the best mode:

- **Kernel mode** (when `sudo -n true` and `/dev/net/tun` present -- Codespaces, VMs, bare metal): `tailscaled` runs via `sudo` with a real `tailscale0` interface and `100.64.0.0/10` route. Full mesh -- `ping 100.x`, `curl 100.x`, `ssh 100.x`, and provider `100.x` targets work directly. `ts` wrapper auto-uses `sudo` when the socket is root-owned.
- **Userspace fallback** (no sudo/TUN -- locked-down containers, macOS): `tailscaled --tun=userspace-networking --socks5-server=localhost:1055 --outbound-http-proxy-listen=localhost:1056`. No kernel interface; gVisor netstack only. `ts status`/`ts ping` (daemon RPC) work, but kernel `ping 100.x`/`curl 100.x` need the proxy.

Without `up`, either mode is local-only: a socket at `~/.minions/var/run/tailscaled.sock` and no tailnet membership. Mode is re-detected every `boot.sh` run; `TAILSCALE_MODE` in `~/.minions/etc/knowledge.env` is visibility-only (re-detected, not binding).

Use the `ts` wrapper (on `PATH` via `~/.minions/bin`) -- it auto-wires `--socket=$MINIONS_HOME/var/run/tailscaled.sock`. Bare `tailscale --socket=~` does not expand (`~` after `=` is literal) and `TAILSCALE_SOCKET` env is ignored by `v1.104.1`, so always use `ts` or an absolute `--socket` path with `$HOME`/`$MINIONS_HOME`.

```bash
ts status                                  # Logged out. == daemon reachable
ts up                                      # interactive: prints URL to open in browser (hangs waiting)
ts up --authkey=tskey-auth-XXXX            # headless (create at https://login.tailscale.com/admin/settings/keys)
ts status                                  # tailnet + 100.x shown after login
ts ip -4
ts down            # disconnect from tailnet (keeps identity)
ts logout           # clear node identity (full reset)
```

Userspace proxy usage (only in fallback):

```bash
source ~/.minions/etc/tailscale.env   # sets ALL_PROXY=socks5://localhost:1055 + HTTP_PROXY=http://localhost:1056
# or per-command:
curl --proxy socks5h://localhost:1055 http://100.x:3000/
ALL_PROXY=socks5://localhost:1055 curl http://100.x:3000/
```

If `ts ping 100.x` works but `ping 100.x`/`curl 100.x` fails, you are in userspace. Fix: ensure `sudo -n true` works and `/dev/net/tun` exists, then re-run `boot.sh` (it will switch to kernel on next boot).

Notes:

- Run `~/.minions/boot.sh` after `install.sh` to start the daemon (idempotent; second boot prints "already running").
- Login state persists in `~/.minions/var/tailscale` (survives `stop.sh`/`boot.sh`).
- To skip Tailscale: `./install.sh --no-tailscale` (re-running bare `./install.sh` after `--no-tailscale` stays off; `--tailscale` is an explicit alias for the default).
- macOS: managed tarball is Linux-only; use `brew install tailscale/tailscale` on macOS.
- Security: userspace daemon without `up` has no inbound, no tailnet exposure -- only the local socket and outbound HTTPS on `up`. Kernel daemon runs as root via `sudo -n` with no password prompt.

---

## Repository layout

```text
.minions/
├── install.sh
├── boot.sh
├── stop.sh
├── status.sh
├── lib/        # install/bootstrap/runtime helpers
├── etc/        # pinned versions + config templates
├── tests/      # shell tests + DTS integration
├── scripts/    # developer utilities
├── skills/     # agent skill content
├── wiki/       # project knowledge content
└── docs/       # implementation history and deep dives
```

---

## Docs worth reading

- [`docs/scout-report-minions-v1.md`](docs/scout-report-minions-v1.md) -- full implementation narrative and decisions
- [`docs/IMPLEMENTATION-STATUS.md`](docs/IMPLEMENTATION-STATUS.md) -- latest status and verification notes
- [`docs/requirements-research.md`](docs/requirements-research.md) -- requirements and early research context

---

## Development & testing

```bash
./tests/test_install.sh
./tests/test_boot.sh
./tests/test_cli_integration.sh
bash tests/test_dts.sh
```

DTS (`tests/test_dts.sh`) is the clean end-to-end path: install → boot → health → chat → stop in a fresh Docker container.

---

## Requirements

- Linux (`x86_64` or `arm64`)
- `bash`
- `curl` or `wget`

The installer handles Node/uv and component installation automatically.

---

## License

MIT
