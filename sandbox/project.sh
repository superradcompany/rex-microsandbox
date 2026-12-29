#!/bin/sh
# Project launcher run inside a Microsandbox session when `--repo` / `--agent` / `--task` is given.
# Clones the repository, creates branch `<session-name>`, optionally starts `claude` or `codex`,
# and always finishes in an interactive shell so errors or agent exit never close the tab.
set -u

C="$HOME/.config/rex-microsandbox"
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

open_shell() {
  if command -v bash >/dev/null 2>&1; then
    exec bash -l
  fi
  exec sh -l
}

# Only run once per sandbox (atomic move guards against multiple tabs racing).
mv "$C/project.json" "$C/project.started.json" 2>/dev/null || open_shell

if ! command -v jq >/dev/null 2>&1; then
  printf '\n  jq is not installed in this image; skipping project bootstrap.\n\n'
  open_shell
fi

get() { jq -r --arg k "$1" '.[$k] // empty | tostring' "$C/project.started.json"; }
repo=$(get repo)
branch=$(get branch)
agent=$(get agent)
task=$(get task)
trusted=$(get trusted)

fail_to_shell() {
  printf '\n  [rex-msb] %s\n' "$1"
  [ -n "$task" ] && printf '\n  Task:\n  %s\n' "$task"
  printf '\n'
  open_shell
}

if [ -n "$repo" ]; then
  command -v git >/dev/null 2>&1 || fail_to_shell "git is not installed in this image"
  dir="$HOME/${repo#*/}"
  if [ -d "$dir/.git" ]; then
    printf '  Updating %s…\n' "$repo"
    cd "$dir" || fail_to_shell "could not enter $dir"
    GIT_TERMINAL_PROMPT=0 git fetch origin || fail_to_shell "git fetch failed for $repo"
    git checkout -B "$branch" origin/HEAD 2>/dev/null || git checkout -B "$branch" ||
      fail_to_shell "could not switch to branch $branch"
  else
    printf '  Cloning %s…\n' "$repo"
    # Works with Microsandbox host-boundary GITHUB_TOKEN secret injection if configured.
    clone_url="https://github.com/$repo.git"
    if [ -n "${GITHUB_TOKEN:-}" ]; then
      GIT_TERMINAL_PROMPT=0 git -c "http.https://github.com/.extraheader=Authorization: Bearer $GITHUB_TOKEN" \
        clone --filter=blob:none "$clone_url" "$dir" ||
        fail_to_shell "failed to clone $repo (check GITHUB_TOKEN@github.com,api.github.com secret)"
    else
      GIT_TERMINAL_PROMPT=0 git clone --filter=blob:none "$clone_url" "$dir" ||
        fail_to_shell "failed to clone $repo"
    fi
    cd "$dir" || fail_to_shell "could not enter $dir"
    git checkout -B "$branch" || fail_to_shell "could not create branch $branch"
  fi
fi

[ "$agent" = shell ] && open_shell

if [ -f "$C/custom.sh" ] && [ ! -f "$C/custom-done" ]; then
  printf '  Waiting for custom.sh to finish…\n'
  i=0
  while [ ! -f "$C/custom-done" ] && [ "$i" -lt 600 ]; do
    sleep 0.3
    i=$((i + 1))
  done
fi

command -v "$agent" >/dev/null 2>&1 || fail_to_shell "$agent is not installed in this sandbox image"

case "$agent" in
  claude)
    if [ "$trusted" = true ]; then
      f="$HOME/.claude.json"
      [ -s "$f" ] || printf '{}\n' >"$f"
      jq --arg d "$PWD" '.projects[$d].hasTrustDialogAccepted = true' "$f" >"$f.new" && mv "$f.new" "$f"
    fi
    if [ -n "$task" ]; then
      claude -- "$task"
    else
      claude
    fi
    ;;
  codex)
    if [ -n "$task" ]; then
      codex "$task"
    else
      codex
    fi
    ;;
esac

open_shell
