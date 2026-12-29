#!/bin/sh
# Guest bootstrap for rex-microsandbox `rex-host` mode.
# Runs inside the microVM (no systemd or sshd required): installs the precompiled `rex` binary
# (glibc or musl for Alpine) into ~/.local/bin, starts a detached Rex server, and runs custom.sh.
set -eu

C="$HOME/.config/rex-microsandbox"
B="$HOME/.local/bin"
mkdir -p "$C" "$B"
export PATH="$B:/usr/local/bin:/usr/bin:/bin:$PATH"

case "$(uname -m)" in
  x86_64 | amd64) ARCH=amd64 ;;
  aarch64 | arm64) ARCH=arm64 ;;
  *) echo "unsupported guest architecture: $(uname -m)" >&2; exit 1 ;;
esac

# Detect musl libc (Alpine, etc.) so we fetch the matching musl Rex binary instead of glibc.
LIBC=""
if [ -f /etc/alpine-release ] || (command -v ldd >/dev/null 2>&1 && ldd --version 2>&1 | grep -qi musl); then
  LIBC="-musl"
fi

# Optional user setup runs in the background; capture non-zero exit codes even under set -e.
if [ -f "$C/custom.sh" ]; then
  (
    rc=0
    sh "$C/custom.sh" >/tmp/rex-msb-custom.log 2>&1 || rc=$?
    printf '%s\n' "$rc" >"$C/custom-done"
  ) &
fi

# Install Rex if not already baked into the image.
if [ ! -x "$B/rex" ]; then
  command -v curl >/dev/null 2>&1 || { echo "curl is required inside the sandbox for rex-host mode" >&2; exit 1; }
  meta=$(curl -fsSL https://blob.superlogical.com/api/releases/rex/stable)
  target="rex-linux-${ARCH}${LIBC}.tar.gz"
  if command -v jq >/dev/null 2>&1; then
    url=$(printf '%s' "$meta" | jq -r --arg f "$target" '.artifacts[] | select(.filename == $f) | .downloadUrl')
    sha=$(printf '%s' "$meta" | jq -r --arg f "$target" '.artifacts[] | select(.filename == $f) | .sha256')
  else
    # POSIX-only fallback when jq is not installed in a minimal OCI image.
    block=$(printf '%s' "$meta" | tr '{}' '\n\n' | grep "\"filename\"[[:space:]]*:[[:space:]]*\"$target\"" | head -1)
    url=$(printf '%s' "$block" | sed -n 's/.*"downloadUrl"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    sha=$(printf '%s' "$block" | sed -n 's/.*"sha256"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
  fi
  [ -n "$url" ] && [ -n "$sha" ] || { echo "could not resolve Rex release artifact for $target" >&2; exit 1; }
  curl -fsSL -o /tmp/rex.tgz "$url"
  if command -v sha256sum >/dev/null 2>&1; then
    printf '%s  /tmp/rex.tgz\n' "$sha" | sha256sum -c --status
  elif command -v shasum >/dev/null 2>&1; then
    printf '%s  /tmp/rex.tgz\n' "$sha" | shasum -a 256 -c >/dev/null
  fi
  tar -xzf /tmp/rex.tgz -C "$B" rex
  ln -sf "$B/rex" "$B/rex-open"
  rm -f /tmp/rex.tgz
fi

# Start Rex server directly (works on standard OCI images without systemd).
"$B/rex" server start >/dev/null 2>&1
touch "$C/setup-ok"
