#!/bin/sh
# Verifies rex_microsandbox.lua loads cleanly under Rex with all option combinations,
# all action args are optional (so Rex lists every action in its command palette),
# and bin/rex-msb-tabs.lua compiles under Rex's Lua runtime.
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
rex=${REX:-rex}
if ! command -v "$rex" >/dev/null 2>&1; then
  rex="/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
fi
[ -x "$rex" ] || command -v "$rex" >/dev/null 2>&1 || { echo "FAIL: rex CLI not found" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$here/rex_microsandbox.lua" "$tmp/rex_microsandbox.lua"

check() {
  label=$1 opts=$2 name_pat=$3 title_pat=$4 want_bindings=$5
  cat >"$tmp/init.lua" <<EOF
local real = rex.action
rex.action = function(def)
  assert(def.name:match("$name_pat"), "bad action name: " .. def.name)
  assert(def.title:match("$title_pat"), "bad action title: " .. def.title)
  for k, v in pairs(def.args or {}) do
    assert(type(v) ~= "string" or v:sub(-1) == "?", def.name .. " requires arg " .. k)
  end
  return real(def)
end
require("rex_microsandbox").setup{ $opts }
rex.action = real
EOF
  out=$("$rex" config check "$tmp/init.lua" 2>&1) || { echo "$out"; echo "FAIL ($label)" >&2; exit 1; }
  echo "$out" | grep -q '^actions: 4$' || { echo "$out"; echo "FAIL ($label): expected 4 actions" >&2; exit 1; }
  echo "$out" | grep -q "^bindings: $want_bindings\$" || { echo "$out"; echo "FAIL ($label): expected $want_bindings bindings" >&2; exit 1; }
  echo "ok ($label): 4 actions, $want_bindings bindings"
}

check default '' '^msb_[a-z]+$' '^Microsandbox: ' 0
check keys 'keys = { new = "cmd+shift+m", sessions = "cmd+shift+b", quick = "cmd+shift+q", modify = "cmd+shift+e" }' '^msb_[a-z]+$' '^Microsandbox: ' 4
check label 'label = "Work Mac"' '^msb_work_mac_[a-z]+$' '^Microsandbox %(Work Mac%): ' 0
check options 'backend = "cloud", mode = "rex-host", image = "python", cpus = 2, memory = "2G", idle_minutes = 30, secrets = { "GITHUB_TOKEN@api.github.com" }' '^msb_[a-z]+$' '^Microsandbox: ' 0
check sandboxfile 'sandboxfile = { "Sandboxfile", "override.yaml" }, extra_args = { "--trust-host-cas" }, presets = { { id = "dev", title = "Dev", sandboxfile = "Sandboxfile" } }' '^msb_[a-z]+$' '^Microsandbox: ' 0

printf 'assert(loadfile("%s"))\n' "$here/bin/rex-msb-tabs.lua" >"$tmp/tabs.lua"
out=$("$rex" config check "$tmp/tabs.lua" 2>&1) || { echo "$out"; echo "FAIL (tabs): bin/rex-msb-tabs.lua did not compile" >&2; exit 1; }
echo "ok (tabs): bin/rex-msb-tabs.lua compiles"
