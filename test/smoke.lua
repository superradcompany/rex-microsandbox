-- Scripted smoke test for rex_microsandbox.lua under `rex do`.
--
--   rex do test/smoke.lua plugin=$PWD/rex_microsandbox.lua
--   rex do test/smoke.lua plugin=$PWD/rex_microsandbox.lua cli=/path/to/rex-msb action=sessions

local a = rex.args
assert(a.plugin, "pass plugin=/path/to/rex_microsandbox.lua")

local actions = {}
local real_action = rex.action
rex.action = function(def) actions[def.name] = def end

local picks = {}
for p in tostring(a.picks or ""):gmatch("[^,]+") do picks[#picks + 1] = p end
local asked = {}
rex.ui = rex.ui or {}
rex.ui.pick = function(o)
  local ids = {}
  for _, it in ipairs(o.items or {}) do ids[#ids + 1] = it.id end
  asked[#asked + 1] = { pick = o.title, items = ids }
  local answer = table.remove(picks, 1)
  if answer then return answer end
  return nil, "cancelled"
end
rex.ui.input = function(o)
  asked[#asked + 1] = { input = o.title }
  if a.input ~= nil then return a.input end
  return nil, "cancelled"
end

local queued = {}
rex.client = rex.client or {}
rex.client.queue = function(method, params) queued[#queued + 1] = { method = method, params = params } end

local M = dofile(a.plugin)
M.setup{ cli = a.cli or "rex-msb", backend = a.backend, image = a.image }
rex.action = real_action

for _, n in ipairs({ "msb_new", "msb_sessions", "msb_quick", "msb_modify" }) do
  assert(actions[n], "missing action " .. n)
end
local count = 0
for _ in pairs(actions) do count = count + 1 end
assert(count == 4, "expected 4 actions, got " .. count)

if not a.action then
  print("ok: 4 actions defined")
  return
end

local ok, res = pcall(actions["msb_" .. a.action].run, {}, { name = a.name })
print(rex.json.encode({ ok = ok, answer = res, asked = asked, told_the_app = queued }))
