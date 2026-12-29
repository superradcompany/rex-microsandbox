# rex-microsandbox

Open [Rex](https://www.superlogical.com/rex) sessions inside [Microsandbox](https://microsandbox.dev) microVMs — in the **cloud** or **locally** on your machine.

- **Cloud or local from one picker** — spin up remote microVMs in the cloud, or run locally offline in under a second.
- **Keep API keys out of the VM** — secrets are injected at the network boundary (`ENV@HOST`), never inside the sandbox.
- **Edit sandboxes while they run** — add secrets, mount folders, expose ports, or resize CPU/RAM from Rex.
- **Sleep & wake** — idle sandboxes stop automatically and keep their disk until you come back.

## Quick start

**1. Install** (requires [Rex](https://www.superlogical.com/rex) and [`msb`](https://microsandbox.dev)):

```sh
curl -fsSL https://raw.githubusercontent.com/superradcompany/rex-microsandbox/main/install.sh | sh
```

**2. Connect your cloud account** *(skip for local-only)*:

```sh
export MSB_API_KEY="msb_live_..."
```

*(Or configure a cloud profile in `~/.microsandbox/config.json`.)*

**3. Open Rex**, press **Shift+Cmd+P**, and pick **Microsandbox: New Session**.

Choose **Cloud** or **Local**, pick an image (Ubuntu, Python, Node, Alpine, or a `Sandboxfile`), name it, and you're in.

## Commands in Rex

Press **Shift+Cmd+P** and type `microsandbox` (or `msb`):

| Command | What it does |
|---|---|
| **Microsandbox: New Session** | Boot a new cloud or local microVM and open it |
| **Microsandbox: Sessions…** | Open, sleep, wake, modify, or delete sandboxes |
| **Microsandbox: Modify Session…** | Add secrets, mount folders, publish ports, resize CPU/RAM, or set env vars |
| **Microsandbox: Quick Shell Tab** | Attach a sandbox shell tab inside your current Rex session |

## Customize

Optional — edit `~/.config/rex/init.lua` to set defaults, shortcuts, or secrets:

```lua
require("rex_microsandbox").setup{
  cpus = 2,
  memory = "2G",
  idle_minutes = 15,
  secrets = {
    "GITHUB_TOKEN@api.github.com,github.com,*.githubusercontent.com",
    "ANTHROPIC_API_KEY@api.anthropic.com",
  },
  keys = {
    new = "cmd+shift+m",
    sessions = "cmd+shift+b",
  },
}
```

### Presets & `Sandboxfile`

Define one-click presets in `init.lua`, or back them with a [`Sandboxfile`](https://microsandbox.dev) (`msb 0.8+`):

```lua
require("rex_microsandbox").setup{
  presets = {
    {
      id = "cloud-agent",
      title = "Cloud Agent",
      backend = "cloud",
      image = "python",
      secrets = { "ANTHROPIC_API_KEY@api.anthropic.com" },
    },
    {
      id = "local-dev",
      title = "Local Dev",
      sandboxfile = "~/sandboxes/dev.Sandboxfile",
      backend = "local",
    },
  },
}
```

---

<details>
<summary><strong>More: CLI, persistent remote mode, uninstall &amp; tests</strong></summary>

### CLI (`rex-msb`)

```sh
rex-msb new devbox --backend cloud --image python
rex-msb new devbox --file Sandboxfile
rex-msb modify devbox --secret GITHUB_TOKEN@api.github.com
rex-msb list | sleep | wake | attach | delete
rex-msb doctor
```

### Persistent in-VM Rex sessions (`rex-host`)

By default (`mode = "direct"`), sessions attach straight via `msb ssh` with zero guest setup. Set `mode = "rex-host"` in `setup{}` to install `rex` inside each microVM so in-VM tabs survive laptop sleep and support Rex 1.1 remote tabs.

### Uninstall

```sh
sh ~/.local/share/rex-microsandbox/install.sh --uninstall
```

Restores your `init.lua` and `~/.ssh/config` cleanly and leaves existing sandboxes untouched.

### Develop

```sh
sh test/check.sh && sh test/install.sh && sh test/cli.sh
shellcheck -S warning bin/rex-msb install.sh sandbox/*.sh examples/custom.sh test/*.sh
```

</details>

[Apache License 2.0](LICENSE)
