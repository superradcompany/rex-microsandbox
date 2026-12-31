-- rex-microsandbox: open Rex sessions inside Microsandbox microVMs (local and Microsandbox Cloud).
--
--   require("rex_microsandbox").setup()
--   require("rex_microsandbox").setup{
--     backend = "local",        -- "local", "cloud", or "ask"
--     image = "ubuntu",         -- default OCI image (or macos:sequoia on local Apple Silicon)
--     cpus = 2,
--     memory = "2G",
--     idle_minutes = 15,        -- native msb --idle-timeout
--     secrets = { "GITHUB_TOKEN@api.github.com,*.githubusercontent.com" },
--     keys = { new = "cmd+shift+m", sessions = "cmd+shift+b", quick = false },
--   }
--
-- Every action delegates to `rex-msb` on the machine running your Rex server.
-- No secrets are stored in this config or in sandbox state: secrets use Microsandbox's
-- host-boundary `ENV@HOST` injection.

local M = {}

M.defaults = {
  cli = "rex-msb",           -- command name or full path
  category = "Microsandbox", -- command palette group
  label = nil,               -- optional label when loading on multiple machines
  backend = nil,             -- "local", "cloud", or "ask" (nil -> config/default: local)
  profile = nil,             -- optional msb backend profile (MSB_PROFILE)
  mode = nil,                -- "direct" (default, works on Rex 1.0 & 1.1) or "rex-host"
  image = nil,               -- default OCI image (nil -> picker unless sandboxfile is set)
  sandboxfile = nil,         -- optional Sandboxfile path or list of YAML files (msb 0.8+ --file)
  presets = nil,             -- optional list of named presets shown in New Session picker
  images = {                 -- quick-pick presets shown by New Session when image is chosen
    { id = "ubuntu", title = "Ubuntu", subtitle = "ubuntu (general Linux dev)" },
    { id = "python", title = "Python", subtitle = "python (Python runtime)" },
    { id = "node", title = "Node.js", subtitle = "node (JavaScript / TypeScript)" },
    { id = "alpine", title = "Alpine", subtitle = "alpine (minimal, fastest boot)" },
  },
  cpus = nil,                -- vCPU count (e.g. 2)
  memory = nil,              -- memory limit (e.g. "2G")
  idle_minutes = nil,        -- native msb --idle-timeout in minutes (nil -> 15)
  secrets = nil,             -- table of "ENV@HOST[,HOST...]" strings or comma-separated string
  net_rules = nil,           -- table of "--net-rule" strings
  no_net = false,            -- pass --no-net on create
  extra_args = nil,          -- optional table of raw extra flags forwarded to `msb create`
  custom = nil,              -- optional guest setup script for rex-host mode
  icon = "microsandbox",     -- Rex icon name (falls back gracefully on clients without it)
  keys = {                   -- false leaves an action unbound
    new = false,
    sessions = false,
    quick = false,
    modify = false,
  },
}

local HOME = os.getenv("HOME") or ""
-- Rex server's PATH on macOS is minimal, so check common install locations.
local DIRS = {
  HOME .. "/.local/bin",
  HOME .. "/.microsandbox/bin",
  "/opt/homebrew/bin",
  "/usr/local/bin",
  "/usr/bin",
}

local SHELL_FLAVOR = "com.superlogical.terminal.shell"

local function is_file(path)
  local f = io.open(path, "r")
  if f then f:close() return true end
  return false
end

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function slug(s)
  return (tostring(s):lower():gsub("[^%a%d]+", "_"):gsub("^_+", ""):gsub("_+$", ""))
end

local function last_line(s)
  local last = ""
  for line in tostring(s or ""):gmatch("[^\r\n]+") do
    if trim(line) ~= "" then last = trim(line) end
  end
  return (last:gsub("^rex%-msb:%s*", ""))
end

