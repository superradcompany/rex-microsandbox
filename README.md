# rex-microsandbox

Run [Rex](https://www.superlogical.com/rex) sessions inside isolated [Microsandbox](https://microsandbox.dev) microVMs — locally on your machine or on Microsandbox Cloud.

- **One picker for local & cloud** — boot a local microVM in under a second, or pick a Microsandbox Cloud profile.
- **Keep API keys out of the VM** — inject secrets at the host boundary (`ENV@HOST`), never inside the sandbox.
- **Edit live sandboxes** — add secrets, mount folders (with Finder on macOS), expose ports, or resize CPU/RAM from Rex.
- **Auto sleep & wake** — idle VMs stop automatically and wake right back up with your files intact.

## Quick start

**Prerequisites:** [Rex](https://www.superlogical.com/rex) and [Microsandbox (`msb`)](https://microsandbox.dev) (`curl -fsSL https://install.microsandbox.dev | sh`).

**1. Install** (no `sudo`):

```sh
curl -fsSL https://raw.githubusercontent.com/superradcompany/rex-microsandbox/main/install.sh | sh
```

**2. Open Rex**, press **Shift+Cmd+P**, and run **Microsandbox: New Session**.

Pick an image (like Ubuntu, Python, Node, or Alpine) or a `Sandboxfile`, give it a name, and you're in a shell inside the microVM.

## Commands in Rex

Press **Shift+Cmd+P** and type `microsandbox` (or `msb`):

| Command | What it does |
|---|---|
| **Microsandbox: New Session** | Create a new microVM (local or cloud) and open it |
| **Microsandbox: Sessions…** | Open, sleep, wake, modify, or delete your sandboxes |
| **Microsandbox: Modify Session…** | Add secrets, mount host folders/files, publish ports, resize CPU/RAM, or set env vars |
| **Microsandbox: Quick Shell Tab** | Open a sandbox shell as a new tab in your current Rex session |

## Configuration

Works out of the box with `require("rex_microsandbox").setup()` in `~/.config/rex/init.lua`. Add options when you want defaults, shortcuts, secrets, or presets:

```lua
require("rex_microsandbox").setup{
  cpus = 2,
  memory = "2G",
  idle_minutes = 15, -- auto-stop when idle (0 disables)
  secrets = {
    -- Read from your host env; real values never enter the VM
    "GITHUB_TOKEN@api.github.com,github.com,*.githubusercontent.com",
    "ANTHROPIC_API_KEY@api.anthropic.com",
  },
  keys = {
    new = "cmd+shift+m",
    sessions = "cmd+shift+b",
  },
}
```

### `Sandboxfile` & Presets

For richer setups (mounts, network rules, scripts, layered YAMLs), point at a [`Sandboxfile`](https://microsandbox.dev) (`msb 0.8+`) or define one-click presets:

```lua
require("rex_microsandbox").setup{
  presets = {
    {
      id = "rust-dev",
      title = "Rust Dev",
      sandboxfile = "~/sandboxes/rust.Sandboxfile",
      backend = "local",
    },
    {
      id = "cloud-agent",
      title = "Cloud Agent",
      backend = "cloud",
      image = "python",
      secrets = { "ANTHROPIC_API_KEY@api.anthropic.com" },
    },
  },
  extra_args = { "--trust-host-cas" }, -- forwarded to `msb create`
}
```

You can also choose **From Sandboxfile…** interactively in **New Session**.

### Using Microsandbox Cloud

Set `MSB_API_KEY` in your environment, or add a cloud profile in `~/.microsandbox/config.json`. Once configured, **New Session** automatically lets you choose between **Local microVM** and your Cloud profile(s) — no API keys needed in `init.lua`.

---

<details>
<summary><strong>CLI commands (<code>rex-msb</code>)</strong></summary>

```sh
rex-msb new devbox --image ubuntu --cpus 2 --memory 2G
rex-msb new devbox --file Sandboxfile
rex-msb new cloud-dev --backend cloud --image python
rex-msb modify devbox --secret GITHUB_TOKEN@api.github.com
rex-msb modify devbox --mount ~/code/app:/workspace/app --restart
rex-msb list
rex-msb sleep devbox
rex-msb wake devbox
rex-msb attach devbox
rex-msb delete devbox --yes
rex-msb doctor
```

</details>

<details>
<summary><strong>Modes (<code>direct</code> vs <code>rex-host</code>)</strong></summary>

- **`direct` (default):** Zero setup inside the VM. Works with any OCI image on Rex 1.0 and 1.1 via `msb ssh`.
- **`rex-host`:** Installs `rex` inside the VM (glibc, or musl on Alpine; no `systemd` or `sshd` needed) and registers `ssh://<name>.msb`. Keeps in-VM sessions alive while your laptop sleeps and supports Rex 1.1 remote tabs. For Cloud `rex-host`, add `~/.config/rex-microsandbox/id_ed25519.pub` to your Microsandbox Cloud SSH keys.

</details>

<details>
<summary><strong>Shared config file (<code>~/.config/rex-microsandbox/config</code>)</strong></summary>

Plain `KEY=value` defaults shared by the Rex plugin and the `rex-msb` CLI:

```ini
BACKEND=local
IMAGE=ubuntu
SANDBOXFILE=~/sandboxes/base.Sandboxfile
IDLE_MINUTES=15
REPOS=superradcompany/microsandbox
AGENT=claude
SECRETS=GITHUB_TOKEN@api.github.com,github.com
```

Supported keys: `BACKEND`, `PROFILE`, `MODE`, `IMAGE`, `SANDBOXFILE` (`;`-separated for layering), `CPUS`, `MEMORY`, `IDLE_MINUTES`, `SECRETS`, `NET_RULES`, `NO_NET`, `REPOS`, `AGENT`, `ICON` (auto-hides `▪` once Rex ships the native `msb` icon; set `ICON=` to disable), `MSB`, `MSB_HOME`.

</details>

<details>
<summary><strong>Uninstall &amp; local development</strong></summary>

Uninstall cleanly (restores `init.lua` and `~/.ssh/config` byte-for-byte; keeps existing sandboxes):

```sh
sh ~/.local/share/rex-microsandbox/install.sh --uninstall
```

Install from a local clone and run tests:

```sh
git clone https://github.com/superradcompany/rex-microsandbox
sh rex-microsandbox/install.sh

sh test/check.sh
sh test/install.sh
sh test/cli.sh
shellcheck -S warning bin/rex-msb install.sh sandbox/*.sh examples/custom.sh test/*.sh
```

</details>

Licensed under the [Apache License 2.0](LICENSE).
