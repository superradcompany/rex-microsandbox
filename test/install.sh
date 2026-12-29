#!/bin/sh
# Tests install.sh and install.sh --uninstall against isolated temporary HOME directories.
# Never touches your real ~/.ssh/config or ~/.config/rex/init.lua.
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

REQUIRE='require("rex_microsandbox").setup()'
INCLUDE='Include ~/.config/rex-microsandbox/ssh.d/*.conf'

fail() {
  echo "FAIL ($case): $*" >&2
  exit 1
}

start() {
  case=$1
  home=$tmp/$1/home
  mkdir -p "$home" "$tmp/$1/before"
}

installer() {
  extra=$1
  shift
  env -i HOME="$home" PATH=/usr/bin:/bin:/usr/sbin:/sbin ${extra:+"$extra"} sh "$here/install.sh" "$@"
}

same_as_before() {
  if [ -f "$2" ]; then
    cmp -s "$2" "$3" || fail "$1 is not byte-for-byte identical after uninstall"
  else
    [ ! -s "$3" ] || fail "$1 did not exist before install and is non-empty after uninstall"
  fi
}

roundtrip() {
  extra=$1 init=$2 want=$3 before=$tmp/$case/before
  [ ! -f "$home/.ssh/config" ] || cp "$home/.ssh/config" "$before/ssh_config"
  [ ! -f "$init" ] || cp "$init" "$before/init.lua"

  installer "$extra" >"$tmp/$case/install.out" 2>&1 || fail "install failed: $(tail -3 "$tmp/$case/install.out")"
  [ "$(head -1 "$home/.ssh/config")" = "$INCLUDE" ] || fail "Include line is not first in ssh config"
  [ "$(grep -c -x -F -e "$REQUIRE" "$init" || true)" = "$want" ] || fail "expected $want require line(s) in init.lua"
  [ "$(grep -c rex_microsandbox "$init" || true)" = 1 ] || fail "init.lua should reference rex_microsandbox once"
  [ -f "$(dirname "$init")/rex_microsandbox.lua" ] || fail "rex_microsandbox.lua not copied beside init.lua"
  [ -x "$home/.local/bin/rex-msb" ] || fail "rex-msb symlink missing or not executable"

  cp "$home/.ssh/config" "$tmp/$case/ssh_config.1"
  cp "$init" "$tmp/$case/init.lua.1"
  installer "$extra" >/dev/null 2>&1 || fail "reinstall failed"
  cmp -s "$tmp/$case/ssh_config.1" "$home/.ssh/config" || fail "reinstall modified ssh config"
  cmp -s "$tmp/$case/init.lua.1" "$init" || fail "reinstall modified init.lua"

  installer "$extra" --uninstall >"$tmp/$case/uninstall.out" 2>&1 || fail "uninstall failed"
  same_as_before "ssh config" "$before/ssh_config" "$home/.ssh/config"
  same_as_before "init.lua" "$before/init.lua" "$init"
  if [ -e "$home/.local/share/rex-microsandbox" ] || [ -e "$home/.local/bin/rex-msb" ] ||
    [ -e "$(dirname "$init")/rex_microsandbox.lua" ]; then
    fail "uninstall left files behind"
  fi
  echo "ok ($case)"
}

start blank
roundtrip "" "$home/.config/rex/init.lua" 1

start usual
mkdir -p "$home/.ssh" "$home/.config/rex"
printf 'Host work\n  User me\n\nHost *\n  ServerAliveInterval 30\n' >"$home/.ssh/config"
printf 'rex.bind("cmd+k", "clear")\n' >"$home/.config/rex/init.lua"
roundtrip "" "$home/.config/rex/init.lua" 1

start no-line-end
mkdir -p "$home/.ssh" "$home/.config/rex"
printf '\nHost work\n  User me' >"$home/.ssh/config"
printf 'local x = 1\n-- trailing comment' >"$home/.config/rex/init.lua"
roundtrip "" "$home/.config/rex/init.lua" 1

start own-options
mkdir -p "$home/.config/rex"
printf 'require("rex_microsandbox").setup{ backend = "cloud" }\n' >"$home/.config/rex/init.lua"
roundtrip "" "$home/.config/rex/init.lua" 0
grep -q 'line 1:' "$tmp/$case/uninstall.out" || fail "uninstall did not warn about custom setup line"

start comment-only
mkdir -p "$home/.config/rex"
printf -- '-- require("rex_microsandbox").setup()\n' >"$home/.config/rex/init.lua"
installer "" >/dev/null 2>&1 || fail "install failed"
[ "$(grep -c -x -F -e "$REQUIRE" "$home/.config/rex/init.lua" || true)" = 1 ] || fail "require line not added under comment"
echo "ok ($case)"

start xdg
roundtrip "XDG_CONFIG_HOME=$home/cfg" "$home/cfg/rex/init.lua" 1
[ ! -e "$home/.config/rex" ] || fail "wrote to ~/.config/rex despite XDG_CONFIG_HOME"

start rex-config
roundtrip "REX_CONFIG=$home/custom/my.lua" "$home/custom/my.lua" 1
[ ! -e "$home/.config/rex" ] || fail "wrote to ~/.config/rex despite REX_CONFIG"

# Piped curl | sh install from a tarball, reinstall from installed copy, then uninstall.
start tarball-pipe
tarball="$tmp/repo.tar.gz"
(cd "$here/.." && COPYFILE_DISABLE=1 tar -czf "$tarball" "$(basename "$here")")
env -i HOME="$home" PATH=/usr/bin:/bin:/usr/sbin:/sbin REX_MSB_TARBALL="file://$tarball" \
  sh -s <"$here/install.sh" >"$tmp/$case/install.out" 2>&1 ||
  fail "piped tarball install failed: $(tail -3 "$tmp/$case/install.out")"
[ -x "$home/.local/bin/rex-msb" ] || fail "rex-msb missing after tarball install"
[ -f "$home/.local/share/rex-microsandbox/install.sh" ] || fail "install.sh not copied to share dir"
# Re-running the installed install.sh without --uninstall must stage safely and not destroy its source.
env -i HOME="$home" PATH=/usr/bin:/bin:/usr/sbin:/sbin REX_MSB_TARBALL="file://$tarball" \
  sh "$home/.local/share/rex-microsandbox/install.sh" >"$tmp/$case/reinstall.out" 2>&1 ||
  fail "self-reinstall from share dir failed: $(tail -3 "$tmp/$case/reinstall.out")"
[ -x "$home/.local/bin/rex-msb" ] || fail "rex-msb missing after self-reinstall"
env -i HOME="$home" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
  sh "$home/.local/share/rex-microsandbox/install.sh" --uninstall >/dev/null 2>&1 ||
  fail "uninstall from share dir failed"
[ ! -e "$home/.local/share/rex-microsandbox" ] || fail "share dir left after uninstall"
echo "ok ($case)"
