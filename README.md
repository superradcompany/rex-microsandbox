# rex-microsandbox

Open [Rex](https://www.superlogical.com/rex) terminal sessions directly inside [Microsandbox](https://microsandbox.dev) microVMs — **local** or on **Microsandbox Cloud** (`msb.run`).

- **Fast local microVMs:** sub-second boot on Apple Silicon, Linux KVM, or Windows WHP.
- **Local & Cloud parity:** switch between local microVMs and Microsandbox Cloud from the same command palette.
- **No `sshd` or `systemd` needed:** works with any OCI image (`ubuntu`, `python`, `node`, `alpine`, custom registries, or local `macos:*` VM bundles).
- **Host-boundary secrets:** uses Microsandbox's native `--secret ENV@HOST` so real API keys never enter the VM.
- **Auto sleep & wake:** uses native `--idle-timeout`; sleeping VMs keep their disk and wake on demand.

## Requirements

- [Rex](https://www.superlogical.com/rex) (macOS app or CLI)
- [Microsandbox (`msb`)](https://microsandbox.dev): `curl -fsSL https://install.microsandbox.dev | sh`
- `jq`, `ssh`, `ssh-keygen`, `tar`, `gzip`, `base64` (built into macOS and most Linux distros)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/superradcompany/rex-microsandbox/main/install.sh | sh
```

Or from a local clone:

```sh
git clone https://github.com/superradcompany/rex-microsandbox
sh rex-microsandbox/install.sh
```

No `sudo`. Installs `rex-msb` into `~/.local/bin`, adds `require("rex_microsandbox").setup()` to your Rex `init.lua`, adds an `Include` line to `~/.ssh/config`, and runs `rex-msb doctor`.

To uninstall cleanly (restores your `init.lua` and `~/.ssh/config` byte-for-byte; keeps existing sandboxes):

```sh
sh ~/.local/share/rex-microsandbox/install.sh --uninstall
```

## Use in Rex

Press **Shift+Cmd+P** in Rex and type `microsandbox` (or `msb`):

| Action | What it does |
|---|---|
| **Microsandbox: New Session** | Pick an image (and local/cloud when `backend = "ask"`), boot a microVM, and open its Rex session |
| **Microsandbox: Sessions…** | Open, attach a tab here, sleep (`msb stop`), wake (`msb start`), or delete sandboxes |
| **Microsandbox: Quick Shell Tab** | Open a sandbox shell tab inside your current Rex session |

Or from any terminal:

```sh
rex-msb new devbox --image ubuntu --cpus 2 --memory 2G
rex-msb new cloud-dev --backend cloud --image python
rex-msb list
rex-msb sleep devbox
rex-msb wake devbox
rex-msb attach devbox
rex-msb delete devbox --yes
rex-msb doctor
```

## Configure

Pass options in `~/.config/rex/init.lua`:

```lua
require("rex_microsandbox").setup{
  backend = "local",      -- "local", "cloud", or "ask"
  image = nil,            -- nil prompts with presets; set e.g. "ubuntu" to skip picker
  cpus = 2,
  memory = "2G",
  idle_minutes = 15,      -- native msb --idle-timeout (0 disables)
  secrets = {
    "GITHUB_TOKEN@api.github.com,github.com,*.githubusercontent.com",
    "ANTHROPIC_API_KEY@api.anthropic.com",
  },
  keys = {
    new = "cmd+shift+m",
    sessions = "cmd+shift+b",
    quick = false,
  },
}
```

Or put `KEY=value` defaults in `~/.config/rex-microsandbox/config` (shared by the plugin and `rex-msb` CLI):

```ini
BACKEND=local
IMAGE=ubuntu
IDLE_MINUTES=15
REPOS=superradcompany/microsandbox
AGENT=claude
SECRETS=GITHUB_TOKEN@api.github.com,github.com
```

Common config keys: `BACKEND`, `PROFILE` (`MSB_PROFILE`), `MODE` (`direct` or `rex-host`), `IMAGE`, `CPUS`, `MEMORY`, `IDLE_MINUTES`, `SECRETS`, `NET_RULES`, `NO_NET`, `REPOS`, `AGENT`, `ICON` (auto-drops `▪` once Rex ships the native `msb` icon; set `ICON=` to hide), `MSB`, `MSB_HOME`.

## Microsandbox Cloud

1. Set `MSB_API_KEY` (or configure a cloud profile in `~/.microsandbox/config.json` and pass `profile = "..."`).
2. Set `backend = "cloud"` (or `backend = "ask"`) in `setup{}`.
3. Add `~/.config/rex-microsandbox/id_ed25519.pub` (created on first cloud run) to your Microsandbox Cloud SSH keys.

## Modes

- **`direct` (default):** Zero guest installs. Works on any OCI image and on both Rex 1.0 and 1.1 immediately (`msb ssh <name>` locally, `<slug>@msb.run` in the cloud).
- **`rex-host`:** Installs static `rex` inside the microVM (SHA-256 verified, no `systemd` needed) and registers `ssh://<name>.msb` with a sleep-guarded `ProxyCommand`. Keeps in-VM sessions alive when your laptop sleeps and supports Rex 1.1 host-backed tabs.

## Secrets

Never put raw API keys in `init.lua`, `config`, or `custom.sh`. Use `ENV@HOST[,HOST...]` (for example `GITHUB_TOKEN@api.github.com`) — Microsandbox reads the variable from your host environment at start time, gives the VM a placeholder, and injects the real secret only at the host/cloud network boundary for allowed hosts.

## Tests

```sh
sh test/check.sh
sh test/install.sh
sh test/cli.sh
shellcheck -S warning bin/rex-msb install.sh sandbox/*.sh examples/custom.sh test/*.sh
```

Licensed under the [Apache License 2.0](LICENSE).
