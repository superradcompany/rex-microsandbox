-- rex-msb-tabs.lua: route every new tab/split opened inside a Microsandbox Rex session
-- into that session's microVM (both direct mode and rex-host mode on Rex 1.1+).
--
-- Started automatically by rex_microsandbox.lua via `rex-msb tabs --start`.
-- Exits cleanly once no Microsandbox sessions remain open for two consecutive minutes.

local SHELL = "com.superlogical.terminal.shell"
local STATE = rex.args.state or ""
local SELF = rex.args.self or "rex-msb"
local ICON = rex.args.icon or ""
local ENV = {}
if rex.args.env and rex.args.env ~= "" then
  local ok, t = pcall(rex.json.decode, rex.args.env)
  if ok and type(t) == "table" then ENV = t end
end

local function read_session_meta(name)
  local f = io.open(STATE .. "/sessions/" .. name .. ".json", "r")
  if not f then return nil end
  local raw = f:read("*a")
  f:close()
  local ok, meta = pcall(rex.json.decode, raw or "")
  if ok and type(meta) == "table" then return meta end
  return nil
end

local function sandbox_hosts()
  local found = {}
  local hosts = rex.call("hosts.list", {})
  for _, h in ipairs(hosts and hosts.hosts or {}) do
    for _, e in ipairs(h.endpoints or {}) do
      if type(e) == "string" and e:find("^ssh://[^/]*%.msb") then
        found[h.label] = h.id
      end
    end
  end
  return found
end

local function plain(label)
  label = tostring(label or "")
  if ICON ~= "" and label:sub(1, #ICON + 1) == ICON .. " " then
    return (label:sub(#ICON + 2):gsub("^%s+", ""))
  end
  return (label:gsub("^[\128-\255]+%s+", ""))
end

local function session_label(session_id)
  local list = rex.call("session.list", {})
  for _, s in ipairs(list and list.sessions or {}) do
    if s.session_id == session_id then return plain(s.label) end
  end
end

local function refused_lately(name)
  local f = io.open(STATE .. "/sessions/" .. name .. ".refused", "r")
  if not f then return false end
  local at = tonumber(f:read("*l") or "")
  f:close()
  return at ~= nil and os.time() - at < 60
end

local function awake(name)
  if refused_lately(name) then return false end
  local r = rex.exec({ SELF, "state", name }, { env = ENV, timeout = 10 })
  return r ~= nil and r.ok and r.stdout:match("^awake") ~= nil
end

local function replace(session_id, block_id, layout, name)
  local res, err
  local t0 = os.time()
  while true do
    res, err = rex.call("session.new_split", {
      session_id = session_id,
      anchor_id = block_id,
      direction = "horizontal",
      side = "after",
      focus = true,
      layout = layout,
    })
    if res then break end
    local e = tostring(err)
    if not (e:find("not been reached") or e:find("not placed") or e:find("not in a window")) then break end
    if os.time() - t0 >= 4 or (name and refused_lately(name)) then break end
    rex.sleep(0.1)
  end
  if not res then return false, err end
  rex.call("block.close", { session_id = session_id, block_id = block_id })
  local new = res.block_ids and res.block_ids[1]
  if new then rex.call("session.focus_block", { session_id = session_id, block_id = new }) end
  return true
end

local function attach_tab(name)
  return {
    block = {
      flavor = SHELL,
      label = name,
      options = {
        shell = "none",
        command = { SELF, "attach", name },
        env = ENV,
      },
    },
  }
end

local function waking_tab(name)
  return {
    block = {
      flavor = SHELL,
      label = "Waking " .. name,
      options = {
        shell = "none",
        command = { SELF, "wake", name, "--here" },
        env = ENV,
      },
    },
  }
end

rex.on("block_created", function(ctx, ev)
  if ev.host or ev.flavor ~= SHELL then return end
  if ev.label and (ev.label:find("^Starting ") or ev.label:find("^Waking ") or ev.label:find("^Asleep ")) then
    return
  end
  local name = session_label(ctx.session_id)
  if not name then return end
  -- Skip blocks already launched by rex-msb attach.
  if ev.label == name then return end
  local meta = read_session_meta(name)
  if not meta then return end

  if meta.mode == "rex-host" then
    local host_id = sandbox_hosts()[name]
    if not host_id then return end
    if awake(name) then
      local ok = replace(ctx.session_id, ev.block_id, { block = { flavor = SHELL, host = host_id } }, name)
      if ok then return end
    end
    replace(ctx.session_id, ev.block_id, waking_tab(name))
  else
    -- Direct mode: route new local tabs directly into `rex-msb attach <name>`.
    replace(ctx.session_id, ev.block_id, attach_tab(name))
  end
end)

local told = {}

local function sandbox_of(session_id)
  local name = session_label(session_id)
  local host_id = name and sandbox_hosts()[name]
  if not host_id then return end
  local list = rex.call("session.list_blocks", { session_id = session_id })
  return name, host_id, list and list.blocks or {}
end

local function fell_asleep(session_id)
  if told[session_id] then return end
  local name, host_id, blocks = sandbox_of(session_id)
  if not name then return end
  local has_unavailable = false
  for _, b in ipairs(blocks) do
    if b.label == "Asleep " .. name then told[session_id] = true return end
    if b.host == host_id and b.availability and b.availability.state == "unavailable" then
      has_unavailable = true
    end
  end
  if not has_unavailable then return end
  told[session_id] = true
  local r = rex.exec({ SELF, "state", name }, { env = ENV, timeout = 10 })
  if not (r and r.ok and r.stdout:match("^asleep")) then told[session_id] = nil return end
  local res = rex.call("session.new_window", {
    session_id = session_id,
    focus = true,
    layout = {
      block = {
        flavor = SHELL,
        label = "Asleep " .. name,
        options = { shell = "none", command = { SELF, "asleep", name }, env = ENV },
      },
    },
  })
  if not res then told[session_id] = nil end
end

local function came_back(session_id, block_id)
  local name, host_id, blocks = sandbox_of(session_id)
  if not name then return end
  told[session_id] = nil
  local back = false
  for _, b in ipairs(blocks) do
    if b.block_id == block_id and b.host == host_id then back = true end
  end
  if not back then return end
  for _, b in ipairs(blocks) do
    if b.label == "Asleep " .. name then
      rex.call("session.focus_block", { session_id = session_id, block_id = block_id })
      rex.call("block.close", { session_id = session_id, block_id = b.block_id })
    end
  end
end

rex.on("block_availability_changed", function(ctx, ev)
  if ev.availability and ev.availability.state == "unavailable" then
    fell_asleep(ctx.session_id)
  else
    came_back(ctx.session_id, ev.block_id)
  end
end)

local empty = 0
rex.every(60, function()
  local hosts = sandbox_hosts()
  local list = rex.call("session.list", {})
  local any = false
  for _, s in ipairs(list and list.sessions or {}) do
    local name = plain(s.label)
    if hosts[name] or read_session_meta(name) then
      any = true
      if hosts[name] then fell_asleep(s.session_id) end
    end
  end
  if any then empty = 0 return end
  empty = empty + 1
  if empty >= 2 then rex.stop(0) end
end)
