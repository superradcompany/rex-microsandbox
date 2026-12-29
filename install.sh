#!/bin/sh
# Installs rex-microsandbox for your user account (no sudo required).
#
#   sh install.sh               install or update from this checkout (or remote tarball)
#   sh install.sh --uninstall   remove plugin files and config lines (sandboxes are left intact)
set -eu

REPO_TARBALL=${REX_MSB_TARBALL:-https://github.com/superradcompany/rex-microsandbox/archive/refs/heads/main.tar.gz}
SHARE=${XDG_DATA_HOME:-$HOME/.local/share}/rex-microsandbox
BIN=$HOME/.local/bin
INIT=${REX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/rex/init.lua}
REXDIR=$(dirname "$INIT")
STATE=$HOME/.config/rex-microsandbox
REQUIRE='require("rex_microsandbox").setup()'
INCLUDE='Include ~/.config/rex-microsandbox/ssh.d/*.conf'

REX_APP_BIN="/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
if command -v rex >/dev/null 2>&1; then
  REX_CMD=rex
elif [ -x "$REX_APP_BIN" ]; then
  REX_CMD=$REX_APP_BIN
else
  REX_CMD=""
fi

say() { printf '%s\n' "$*"; }

loads_plugin() {
  [ -f "$INIT" ] && grep -v '^[[:space:]]*--' "$INIT" | grep -q 'require.*rex_microsandbox'
}

# Remove an exact line we added, preserving every other byte (including missing trailing newline).
take_out() {
  [ -f "$1" ] || return 0
  grep -q -x -F -e "$2" "$1" || return 0
  ends=1
  [ -z "$(tail -c 1 "$1")" ] || ends=0
  OURS=$2 awk -v under="$3" -v ends="$ends" '
    $0 == ENVIRON["OURS"] { gap = under; next }
    gap == 1 && $0 == "" { gap = 0; next }
    { gap = 0; printf "%s%s", sep, $0; sep = "\n"; any = 1 }
    END { if (any && ends == 1) printf "\n" }' "$1" >"$1.rex-msb.tmp"
  cat "$1.rex-msb.tmp" >"$1"
  rm -f "$1.rex-msb.tmp"
}

if [ "${1:-}" = "--uninstall" ]; then
  rm -f "$BIN/rex-msb" "$REXDIR/rex_microsandbox.lua"
  rm -rf "${SHARE:?}"
  take_out "$INIT" "$REQUIRE" 0
  take_out "$HOME/.ssh/config" "$INCLUDE" 1
  say "rex-microsandbox removed. Existing sandboxes and state in $STATE were left intact."
  if loads_plugin; then
    say ""
    say "$INIT still loads rex_microsandbox with custom options. Remove that line manually:"
    grep -n 'require.*rex_microsandbox' "$INIT" | sed 's/^/  line /'
  elif [ -n "$REX_CMD" ]; then
    "$REX_CMD" config reload >/dev/null 2>&1 || true
  fi
  exit 0
fi

here=$(cd "$(dirname "$0")" 2>/dev/null && pwd || echo "")
share_real=$(cd "$SHARE" 2>/dev/null && pwd || echo "$SHARE")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Never read from $SHARE when replacing $SHARE: fetch tarball if invoked from the installed copy.
if [ -n "$here" ] && [ "$here" != "$share_real" ] && [ -f "$here/bin/rex-msb" ]; then
  src=$here
else
  command -v curl >/dev/null 2>&1 || { say "curl is required to download rex-microsandbox"; exit 1; }
  curl -fsSL "$REPO_TARBALL" | tar -xz -C "$tmp"
  src=$(find "$tmp" -maxdepth 2 -name rex_microsandbox.lua -exec dirname {} \; | head -1)
  [ -n "$src" ] || { say "downloaded archive did not contain rex-microsandbox"; exit 1; }
fi

# Stage the new install separately before swapping into $SHARE.
stage="$tmp/stage"
mkdir -p "$stage" "$BIN" "$REXDIR" "$STATE/ssh.d" "$(dirname "$SHARE")"
cp -R "$src/bin" "$src/sandbox" "$stage/"
cp "$src/rex_microsandbox.lua" "$stage/rex_microsandbox.lua"
[ -f "$src/install.sh" ] && cp "$src/install.sh" "$stage/install.sh"
chmod +x "$stage/bin/rex-msb" "$stage/sandbox/setup.sh" "$stage/sandbox/project.sh"

rm -rf "${SHARE:?}"
mv "$stage" "$SHARE"
ln -sf "$SHARE/bin/rex-msb" "$BIN/rex-msb"
cp "$SHARE/rex_microsandbox.lua" "$REXDIR/rex_microsandbox.lua"

touch "$INIT"
if ! loads_plugin; then
  if [ ! -s "$INIT" ] || [ -z "$(tail -c 1 "$INIT")" ]; then
    printf '%s\n' "$REQUIRE" >>"$INIT"
  else
    printf '\n%s' "$REQUIRE" >>"$INIT"
  fi
fi

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"
touch "$HOME/.ssh/config"
chmod 600 "$HOME/.ssh/config"
if ! grep -q -F "$INCLUDE" "$HOME/.ssh/config"; then
  if [ -s "$HOME/.ssh/config" ]; then
    { printf '%s\n\n' "$INCLUDE"; cat "$HOME/.ssh/config"; } >"$HOME/.ssh/config.rex-msb.tmp"
  else
    printf '%s\n' "$INCLUDE" >"$HOME/.ssh/config.rex-msb.tmp"
  fi
  cat "$HOME/.ssh/config.rex-msb.tmp" >"$HOME/.ssh/config"
  rm -f "$HOME/.ssh/config.rex-msb.tmp"
fi

pkill -u "$(id -u)" -f "$SHARE/bin/rex-msb-tabs.lua" >/dev/null 2>&1 || true
if [ -n "$REX_CMD" ]; then
  "$REX_CMD" config reload >/dev/null 2>&1 || true
fi

say "rex-microsandbox installed."
case ":$PATH:" in
  *":$BIN:"*) ;;
  *) say "Add $BIN to your PATH to run \`rex-msb\` from your shell." ;;
esac
say ""
"$BIN/rex-msb" doctor || say "Fix any missing prerequisites above, then run: rex-msb new"