local function normalize_list(val)
  if val == nil then return {} end
  if type(val) == "table" then
    local out = {}
    for _, item in ipairs(val) do
      local s = trim(item)
      if s ~= "" then out[#out + 1] = s end
    end
    return out
  end
  local out = {}
  for part in tostring(val):gmatch("[^%s;]+") do
    local s = trim(part)
    if s ~= "" then out[#out + 1] = s end
  end
  return out
end

function M.setup(opts)
  opts = opts or {}
  local cfg = {}
  for k, v in pairs(M.defaults) do cfg[k] = v end
  for k, v in pairs(opts) do
    if k ~= "keys" then cfg[k] = v end
  end
  local keys = {}
  for name, key in pairs(M.defaults.keys) do
    keys[name] = key
    if opts.keys and opts.keys[name] ~= nil then keys[name] = opts.keys[name] end
  end

  local PREFIX = cfg.label and ("msb_" .. slug(cfg.label) .. "_") or "msb_"
  local TITLE = cfg.label and ("Microsandbox (" .. cfg.label .. "): ") or "Microsandbox: "

  local bin_cache
  local function bin()
    if bin_cache and is_file(bin_cache) then return bin_cache end
    local cli = cfg.cli
    if cli:find("/") then
      if is_file(cli) then bin_cache = cli return cli end
      error(("rex-microsandbox: no command at %s. Fix setup{ cli = ... } in your Rex config."):format(cli), 0)
    end
    for _, dir in ipairs(DIRS) do
      if is_file(dir .. "/" .. cli) then
        bin_cache = dir .. "/" .. cli
        return bin_cache
      end
    end
    error(("rex-microsandbox: can't find `%s`. Run install.sh again or set setup{ cli = \"/full/path/to/%s\" }."):format(cli, cli), 0)
  end

  local function run(args, timeout, when_slow)
    local argv = { bin() }
    for _, a in ipairs(args) do argv[#argv + 1] = a end
    local r, err = rex.exec(argv, { timeout = timeout or 28 })
    if not r then error("rex-microsandbox: command failed to start: " .. tostring(err), 0) end
    if r.timed_out then
      error("rex-microsandbox: timed out. " .. (when_slow or "Try again in a moment."), 0)
    end
    if not r.ok then
      local why = last_line(r.stderr ~= "" and r.stderr or r.stdout)
      error("rex-microsandbox: " .. (why ~= "" and why or "command failed"), 0)
    end
    local out = trim(r.stdout)
    if out == "" then return {} end
    local ok, j = pcall(rex.json.decode, out)
    if ok and type(j) == "table" then return j end
    return { raw = out }
  end

  local function normalize_files(val)
    if val == nil then return {} end
    if type(val) == "table" then
      local out = {}
      for _, item in ipairs(val) do
        local s = trim(item)
        if s ~= "" then out[#out + 1] = s end
      end
      return out
    end
    local out = {}
    for part in tostring(val):gmatch("[^;]+") do
      local s = trim(part)
      if s ~= "" then out[#out + 1] = s end
    end
    return out
  end

  local function common_flags(extra)
    local f = {}
    local function add(flag, value)
      if value ~= nil and value ~= "" then
        f[#f + 1] = flag
        f[#f + 1] = tostring(value)
      end
    end
    local backend = (extra and extra.backend) or (cfg.backend ~= "ask" and cfg.backend or nil)
    add("--backend", backend)
    -- Only inherit cfg.profile when backend was not explicitly overridden to a different backend without a profile.
    local prof = extra and extra.profile
    if prof == nil and not (extra and extra.backend ~= nil and extra.backend ~= "") then
      prof = cfg.profile
    end
    if prof ~= nil and prof ~= "" then
      add("--profile", prof)
    elseif extra and extra.backend ~= nil and extra.backend ~= "" then
      f[#f + 1] = "--no-profile"
    end
    add("--mode", (extra and extra.mode) or cfg.mode)
    add("--image", (extra and extra.image) or cfg.image)
    add("--cpus", (extra and extra.cpus) or cfg.cpus)
    add("--memory", (extra and extra.memory) or cfg.memory)
    add("--idle", (extra and extra.idle_minutes) or cfg.idle_minutes)
    add("--custom", (extra and extra.custom) or cfg.custom)
    local no_net = cfg.no_net
    if extra and extra.no_net ~= nil then no_net = extra.no_net end
    if no_net then f[#f + 1] = "--no-net" end

    for _, sf in ipairs(normalize_files(cfg.sandboxfile)) do
      f[#f + 1] = "--file"
      f[#f + 1] = sf
    end
    if extra then
      for _, sf in ipairs(normalize_files(extra.sandboxfile or extra.files or extra.file)) do
        f[#f + 1] = "--file"
        f[#f + 1] = sf
      end
    end

    for _, sec in ipairs(normalize_list(cfg.secrets)) do
      f[#f + 1] = "--secret"
      f[#f + 1] = sec
    end
    if extra and extra.secrets then
      for _, sec in ipairs(normalize_list(extra.secrets)) do
        f[#f + 1] = "--secret"
        f[#f + 1] = sec
      end
    end

    for _, rule in ipairs(normalize_list(cfg.net_rules)) do
      f[#f + 1] = "--net-rule"
      f[#f + 1] = rule
    end
    if extra and extra.net_rules then
      for _, rule in ipairs(normalize_list(extra.net_rules)) do
        f[#f + 1] = "--net-rule"
        f[#f + 1] = rule
      end
    end

    for _, raw in ipairs(normalize_list(cfg.extra_args)) do
      f[#f + 1] = "--msb-arg"
      f[#f + 1] = raw
    end
    if extra and extra.extra_args then
      for _, raw in ipairs(normalize_list(extra.extra_args)) do
        f[#f + 1] = "--msb-arg"
        f[#f + 1] = raw
      end
    end
    return f
  end

  local function find_preset(id)
    if not id or type(cfg.presets) ~= "table" then return nil end
    for _, p in ipairs(cfg.presets) do
      if p.id == id or p.name == id or p.title == id then return p end
    end
    return nil
  end

  local function merge_preset(base, preset)
    local out = {}
    if type(preset) == "table" then
      for k, v in pairs(preset) do out[k] = v end
    end
    if type(base) == "table" then
      for k, v in pairs(base) do
        if v ~= nil and v ~= "" then out[k] = v end
      end
    end
    return out
  end

  local function select_session(res)
    if res and res.session_id and res.session_id ~= "" then
      rex.client.queue("session.select", { session_id = res.session_id })
    elseif res and res.host and res.host ~= "" then
      rex.client.queue("client.host.connect", { host = res.host })
    end
  end

  local function open_tab_in_current_session(name, label, subcmd, ctx)
    subcmd = subcmd or "attach"
    if rex.session and rex.session.new_window and rex.layout and rex.layout.block then
      local w, werr = rex.session.new_window{
        label = label or name,
        layout = rex.layout.block{
          flavor = SHELL_FLAVOR,
          options = {
            shell = "none",
            command = { bin(), subcmd, name },
          },
        },
      }
      if werr ~= nil then
        error("rex-microsandbox: could not open tab: " .. tostring(werr), 0)
      end
      return { name = name, window_id = w and w.window_id }
    end
    if ctx and ctx.session_id and rex.call then
      local w, werr = rex.call("session.new_window", {
        session_id = ctx.session_id,
        focus = true,
        window_label = label or name,
        layout = {
          block = {
            flavor = SHELL_FLAVOR,
            label = label or name,
            options = {
              shell = "none",
              command = { bin(), subcmd, name },
            },
          },
        },
      })
      if werr ~= nil then
        error("rex-microsandbox: could not open tab: " .. tostring(werr), 0)
      end
      return { name = name, window_id = w and w.window_id }
    end
    local res = run({ "open", name, "--in-terminal", "--json" }, 60, "The sandbox may still be starting. Try again in a moment.")
    select_session(res)
    return res
  end

  local function create_session(opts_new)
    local args = { "new" }
    if opts_new.name and opts_new.name ~= "" then args[#args + 1] = opts_new.name end
    args[#args + 1] = "--in-terminal"
    args[#args + 1] = "--json"
    for _, f in ipairs(common_flags(opts_new)) do args[#args + 1] = f end
    if opts_new.mount and opts_new.mount ~= "" then
      args[#args + 1] = "--mount"
      args[#args + 1] = opts_new.mount
    end
    for _, key in ipairs({ "repo", "agent", "task" }) do
      local value = opts_new[key]
      if value and value ~= "" then
        args[#args + 1] = "--" .. key
        args[#args + 1] = value
      end
    end
    local res = run(args, 60, "Sandbox creation may still be finishing. Check Microsandbox: Sessions.")
    select_session(res)
    return res
  end

  local function pick_backend()
    if cfg.backend == "local" or cfg.backend == "cloud" then
      return cfg.backend, nil
    end
    local info = {}
    local ok, res = pcall(run, { "backends", "--json" }, 8)
    if ok and type(res) == "table" then info = res end

    -- If backend is unset (nil), only prompt when Cloud is actually configured.
    if cfg.backend ~= "ask" and not info.cloud_ready then
      return "local", nil
    end

    local items = {
      { id = "local", title = "Local microVM", subtitle = "Sub-second boot via local msb runtime", icon = "terminal" },
    }
    local cloud_profiles = {}
    for _, p in ipairs(info.profiles or {}) do
      if p.backend == "cloud" or p.backend == "remote" then
        cloud_profiles[#cloud_profiles + 1] = p
      end
    end
    if #cloud_profiles > 0 then
      for _, p in ipairs(cloud_profiles) do
        items[#items + 1] = {
          id = "profile:" .. p.name,
          title = "Cloud (" .. p.name .. ")",
          subtitle = (p.url and p.url ~= "") and p.url or "Microsandbox Cloud profile",
          icon = "server",
        }
      end
    end
    if #cloud_profiles == 0 or cfg.backend == "ask" then
      items[#items + 1] = {
        id = "cloud",
        title = "Microsandbox Cloud",
        subtitle = info.cloud_ready and "Managed microVM via msb.run" or "Requires MSB_API_KEY or a cloud profile in ~/.microsandbox/config.json",
        icon = "server",
      }
    end

    local choice = rex.ui.pick{
      title = "Microsandbox backend",
      placeholder = "Run locally or on Microsandbox Cloud",
      items = items,
    }
    if not choice then return nil, nil end
    if choice:sub(1, 8) == "profile:" then
      return "cloud", choice:sub(9)
    end
    return choice, nil
  end

  -- Interactive folder/file picker built on rex.ui.pick, plus native Finder dialog on macOS.
  local function pick_path(opts_path)
    opts_path = opts_path or {}
    local kind = opts_path.kind or "folder" -- "folder" or "file"
    local dir = opts_path.start_dir or HOME
    local title_prefix = opts_path.title or (kind == "file" and "Choose file" or "Choose folder")
    while true do
      local args = { "browse", dir }
      if kind == "file" then args[#args + 1] = "--files" end
      local res = run(args, 10)
      local cur = res.dir or dir
      local items = {}
      if res.finder then
        items[#items + 1] = {
          id = "__finder__",
          title = kind == "file" and "Choose in Finder…" or "Choose folder in Finder…",
          subtitle = "Open the native macOS dialog",
          icon = "folder",
        }
      end
      if kind == "folder" then
        items[#items + 1] = {
          id = "__select_cur__",
          title = "Select this folder",
          subtitle = cur,
          icon = "plus",
        }
      end
      items[#items + 1] = {
        id = "__type__",
        title = "Type path manually…",
        subtitle = "Enter an absolute or ~/ path",
        icon = "document",
      }
      if res.parent and res.parent ~= "" then
        items[#items + 1] = {
          id = "__parent__",
          title = "..",
          subtitle = res.parent,
          icon = "folder",
        }
      end
      for _, e in ipairs(res.entries or {}) do
        items[#items + 1] = {
          id = (e.kind == "dir" and "dir:" or "file:") .. e.path,
          title = e.kind == "dir" and (e.name .. "/") or e.name,
          subtitle = e.kind == "dir" and "Open folder" or e.path,
          icon = e.kind == "dir" and "folder" or "document",
        }
      end
      if res.truncated then
        items[#items + 1] = {
          id = "__type__",
          title = ("Showing first %d of %d items — Type path or use Finder…"):format(#(res.entries or {}), res.total or 0),
          subtitle = "Directory is large; type the exact path or choose in Finder",
          icon = "document",
        }
      end
      local choice = rex.ui.pick{
        title = title_prefix .. " — " .. cur,
        placeholder = "Filter folders or pick an action",
        items = items,
      }
      if not choice then return nil end
      if choice == "__finder__" then
        local picked = run({ "pick-path", "--kind", kind, "--prompt", title_prefix }, 120)
        local p = trim(picked.raw or "")
        if p ~= "" then return p end
      elseif choice == "__select_cur__" then
        return cur
      elseif choice == "__type__" then
        local typed = rex.ui.input{
          title = title_prefix,
          placeholder = kind == "file" and "e.g. Sandboxfile or ~/sandboxes/dev.Sandboxfile" or "e.g. ~/code/my-project",
        }
        if typed and trim(typed) ~= "" then return trim(typed) end
      elseif choice == "__parent__" then
        dir = res.parent
      elseif choice:sub(1, 4) == "dir:" then
        dir = choice:sub(5)
      elseif choice:sub(1, 5) == "file:" then
        return choice:sub(6)
      end
    end
  end

  local function pick_source()
    if (cfg.image and cfg.image ~= "") or #(normalize_files(cfg.sandboxfile)) > 0 then
      return { image = cfg.image }
    end
    local items = {}
    for _, img in ipairs(cfg.images or {}) do
      items[#items + 1] = {
        id = img.id,
        title = img.title or img.id,
        subtitle = img.subtitle or img.id,
        icon = "package",
      }
    end
    items[#items + 1] = {
      id = "__sandboxfile__",
      title = "From Sandboxfile…",
      subtitle = "Browse or pick a Sandboxfile / YAML config (msb 0.8+)",
      icon = "document",
    }
    items[#items + 1] = {
      id = "__custom__",
      title = "Custom image…",
      subtitle = "Any OCI image (e.g. debian, rust:slim) or macos:sequoia",
      icon = "plus",
    }
    local choice = rex.ui.pick{
      title = "Sandbox image or Sandboxfile",
      placeholder = "Choose image or Sandboxfile",
      items = items,
    }
    if not choice then return nil end
    if choice == "__sandboxfile__" then
      local p = pick_path{ kind = "file", title = "Choose Sandboxfile" }
      if not p then return nil end
      return { file = p }
    end
    if choice == "__custom__" then
      local typed = rex.ui.input{
        title = "Image reference",
        placeholder = "e.g. ubuntu, python:3.12, ghcr.io/org/dev:latest",
      }
      if not typed or trim(typed) == "" then return nil end
      return { image = trim(typed) }
    end
    return { image = choice }
  end

  local AGENTS = {
    { id = "claude", title = "Claude Code", icon = "star" },
    { id = "codex", title = "Codex", icon = "star" },
    { id = "shell", title = "Shell only", subtitle = "Plain terminal in the sandbox", icon = "terminal" },
  }

  local function ask_new()
    local req = {}

    if type(cfg.presets) == "table" and #cfg.presets > 0 then
      local items = {}
      local by_picker_id = {}
      for i, p in ipairs(cfg.presets) do
        local pid = p.id or p.name or ("preset_" .. tostring(i))
        by_picker_id[pid] = p
        local sub = p.subtitle
        if not sub then
          local parts = {}
          if p.backend then parts[#parts + 1] = p.backend end
          if p.sandboxfile then parts[#parts + 1] = type(p.sandboxfile) == "table" and p.sandboxfile[1] or p.sandboxfile end
          if p.image then parts[#parts + 1] = p.image end
          sub = table.concat(parts, " · ")
        end
        items[#items + 1] = {
          id = pid,
          title = p.title or p.id or p.name or ("Preset " .. tostring(i)),
          subtitle = sub,
          icon = p.sandboxfile and "document" or (p.backend == "cloud" and "server" or "package"),
        }
      end
      items[#items + 1] = { id = "__custom__", title = "Custom…", subtitle = "Choose backend, image, or Sandboxfile manually", icon = "plus" }
      local choice = rex.ui.pick{ title = "Microsandbox preset", placeholder = "Choose preset", items = items }
      if not choice then return end
      if choice ~= "__custom__" then
        local preset = by_picker_id[choice] or find_preset(choice)
        if preset then req = merge_preset(req, preset) end
      end
    end

    if not req.backend and not req.profile then
      local b, p = pick_backend()
      if not b then return end
      req.backend = b
      if p then req.profile = p end
    end

    local projects = run({ "projects", "--json" }, 10)
    if not req.repo and #(projects.repos or {}) > 0 then
      local items = {}
      for _, r in ipairs(projects.repos) do
        items[#items + 1] = { id = r, title = r:match("/(.+)$") or r, subtitle = r, icon = "folder" }
      end
      items[#items + 1] = { id = "__other__", title = "Another repository…", subtitle = "Type owner/name", icon = "plus" }
      items[#items + 1] = { id = "__none__", title = "No repository", subtitle = "Plain sandbox", icon = "terminal" }
      local choice = rex.ui.pick{ title = "Project", placeholder = "Filter projects", items = items }
      if not choice then return end
      if choice == "__other__" then
        choice = rex.ui.input{ title = "Repository", placeholder = "owner/name" }
        if not choice or trim(choice) == "" then return end
        choice = trim(choice)
      end
      if choice ~= "__none__" then req.repo = choice end
    end

    if not req.image and not req.file and not req.sandboxfile and not req.files then
      local src = pick_source()
      if not src then return end
      if src.image then req.image = src.image end
      if src.file then req.file = src.file end
    end

    local name = rex.ui.input{
      title = "Sandbox name",
      placeholder = "e.g. api-fix (leave blank for auto-generated)",
    }
    if name == nil then return end
    req.name = trim(name)

    if req.repo and not req.agent then
      local agents = {}
      for _, a in ipairs(AGENTS) do
        if a.id == projects.agent then table.insert(agents, 1, a) else agents[#agents + 1] = a end
      end
      req.agent = rex.ui.pick{ title = "Agent", placeholder = "Choose agent or shell", items = agents }
      if not req.agent then return end
      if req.agent ~= "shell" then
        local task = rex.ui.input{ title = "Task", placeholder = "Optional initial prompt (leave blank for interactive)" }
        if task == nil then return end
        req.task = trim(task)
      end
    end

    return create_session(req)
  end

  local function open_session(name)
    local res = run({ "open", name, "--in-terminal", "--json" }, 60, "The sandbox may still be starting. Try again in a moment.")
    select_session(res)
    return res
  end

  local function state_icon(state)
    if state == "running" or state == "awake" then return "terminal" end
    if state == "stopped" or state == "asleep" or state == "paused" or state == "starting" or state == "waking" then return "clock" end
    return "package"
  end

  local function plain_label(label)
    label = tostring(label or "")
    return (label:gsub("^[\128-\255]+%s+", ""))
  end

  -- Resolve the sandbox name of the current Rex session if it is a Microsandbox session.
  local function current_sandbox_name(ctx, list)
    if not ctx or not ctx.session_id or not rex.call then return nil end
    local ok, slist = pcall(rex.call, "session.list", {})
    if not ok or type(slist) ~= "table" then return nil end
    local by_name = {}
    for _, s in ipairs(list or {}) do by_name[s.name] = true end
    for _, s in ipairs(slist.sessions or {}) do
      if s.session_id == ctx.session_id then
        local nm = plain_label(s.label)
        if by_name[nm] then return nm end
      end
    end
    return nil
  end

  local function ask_apply_mode(title)
    return rex.ui.pick{
      title = title or "When to apply change",
      placeholder = "Restart now or apply on next start",
      items = {
        { id = "restart", title = "Restart sandbox now", subtitle = "Applies immediately (restarts the microVM)", icon = "terminal" },
        { id = "next_start", title = "Apply on next start", subtitle = "Saves the change without interrupting running processes", icon = "clock" },
      },
    }
  end

  local function inspect_safe(name)
    local ok, data = pcall(run, { "inspect", name, "--json" }, 15)
    if ok and type(data) == "table" then return data end
    return {}
  end

  local function modify_session(name)
    local what = rex.ui.pick{
      title = "Modify " .. name,
      placeholder = "Choose what to change",
      items = {
        { id = "add_secret", title = "Add / Rotate Secret", subtitle = "Live — host-boundary ENV@HOST injection (no restart)", icon = "star" },
        { id = "rm_secret", title = "Remove Secret", subtitle = "Live — stop injecting a secret", icon = "gear" },
        { id = "add_mount", title = "Add Mount…", subtitle = "Browse host folder/file to mount into the sandbox", icon = "folder" },
        { id = "rm_mount", title = "Remove Mount…", subtitle = "Unmount a configured guest path", icon = "folder" },
        { id = "add_port", title = "Publish Port", subtitle = "Forward HOST:GUEST port into the sandbox", icon = "globe" },
        { id = "rm_port", title = "Remove Port", subtitle = "Stop publishing a forwarded port", icon = "globe" },
        { id = "resize", title = "Resize CPU / Memory", subtitle = "Live within max headroom, or restart to grow higher", icon = "gear" },
        { id = "add_env", title = "Set Env Var", subtitle = "KEY=VALUE for future shells and commands", icon = "code" },
        { id = "rm_env", title = "Remove Env Var", subtitle = "Unset a sandbox environment variable", icon = "code" },
      },
    }
    if not what then return end

    local function run_modify_with_restart_prompt(base_args, prompt_title)
      local ok, res = pcall(run, base_args, 60)
      if ok then return res end
      local msg = tostring(res)
      if msg:find("requires restart", 1, true) or msg:find("without a restart", 1, true) then
        local when = ask_apply_mode(prompt_title)
        if not when then return end
        local retry = {}
        for _, a in ipairs(base_args) do retry[#retry + 1] = a end
        retry[#retry + 1] = (when == "restart" and "--restart" or "--next-start")
        return run(retry, 60)
      end
      error(res, 0)
    end

    if what == "add_secret" then
      local spec = rex.ui.input{
        title = "Secret (ENV@HOST[,HOST...])",
        placeholder = "e.g. GITHUB_TOKEN@api.github.com (value read from host env)",
      }
      if not spec or trim(spec) == "" then return end
      return run_modify_with_restart_prompt(
        { "modify", name, "--secret", trim(spec) },
        "Adding this secret requires a restart"
      )
    elseif what == "rm_secret" then
      local info = inspect_safe(name)
      local entries = info.config and info.config.spec and info.config.spec.network
        and info.config.spec.network.secrets and info.config.spec.network.secrets.entries
      local key
      if type(entries) == "table" and #entries > 0 then
        local items = {}
        for _, e in ipairs(entries) do
          if e.env_var then
            items[#items + 1] = { id = e.env_var, title = e.env_var, subtitle = "Remove secret", icon = "star" }
          end
        end
        if #items > 0 then
          key = rex.ui.pick{ title = "Remove secret from " .. name, placeholder = "Choose secret", items = items }
        end
      end
      if not key then
        key = rex.ui.input{ title = "Secret name to remove", placeholder = "e.g. GITHUB_TOKEN" }
      end
      if not key or trim(key) == "" then return end
      return run_modify_with_restart_prompt(
        { "modify", name, "--secret-rm", trim(key) },
        "Removing this secret requires a restart"
      )
    elseif what == "add_mount" then
      local kind = rex.ui.pick{
        title = "Mount type",
        placeholder = "Choose folder or file",
        items = {
          { id = "folder", title = "Host directory", subtitle = "Browse or pick a folder on your computer", icon = "folder" },
          { id = "file", title = "Single host file", subtitle = "Browse or pick one file on your computer", icon = "document" },
        },
      }
      if not kind then return end
      local src = pick_path{ kind = kind, title = "Choose host " .. kind .. " to mount" }
      if not src then return end
      local base = src:match("([^/]+)$") or "mount"
      local dst = rex.ui.input{
        title = "Guest mount path",
        placeholder = "/workspace/" .. base .. " (leave blank for default)",
      }
      if dst == nil then return end
      dst = trim(dst)
      if dst == "" then dst = "/workspace/" .. base end
      local perm = rex.ui.pick{
        title = "Mount access",
        placeholder = "Read-write or read-only",
        items = {
          { id = "rw", title = "Read-write", subtitle = src .. " -> " .. dst, icon = "folder" },
          { id = "ro", title = "Read-only (:ro)", subtitle = src .. " -> " .. dst .. " (read-only)", icon = "folder" },
        },
      }
      if not perm then return end
      local when = ask_apply_mode("Mounts require a restart")
      if not when then return end
      local spec = src .. ":" .. dst .. (perm == "ro" and ":ro" or "")
      local flag = when == "restart" and "--restart" or "--next-start"
      return run({ "modify", name, "--mount", spec, flag }, 60)
    elseif what == "rm_mount" then
      local info = inspect_safe(name)
      local mounts = info.config and info.config.spec and info.config.spec.mounts
      local guest
      if type(mounts) == "table" and #mounts > 0 then
        local items = {}
        for _, m in ipairs(mounts) do
          local inner = m.Bind or m.Named or m.Tmpfs or m.DiskImage or m
          local g = inner and inner.guest
          if g and g ~= "" then
            items[#items + 1] = { id = g, title = g, subtitle = inner.host or inner.name or "mount", icon = "folder" }
          end
        end
        if #items > 0 then
          guest = rex.ui.pick{ title = "Remove mount from " .. name, placeholder = "Choose guest path", items = items }
        end
      end
      if not guest then
        guest = rex.ui.input{ title = "Guest mount path to remove", placeholder = "e.g. /workspace/repo" }
      end
      if not guest or trim(guest) == "" then return end
      local when = ask_apply_mode("Removing a mount requires a restart")
      if not when then return end
      local flag = when == "restart" and "--restart" or "--next-start"
      return run({ "modify", name, "--mount-rm", trim(guest), flag }, 60)
    elseif what == "add_port" then
      local mapping = rex.ui.input{ title = "Publish port", placeholder = "e.g. 8080:8080 or 127.0.0.1:3000:3000" }
      if not mapping or trim(mapping) == "" then return end
      local when = ask_apply_mode("Port changes require a restart")
      if not when then return end
      local flag = when == "restart" and "--restart" or "--next-start"
      return run({ "modify", name, "--port", trim(mapping), flag }, 60)
    elseif what == "rm_port" then
      local mapping = rex.ui.input{ title = "Host port to stop publishing", placeholder = "e.g. 8080, 127.0.0.1:8080, or 8080/udp" }
      if not mapping or trim(mapping) == "" then return end
      local when = ask_apply_mode("Port changes require a restart")
      if not when then return end
      local flag = when == "restart" and "--restart" or "--next-start"
      return run({ "modify", name, "--port-rm", trim(mapping), flag }, 60)
    elseif what == "resize" then
      local function parse_mib(val)
        local n, unit = tostring(val or ""):match("^%s*(%d+)%s*([A-Za-z]*)%s*$")
        n = tonumber(n)
        if not n then return nil end
        unit = unit:lower()
        if unit == "" or unit == "m" or unit == "mb" or unit == "mib" then return n end
        if unit == "g" or unit == "gb" or unit == "gib" then return n * 1024 end
        if unit == "k" or unit == "kb" or unit == "kib" then return math.floor(n / 1024) end
        return nil
      end
      local cpus = rex.ui.input{ title = "vCPUs (leave blank to keep current)", placeholder = "e.g. 4" }
      if cpus == nil then return end
      local mem = rex.ui.input{ title = "Memory (leave blank to keep current)", placeholder = "e.g. 4G" }
      if mem == nil then return end
      cpus = trim(cpus)
      mem = trim(mem)
      if cpus == "" and mem == "" then return end
      local args = { "modify", name }
      if cpus ~= "" then args[#args + 1] = "--cpus" args[#args + 1] = cpus end
      if mem ~= "" then args[#args + 1] = "--memory" args[#args + 1] = mem end
      local ok, res = pcall(run, args, 28)
      if ok then return res end
      local err_msg = tostring(res or "")
      local lower = err_msg:lower()
      local is_ceiling = lower:find("max_cpus") or lower:find("max_memory")
        or lower:find("ceiling") or lower:find("headroom") or lower:find("requires restart")
      if not is_ceiling then
        error(err_msg, 0)
      end
      -- Only raise ceilings strictly above verified current maxima (never lower or guess when inspect fails).
      local info = inspect_safe(name)
      local r = info.config and info.config.spec and info.config.spec.resources
      local cur_max_cpus = r and tonumber(r.max_cpus) or nil
      local cur_max_mem = r and tonumber(r.max_memory_mib) or nil
      local retry = ask_apply_mode("Exceeds live headroom — restart to resize?")
      if not retry then return end
      local req_cpus = tonumber(cpus)
      if cpus ~= "" and req_cpus and cur_max_cpus and req_cpus > cur_max_cpus then
        args[#args + 1] = "--max-cpus"
        args[#args + 1] = cpus
      elseif cpus ~= "" and not cur_max_cpus and (lower:find("cpu") or lower:find("max_cpus")) then
        args[#args + 1] = "--max-cpus"
        args[#args + 1] = cpus
      end
      local req_mem = parse_mib(mem)
      if mem ~= "" and req_mem and cur_max_mem and req_mem > cur_max_mem then
        args[#args + 1] = "--max-memory"
        args[#args + 1] = mem
      elseif mem ~= "" and not cur_max_mem and (lower:find("memory") or lower:find("max_memory")) then
        args[#args + 1] = "--max-memory"
        args[#args + 1] = mem
      end
      args[#args + 1] = (retry == "restart" and "--restart" or "--next-start")
      return run(args, 60)
    elseif what == "add_env" then
      local kv = rex.ui.input{ title = "Environment variable (KEY=VALUE)", placeholder = "e.g. NODE_ENV=development" }
      if not kv or trim(kv) == "" then return end
      return run({ "modify", name, "--env", trim(kv) }, 28)
    elseif what == "rm_env" then
      local k = rex.ui.input{ title = "Environment variable name to remove", placeholder = "e.g. NODE_ENV" }
      if not k or trim(k) == "" then return end
      return run({ "modify", name, "--env-rm", trim(k) }, 28)
    end
  end

  rex.action{
    name = PREFIX .. "new",
    title = TITLE .. "New Session",
    description = "Create a Microsandbox microVM (local or cloud) and open it in Rex.",
    category = cfg.category,
    keywords = "microsandbox msb sandbox sandboxfile preset vm microvm local cloud new create",
    args = {
      name = "string?",
      preset = "string?",
      image = "string?",
      file = "string?",
      backend = "string?",
      profile = "string?",
      mode = "string?",
      mount = "string?",
      repo = "string?",
      agent = "string?",
      task = "string?",
    },
    run = function(_, args)
      args = args or {}
      if args.preset and args.preset ~= "" then
        local preset = find_preset(args.preset)
        if not preset then error("rex-microsandbox: unknown preset: " .. tostring(args.preset), 0) end
        return create_session(merge_preset(args, preset))
      end
      if args.name == nil and args.image == nil and args.file == nil and args.backend == nil and args.repo == nil and args.mount == nil then
        return ask_new()
      end
      return create_session(args)
    end,
  }

  rex.action{
    name = PREFIX .. "sessions",
    title = TITLE .. "Sessions…",
    description = "List, open, sleep, wake, or delete Microsandbox sessions.",
    category = cfg.category,
    keywords = "microsandbox msb sandbox sessions list open wake sleep stop delete",
    args = { name = "string?" },
    run = function(ctx, args)
      if args and args.name and args.name ~= "" then
        return open_session(args.name)
      end
      local list = run({ "list", "--json" }, 20)
      local items = {
        { id = "__new__", title = "+ New sandbox session…", subtitle = "Boot a fresh local or cloud microVM", icon = "plus" },
      }
      local by_name = {}
      for _, s in ipairs(list) do
        by_name[s.name] = s
        local sub = ("%s · %s · %s"):format(s.state or "unknown", s.backend or "local", s.image or "sandbox")
        items[#items + 1] = {
          id = s.name,
          title = s.name,
          subtitle = sub,
          icon = state_icon(s.state),
        }
      end

      local choice = rex.ui.pick{
        title = "Microsandbox sessions",
        placeholder = "Filter sandboxes",
        items = items,
      }
      if not choice then return end
      if choice == "__new__" then return ask_new() end

      local s = by_name[choice] or {}
      local is_running = (s.state == "running" or s.state == "awake")
      local is_starting = (s.state == "starting")
      local action = rex.ui.pick{
        title = choice,
        placeholder = "Choose action",
        items = {
          {
            id = "open",
            title = "Open Session",
            subtitle = is_starting and "Switch to its live creation session"
              or (is_running and "Switch to or open its Rex session" or "Wake the microVM and open it"),
            icon = "terminal",
          },
          {
            id = "tab",
            title = "Open Tab Here",
            subtitle = "Attach a new terminal tab in your current Rex session",
            icon = "plus",
          },
          {
            id = "modify",
            title = "Modify…",
            subtitle = "Add/remove secrets, mounts, ports, CPU/memory, or env vars",
            icon = "gear",
          },
          {
            id = "sleep",
            title = "Sleep (Stop)",
            subtitle = "Stop the microVM while keeping its disk and state",
            icon = "clock",
          },
          {
            id = "delete",
            title = "Delete…",
            subtitle = "Remove the microVM and its files permanently",
          },
        },
      }
      if not action then return end

      if action == "open" then
        return open_session(choice)
      elseif action == "tab" then
        return open_tab_in_current_session(choice, choice, "attach", ctx)
      elseif action == "modify" then
        return modify_session(choice)
      elseif action == "sleep" then
        run({ "sleep", choice }, 60)
      elseif action == "delete" then
        local sure = rex.ui.pick{
          title = "Delete " .. choice .. " permanently?",
          placeholder = "Confirm deletion",
          items = {
            { id = "cancel", title = "Cancel", subtitle = "Keep the sandbox and its disk" },
            { id = "delete", title = "Delete permanently", subtitle = "Stop and remove the sandbox and all its files" },
          },
        }
        if sure == "delete" then
          run({ "delete", choice, "--yes" }, 60)
        end
      end
    end,
  }

  rex.action{
    name = PREFIX .. "quick",
    title = TITLE .. "Quick Shell Tab",
    description = "Open a new terminal tab in the current Rex session inside a running or new microVM.",
    category = cfg.category,
    keywords = "microsandbox msb quick shell tab terminal vm",
    args = { name = "string?", image = "string?" },
    run = function(ctx, args)
      args = args or {}
      if args.name and args.name ~= "" then
        return open_tab_in_current_session(args.name, args.name, "attach", ctx)
      end
      local list = run({ "list", "--json" }, 15)
      local items = {
        { id = "__new__", title = "+ New sandbox…", subtitle = "Create and attach in a new tab here", icon = "plus" },
      }
      for _, s in ipairs(list) do
        items[#items + 1] = {
          id = s.name,
          title = s.name,
          subtitle = ("%s · %s · %s"):format(s.state or "unknown", s.backend or "local", s.image or "sandbox"),
          icon = state_icon(s.state),
        }
      end
      local choice = rex.ui.pick{
        title = "Attach tab to Microsandbox",
        placeholder = "Choose sandbox",
        items = items,
      }
      if not choice then return end
      if choice == "__new__" then
        local backend, profile = pick_backend()
        if not backend then return end
        local src = args.image and { image = args.image } or pick_source()
        if not src then return end
        src.backend = backend
        src.profile = profile
        local name = rex.ui.input{ title = "Sandbox name", placeholder = "Leave blank for auto-generated" }
        if name == nil then return end
        local can_tab = (rex.session and rex.session.new_window and rex.layout and rex.layout.block)
          or (ctx and ctx.session_id and rex.call)
        if not can_tab then
          return create_session({ name = trim(name), backend = backend, profile = profile, image = src.image, file = src.file })
        end
        local create_args = { "new", "--no-rex-session", "--prepare", "--json" }
        if trim(name) ~= "" then create_args[#create_args + 1] = trim(name) end
        for _, f in ipairs(common_flags(src)) do create_args[#create_args + 1] = f end
        local res = run(create_args, 28)
        local ok, tab_or_err = pcall(open_tab_in_current_session, res.name, "Starting " .. res.name, "bootstrap", ctx)
        if not ok then
          pcall(run, { "delete", res.name, "--yes", "--force-local" }, 10)
          error(tab_or_err, 0)
        end
        return tab_or_err
      end
      return open_tab_in_current_session(choice, choice, "attach", ctx)
    end,
  }

  rex.action{
    name = PREFIX .. "modify",
    title = TITLE .. "Modify Session…",
    description = "Add or remove secrets, mounts, ports, CPU/memory, or env vars on a running or stopped microVM.",
    category = cfg.category,
    keywords = "microsandbox msb modify secret mount volume port resize cpu memory env",
    args = { name = "string?" },
    run = function(ctx, args)
      args = args or {}
      if args.name and args.name ~= "" then
        return modify_session(args.name)
      end
      local list = run({ "list", "--json" }, 20)
      local current = current_sandbox_name(ctx, list)
      if current then
        return modify_session(current)
      end
      if #list == 0 then
        error("rex-microsandbox: no sandbox sessions found. Create one first with Microsandbox: New Session.", 0)
      end
      local items = {}
      for _, s in ipairs(list) do
        items[#items + 1] = {
          id = s.name,
          title = s.name,
          subtitle = ("%s · %s · %s"):format(s.state or "unknown", s.backend or "local", s.image or "sandbox"),
          icon = state_icon(s.state),
        }
      end
      local choice = rex.ui.pick{ title = "Modify which sandbox?", placeholder = "Filter sandboxes", items = items }
      if not choice then return end
      return modify_session(choice)
    end,
  }

  for name, key in pairs(keys) do
    if key then rex.bind(key, PREFIX .. name) end
  end

  -- On Rex 1.1+, start the background tab router so new tabs/splits inside a sandbox
  -- session automatically run in that microVM (and offer Enter-to-wake when stopped).
  if rex.args == nil and rex.exec and rex.exec.start then
    pcall(function() rex.exec.start({ bin(), "tabs", "--start" }, { detach = true }) end)
  end
end

return M
