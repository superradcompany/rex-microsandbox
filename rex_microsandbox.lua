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
    add("--profile", (extra and extra.profile) or cfg.profile)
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

  local function open_tab_in_current_session(name, label)
    if not rex.session or not rex.session.new_window or not rex.layout or not rex.layout.block then
      local res = run({ "open", name, "--json" }, 28)
      select_session(res)
      return res
    end
    local w, werr = rex.session.new_window{
      label = label or name,
      layout = rex.layout.block{
        flavor = SHELL_FLAVOR,
        options = {
          shell = "none",
          command = { bin(), "attach", name },
        },
      },
    }
    if werr ~= nil then
      error("rex-microsandbox: could not open tab: " .. tostring(werr), 0)
    end
    return { name = name, window_id = w and w.window_id }
  end

  local function create_session(opts_new)
    local args = { "new" }
    if opts_new.name and opts_new.name ~= "" then args[#args + 1] = opts_new.name end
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
    local res = run(args, 28, "Sandbox creation may still be finishing. Check Microsandbox: Sessions.")
    select_session(res)
    return res
  end

  local function pick_backend()
    if cfg.backend and cfg.backend ~= "ask" then return cfg.backend end
    if cfg.backend ~= "ask" then return nil end
    local choice = rex.ui.pick{
      title = "Microsandbox backend",
      placeholder = "Run locally or on Microsandbox Cloud",
      items = {
        { id = "local", title = "Local microVM", subtitle = "Sub-second boot via local msb runtime", icon = "terminal" },
        { id = "cloud", title = "Microsandbox Cloud", subtitle = "Managed microVM via msb.run", icon = "server" },
      },
    }
    return choice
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
      subtitle = "Use a Sandboxfile or sandbox YAML config (msb 0.8+)",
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
      local typed = rex.ui.input{
        title = "Sandboxfile path",
        placeholder = "e.g. Sandboxfile or ~/sandboxes/dev.Sandboxfile",
      }
      if not typed or trim(typed) == "" then return nil end
      return { file = trim(typed) }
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
      for i, p in ipairs(cfg.presets) do
        local pid = p.id or p.name or tostring(i)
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
          title = p.title or pid,
          subtitle = sub,
          icon = p.sandboxfile and "document" or (p.backend == "cloud" and "server" or "package"),
        }
      end
      items[#items + 1] = { id = "__custom__", title = "Custom…", subtitle = "Choose backend, image, or Sandboxfile manually", icon = "plus" }
      local choice = rex.ui.pick{ title = "Microsandbox preset", placeholder = "Choose preset", items = items }
      if not choice then return end
      if choice ~= "__custom__" then
        local preset = find_preset(choice)
        if preset then req = merge_preset(req, preset) end
      end
    end

    if not req.backend and cfg.backend == "ask" then
      req.backend = pick_backend()
      if not req.backend then return end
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
    local res = run({ "open", name, "--json" }, 28, "The sandbox may still be starting. Try again in a moment.")
    select_session(res)
    return res
  end

  local function state_icon(state)
    if state == "running" or state == "awake" then return "terminal" end
    if state == "stopped" or state == "asleep" or state == "paused" then return "clock" end
    return "package"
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
    run = function(_, args)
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
      local action = rex.ui.pick{
        title = choice,
        placeholder = "Choose action",
        items = {
          {
            id = "open",
            title = "Open Session",
            subtitle = is_running and "Switch to or open its Rex session" or "Wake the microVM and open it",
            icon = "terminal",
          },
          {
            id = "tab",
            title = "Open Tab Here",
            subtitle = "Attach a new terminal tab in your current Rex session",
            icon = "plus",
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
        return open_tab_in_current_session(choice, choice)
      elseif action == "sleep" then
        run({ "sleep", choice }, 28)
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
          run({ "delete", choice, "--yes" }, 28)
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
    run = function(_, args)
      args = args or {}
      if args.name and args.name ~= "" then
        return open_tab_in_current_session(args.name, args.name)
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
        local src = args.image and { image = args.image } or pick_source()
        if not src then return end
        local name = rex.ui.input{ title = "Sandbox name", placeholder = "Leave blank for auto-generated" }
        if name == nil then return end
        local create_args = { "new", "--no-rex-session", "--json" }
        if trim(name) ~= "" then create_args[#create_args + 1] = trim(name) end
        for _, f in ipairs(common_flags(src)) do create_args[#create_args + 1] = f end
        local res = run(create_args, 28)
        return open_tab_in_current_session(res.name, res.name)
      end
      return open_tab_in_current_session(choice, choice)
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
