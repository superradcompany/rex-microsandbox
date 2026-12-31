#!/bin/sh
# End-to-end CLI tests for bin/rex-msb using realistic fake msb 0.8.x, rex, and curl shims.
# Covers local + cloud backends, direct + rex-host modes, profile resolution, failure paths,
# safe Rex session cleanup, Sandboxfile layering, modify, browse, and guest project checks.
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

FAKEBIN="$tmp/bin"
MOCKDB="$tmp/mockdb"
STATE="$tmp/state"
MSBHOME="$tmp/msbhome"
mkdir -p "$FAKEBIN" "$MOCKDB" "$STATE" "$MSBHOME"

# Fake msb 0.8.x supporting --local/--remote, context, create, inspect (no slug), list, start, stop, rm, modify, exec, ssh --name.
cat >"$FAKEBIN/msb" <<'EOF'
#!/bin/bash
set -eu
DB="${MOCKDB:?}"
LOG="$DB/msb.log"

dest=""
while [ $# -gt 0 ]; do
  case "$1" in
    --local) dest=local; shift ;;
    --remote) dest=cloud; shift ;;
    *) break ;;
  esac
done

printf '%s | dest=%s env_backend=%s env_profile=%s\n' "$*" "$dest" "${MSB_BACKEND:-}" "${MSB_PROFILE:-}" >>"$LOG"

cmd=${1:-}
shift || true
case "$cmd" in
  --version)
    echo "msb 0.8.7-mock"
    ;;
  --help)
    echo "Usage: msb [--local|--remote] <COMMAND>"
    ;;
  context)
    kind="${dest:-local}"
    [ -n "${MSB_PROFILE:-}" ] && [ "${MSB_PROFILE}" = prod ] && kind=cloud
    printf '{"kind":"%s","source":"profile"}\n' "$kind"
    ;;
  create)
    image=""
    name=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --name | -n) name=$2; shift ;;
        --file | --cpus | --memory | --idle-timeout | --secret | --volume | --net-rule | --label) shift ;;
        --*) ;;
        *) [ -z "$image" ] && image=$1 ;;
      esac
      shift
    done
    if [ -f "$DB/fail_create" ]; then
      echo "image pull failed: manifest unknown" >&2
      exit 1
    fi
    if [ -f "$DB/slow_create" ]; then
      printf '%s\n' "$$" >"$DB/slow_create.pid"
      jq -n --arg n "$name" --arg i "${image:-from-sandboxfile}" --arg b "${dest:-${MSB_BACKEND:-local}}" \
        '{name: $n, status: "Running", image: $i, backend: $b}' >"$DB/$name.json"
      sleep 30
      exit 0
    fi
    jq -n --arg n "$name" --arg i "${image:-from-sandboxfile}" --arg b "${dest:-${MSB_BACKEND:-local}}" \
      '{name: $n, status: "Running", image: $i, backend: $b}' >"$DB/$name.json"
    ;;
  inspect)
    name=$1
    if [ -f "$DB/fail_inspect" ]; then
      echo "connection refused: control plane unreachable" >&2
      exit 1
    fi
    if [ ! -f "$DB/$name.json" ]; then
      echo "sandbox '$name' not found" >&2
      exit 1
    fi
    cat "$DB/$name.json"
    ;;
  list)
    if [ -f "$DB/fail_list" ]; then
      echo "network error" >&2
      exit 1
    fi
    jq -s '.' "$DB"/*.json 2>/dev/null || echo '[]'
    ;;
  start)
    name=""
    for a in "$@"; do case "$a" in -*) ;; *) name=$a ;; esac; done
    [ -f "$DB/$name.json" ] || { echo "sandbox '$name' not found" >&2; exit 1; }
    jq '.status = "Running"' "$DB/$name.json" >"$DB/$name.json.tmp" && mv "$DB/$name.json.tmp" "$DB/$name.json"
    ;;
  stop)
    name=""
    for a in "$@"; do case "$a" in -*) ;; *) name=$a ;; esac; done
    [ -f "$DB/$name.json" ] || { echo "sandbox '$name' not found" >&2; exit 1; }
    jq '.status = "Stopped"' "$DB/$name.json" >"$DB/$name.json.tmp" && mv "$DB/$name.json.tmp" "$DB/$name.json"
    ;;
  rm)
    name=""
    for a in "$@"; do case "$a" in -*) ;; *) name=$a ;; esac; done
    if [ -f "$DB/fail_rm_profile" ]; then
      echo "profile 'prod' not found" >&2
      exit 1
    fi
    if [ -f "$DB/fail_rm" ]; then
      echo "API error: 503 service unavailable" >&2
      exit 1
    fi
    [ -f "$DB/$name.json" ] || { echo "sandbox '$name' not found" >&2; exit 1; }
    rm -f "$DB/$name.json"
    ;;
  modify)
    if [ -f "$DB/fail_modify" ]; then
      echo "error: cannot modify without a restart" >&2
      exit 1
    fi
    echo '{"modified":true}'
    ;;
  exec)
    if printf '%s' "$*" | grep -q 'base64 -d'; then
      cat >/dev/null || true
    fi
    if [ -f "$DB/has_project" ] && printf '%s' "$*" | grep -q 'test -f .*project\.json'; then
      exit 0
    fi
    if printf '%s' "$*" | grep -q 'test -f .*project\.json'; then
      exit 1
    fi
    if printf '%s' "$*" | grep -q 'project\.sh'; then
      echo "PROJECT-RUN-OK:$*"
    fi
    ;;
  ssh)
    sub=${1:-}
    case "$sub" in
      authorize)
        echo "authorized"
        ;;
      serve)
        echo "SERVE-STDIO-OK:$2"
        ;;
      --name)
        echo "ATTACH-OK:$2"
        ;;
      *)
        echo "ATTACH-POS:$sub"
        ;;
    esac
    ;;
  *)
    echo "unexpected fake msb subcommand: $cmd" >&2
    exit 2
    ;;
esac
EOF
chmod +x "$FAKEBIN/msb"

# Fake curl for testing cloud profile-based slug resolution.
cat >"$FAKEBIN/curl" <<'EOF'
#!/bin/bash
set -eu
for a in "$@"; do
  case "$a" in
    *"/v1/sandboxes/by-name/"*)
      name=${a##*/}
      printf '{"name":"%s","slug":"slug-%s"}\n' "$name" "$name"
      exit 0
      ;;
  esac
done
exit 1
EOF
chmod +x "$FAKEBIN/curl"

# Fake rex for verifying safe mixed-session cleanup.
cat >"$FAKEBIN/rex-mock" <<'EOF'
#!/bin/bash
set -eu
LOG="${MOCKDB:?}/rex.log"
printf '%s\n' "$*" >>"$LOG"
case "${1:-}" in
  api)
    method=${3:-}
    payload=${4:-}
    case "$method" in
      hosts.list) echo '{"hosts":[{"id":"host:h1","label":"mixbox","endpoints":["ssh://mixbox.msb"]}]}' ;;
      session.list)
        if [ -f "$MOCKDB/rex_sessions_json" ]; then
          cat "$MOCKDB/rex_sessions_json"
        else
          echo '{"sessions":[{"session_id":"session:s1","label":"▪ mixbox"},{"session_id":"session:unrelated","label":"mixbox"}]}'
        fi
        ;;
      session.create)
        echo '{"session_id":"session:boot1","initial_windows":[{"window_id":"w:boot1","block_ids":["b:boot1"],"revision":1}]}'
        ;;
      session.list_blocks)
        if [ -f "$MOCKDB/rex_malformed" ]; then
          echo "not-json"
        elif printf '%s' "$payload" | grep -q 'session:s1'; then
          echo '{"blocks":[{"block_id":"b:owned","label":"mixbox","host":null},{"block_id":"b:samelabel","label":"mixbox","host":null},{"block_id":"b:user","label":"vim","host":null}]}'
        else
          echo '{"blocks":[{"block_id":"b:other","label":"zsh","host":null}]}'
        fi
        ;;
      session.new_window)
        echo '{"window_id":"w:2","block_ids":["b:reopened"]}'
        ;;
      block.close | hosts.remove) echo '{}' ;;
    esac
    ;;
  kill)
    echo "KILLED:$2" >>"$LOG"
    ;;
esac
EOF
chmod +x "$FAKEBIN/rex-mock"

run_cli() {
  PATH="$FAKEBIN:$PATH" MOCKDB="$MOCKDB" REX_MSB_HOME="$STATE" REX_MSB_MSB="$FAKEBIN/msb" \
    REX_MSB_MSB_HOME="$MSBHOME" REX_MSB_REX=none bash "$here/bin/rex-msb" "$@"
}

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# 1. Secret validation rejects inline values and accepts msb 0.8+ options syntax
if run_cli new bad-sec --secret "GITHUB_TOKEN=ghp_leak@api.github.com" >/dev/null 2>&1; then
  fail "inline secret value was not rejected"
fi
echo "ok (secret-validation)"

# 2. Local direct lifecycle + MSB_BACKEND env isolation + subcommand-named sandbox (`serve`)
MSB_BACKEND=cloud run_cli new serve --image ubuntu --cpus 2 --memory 2G --idle 20 \
  --secret "GITHUB_TOKEN:headers=Authorization@api.github.com" --json >/dev/null
grep -q -- 'create ubuntu --name serve.*| dest=local env_backend= env_profile=' "$MOCKDB/msb.log" ||
  fail "local create did not clear parent MSB_BACKEND or pass --local"
[ "$(run_cli attach serve)" = "ATTACH-OK:serve" ] || fail "attach did not use msb ssh --name serve"

run_cli sleep serve >/dev/null
[ "$(run_cli state serve)" = "asleep" ] || fail "expected serve asleep"
if run_cli connect serve >/dev/null 2>&1; then
  fail "connect should refuse asleep sandbox"
fi
run_cli wake serve --json | jq -e '.state == "awake" and .was == "asleep"' >/dev/null || fail "wake failed"
[ "$(run_cli connect serve)" = "SERVE-STDIO-OK:serve" ] || fail "connect did not invoke msb ssh serve --stdio"

# 3. Failed delete MUST keep metadata and fail; transient inspect error -> unknown (not gone)
: >"$MOCKDB/fail_rm"
if run_cli delete serve --yes >/dev/null 2>&1; then
  fail "delete succeeded despite msb rm error"
fi
[ -f "$STATE/sessions/serve.json" ] || fail "delete removed local metadata when msb rm failed"
rm -f "$MOCKDB/fail_rm"

# Missing profile error must NOT be treated as sandbox absence!
: >"$MOCKDB/fail_rm_profile"
if run_cli delete serve --yes >/dev/null 2>&1; then
  fail "delete treated missing profile error as sandbox absence"
fi
[ -f "$STATE/sessions/serve.json" ] || fail "delete removed local metadata on missing profile error"
rm -f "$MOCKDB/fail_rm_profile"

: >"$MOCKDB/fail_inspect"
[ "$(run_cli state serve)" = "unknown" ] || fail "transient inspect failure should report unknown, not gone"
if wake_err=$(run_cli wake serve 2>&1); then
  fail "wake should fail when state is unknown"
fi
printf '%s' "$wake_err" | grep -qi 'delete' && fail "wake on unknown error should not recommend delete: $wake_err"
printf '%s' "$wake_err" | grep -q 'connection refused' || fail "wake lost LAST_ERR details: $wake_err"
rm -f "$MOCKDB/fail_inspect"

# --force-local removes local metadata without invoking msb rm
rm_before=$(grep -c '^rm ' "$MOCKDB/msb.log" 2>/dev/null || true)
run_cli delete serve --yes --force-local >/dev/null
rm_after=$(grep -c '^rm ' "$MOCKDB/msb.log" 2>/dev/null || true)
[ "$rm_before" = "$rm_after" ] || fail "--force-local invoked msb rm"
[ ! -f "$STATE/sessions/serve.json" ] || fail "session file left after --force-local delete"
rm -f "$MOCKDB/serve.json"
echo "ok (local-lifecycle-and-failure-paths)"

# 4. Safe Rex cleanup: closes ONLY exact owned block_id (not same-label user block), never kills mixed/malformed sessions
jq -n '{name:"mixbox",backend:"local",profile:"",mode:"direct",image:"ubuntu",slug:"",user:"root",rex_session_id:"session:s1",rex_host_id:"host:h1",rex_block_ids:["b:owned"],created:"2026-12-29T00:00:00Z"}' \
  >"$STATE/sessions/mixbox.json"
jq -n '{name:"mixbox",status:"Running",image:"ubuntu"}' >"$MOCKDB/mixbox.json"
PATH="$FAKEBIN:$PATH" MOCKDB="$MOCKDB" REX_MSB_HOME="$STATE" REX_MSB_MSB="$FAKEBIN/msb" \
  REX_MSB_MSB_HOME="$MSBHOME" REX_MSB_REX="$FAKEBIN/rex-mock" bash "$here/bin/rex-msb" delete mixbox --yes >/dev/null
grep -q 'KILLED:' "$MOCKDB/rex.log" && fail "rex_forget_session killed a mixed/unrelated Rex session"
grep -q 'block.close {"session_id":"session:s1","block_id":"b:owned"}' "$MOCKDB/rex.log" ||
  fail "rex_forget_session did not close owned block"
grep -q 'b:samelabel' "$MOCKDB/rex.log" && fail "rex_forget_session closed unrelated block matching label"
echo "ok (safe-rex-cleanup)"

# 4b. Direct-session reopening opens a new window when persisted sandbox block is gone despite unrelated blocks
jq -n '{name:"reopenbox",backend:"local",profile:"",mode:"direct",image:"ubuntu",slug:"",user:"root",rex_session_id:"session:s1",rex_host_id:"",rex_block_ids:["b:closed"],created:"2026-12-29T00:00:00Z"}' \
  >"$STATE/sessions/reopenbox.json"
jq -n '{name:"reopenbox",status:"Running",image:"ubuntu"}' >"$MOCKDB/reopenbox.json"
: >"$MOCKDB/rex.log"
PATH="$FAKEBIN:$PATH" MOCKDB="$MOCKDB" REX_MSB_HOME="$STATE" REX_MSB_MSB="$FAKEBIN/msb" \
  REX_MSB_MSB_HOME="$MSBHOME" REX_MSB_REX="$FAKEBIN/rex-mock" bash "$here/bin/rex-msb" wake reopenbox --json >/dev/null
grep -q 'session.new_window' "$MOCKDB/rex.log" || fail "wake did not reopen closed sandbox block in existing session"
run_cli delete reopenbox --yes --force-local >/dev/null
rm -f "$MOCKDB/reopenbox.json"
echo "ok (direct-session-reopen)"

# 5. Profile-only cloud auth (MSB_CONFIG_PATH honored) + explicit --backend local ignores saved cloud PROFILE
ALT_CFG="$tmp/custom-msb-config.json"
cat >"$ALT_CFG" <<'EOF'
{
  "profiles": {
    "prod": {
      "backend": "cloud",
      "url": "https://api.microsandbox.dev",
      "api_key_ref": "env:TEST_CLOUD_TOKEN"
    }
  }
}
EOF
MSB_CONFIG_PATH="$ALT_CFG" run_cli backends --json | jq -e '.cloud_ready == true and (.profiles | length) == 1' >/dev/null ||
  fail "backends did not honor MSB_CONFIG_PATH"
out=$(MSB_CONFIG_PATH="$ALT_CFG" TEST_CLOUD_TOKEN=msb_test_123 run_cli new cloudhost --profile prod --mode rex-host --image python --json)
printf '%s' "$out" | jq -e '.backend == "cloud" and .slug == "slug-cloudhost"' >/dev/null ||
  fail "profile-only cloud rex-host failed: $out"
grep -q 'User slug-cloudhost' "$STATE/ssh.d/cloudhost.conf" || fail "cloud slug missing from ssh config"
run_cli delete cloudhost --yes >/dev/null

# Explicit --backend local MUST NOT inherit saved cloud PROFILE
out=$(REX_MSB_PROFILE=prod MSB_CONFIG_PATH="$ALT_CFG" run_cli new localoverride --backend local --image alpine --json)
printf '%s' "$out" | jq -e '.backend == "local"' >/dev/null || fail "explicit --backend local was overridden by PROFILE: $out"
grep -q -- 'create alpine --name localoverride.*| dest=local env_backend= env_profile=' "$MOCKDB/msb.log" ||
  fail "explicit --backend local inherited PROFILE"
run_cli delete localoverride --yes >/dev/null

# Cloud direct mode runs pending project.sh launcher too
out=$(MSB_CONFIG_PATH="$ALT_CFG" TEST_CLOUD_TOKEN=msb_test_123 run_cli new cloudproj --profile prod --image python --json)
: >"$MOCKDB/has_project"
attach_out=$(MSB_CONFIG_PATH="$ALT_CFG" run_cli attach cloudproj)
rm -f "$MOCKDB/has_project"
printf '%s' "$attach_out" | grep -q 'PROJECT-RUN-OK:' || fail "cloud direct attach skipped project.sh: $attach_out"
run_cli delete cloudproj --yes >/dev/null
echo "ok (cloud-profile-and-project)"

# 6. Sandboxfile (--file) layering + --msb-arg forwarding
printf 'image: ubuntu\n' >"$tmp/Sandboxfile"
printf 'memory: 2G\n' >"$tmp/override.yaml"
if run_cli new bad-file --file "$tmp/does-not-exist" >/dev/null 2>&1; then
  fail "missing Sandboxfile should fail"
fi
run_cli new sfbox --file "$tmp/Sandboxfile" --file "$tmp/override.yaml" --msb-arg --trust-host-cas --json >/dev/null
grep -q -- "create --file $tmp/Sandboxfile --file $tmp/override.yaml --name sfbox" "$MOCKDB/msb.log" ||
  fail "expected layered --file flags without default positional image"
grep -q -- '--trust-host-cas' "$MOCKDB/msb.log" || fail "--msb-arg not forwarded"
run_cli delete sfbox --yes >/dev/null
echo "ok (sandboxfile-and-extra-args)"

# 7. Runtime modify + browse streaming + truncation limit
run_cli new modbox --image ubuntu --json >/dev/null
if run_cli modify modbox --secret "TOKEN=leaked@api.example.com" >/dev/null 2>&1; then
  fail "modify must reject inline secret values"
fi
run_cli modify modbox --secret "GITHUB_TOKEN@api.github.com" >/dev/null
grep -q -- 'modify modbox --secret GITHUB_TOKEN@api.github.com' "$MOCKDB/msb.log" || fail "modify --secret not forwarded"
run_cli modify modbox --mount "$tmp:/workspace/tmp:ro" --restart >/dev/null
grep -q -- "modify modbox --volume $tmp:/workspace/tmp:ro --restart" "$MOCKDB/msb.log" || fail "modify --mount not forwarded"
run_cli inspect modbox --json | jq -e '.name == "modbox"' >/dev/null || fail "inspect --json failed"
run_cli delete modbox --yes >/dev/null

mkdir -p "$tmp/browse-root/sub-a" "$tmp/browse-root/sub-b" "$tmp/browse-root/sub-c"
printf 'x\n' >"$tmp/browse-root/Sandboxfile"
b_lim=$(run_cli browse "$tmp/browse-root" --limit 2)
printf '%s' "$b_lim" | jq -e '.truncated == true and .total == 3 and (.entries | length) == 2' >/dev/null ||
  fail "browse --limit unexpected: $b_lim"
b_files=$(run_cli browse "$tmp/browse-root" --files)
printf '%s' "$b_files" | jq -e '(.entries | length) == 4 and (.entries[3].name == "Sandboxfile")' >/dev/null ||
  fail "browse --files unexpected: $b_files"
echo "ok (modify-and-browse)"

# 8. project.sh preserves project.json when jq is absent
pdir="$tmp/proj-home"
mkdir -p "$pdir/.config/rex-microsandbox"
printf '{"repo":"acme/api","branch":"fix","agent":"shell","task":"","trusted":false}\n' >"$pdir/.config/rex-microsandbox/project.json"
no_jq_bin="$tmp/no-jq-bin"
mkdir -p "$no_jq_bin"
printf '#!/bin/sh\nexit 0\n' >"$no_jq_bin/bash"
chmod +x "$no_jq_bin/bash"
HOME="$pdir" PATH="$no_jq_bin" /bin/sh "$here/sandbox/project.sh" </dev/null >/dev/null 2>&1 || true
[ -f "$pdir/.config/rex-microsandbox/project.json" ] || fail "project.sh consumed project.json despite missing jq"
echo "ok (project-prereq-guard)"

# 9. --in-terminal opens Rex immediately, shows starting state, then bootstrap creates & attaches (and re-attaches on restart)
: >"$MOCKDB/rex.log"
: >"$MOCKDB/msb.log"
printf '{"sessions":[{"session_id":"session:boot1","label":"▪ termbox"}]}\n' >"$MOCKDB/rex_sessions_json"
term_out=$(PATH="$FAKEBIN:$PATH" MOCKDB="$MOCKDB" REX_MSB_HOME="$STATE" REX_MSB_MSB="$FAKEBIN/msb" \
  REX_MSB_MSB_HOME="$MSBHOME" REX_MSB_REX="$FAKEBIN/rex-mock" \
  bash "$here/bin/rex-msb" new termbox --image python --in-terminal --json)
printf '%s' "$term_out" | jq -e '.name == "termbox" and .creating == true and .session_id == "session:boot1"' >/dev/null ||
  fail "--in-terminal did not return immediate creating session: $term_out"
grep -q '^create ' "$MOCKDB/msb.log" && fail "--in-terminal ran msb create synchronously instead of deferring to bootstrap"
grep -q 'session.create .*"window_label":"Starting termbox".*"bootstrap","termbox"' "$MOCKDB/rex.log" ||
  fail "--in-terminal did not open Rex bootstrap session"
[ -f "$STATE/sessions/termbox.pending.json" ] || fail "--in-terminal did not write pending.json"
run_cli list --json | jq -e 'map(select(.name == "termbox" and .state == "starting")) | length == 1' >/dev/null ||
  fail "list did not report pending sandbox as starting"
wake_starting=$(PATH="$FAKEBIN:$PATH" MOCKDB="$MOCKDB" REX_MSB_HOME="$STATE" REX_MSB_MSB="$FAKEBIN/msb" \
  REX_MSB_MSB_HOME="$MSBHOME" REX_MSB_REX="$FAKEBIN/rex-mock" \
  bash "$here/bin/rex-msb" open termbox --json)
printf '%s' "$wake_starting" | jq -e '.state == "starting" and .session_id == "session:boot1"' >/dev/null ||
  fail "open while starting did not return existing bootstrap session: $wake_starting"
boot_out=$(run_cli bootstrap termbox)
[ "$boot_out" = "ATTACH-OK:termbox" ] || fail "bootstrap did not create and attach: $boot_out"
[ ! -f "$STATE/sessions/termbox.pending.json" ] || fail "bootstrap left pending.json behind"
jq -e '.rex_session_id == "session:boot1" and (.rex_block_ids | index("b:boot1") != null) and (.creating // false) == false' \
  "$STATE/sessions/termbox.json" >/dev/null || fail "bootstrap lost Rex session/block IDs or creating flag"
# Simulating Rex terminal restart: re-running bootstrap after completion attaches directly without recreating.
creates_before=$(grep -c '^create ' "$MOCKDB/msb.log" || true)
reattach_out=$(run_cli bootstrap termbox)
creates_after=$(grep -c '^create ' "$MOCKDB/msb.log" || true)
[ "$reattach_out" = "ATTACH-OK:termbox" ] || fail "bootstrap re-attach failed: $reattach_out"
[ "$creates_before" = "$creates_after" ] || fail "bootstrap re-ran msb create after completion"
run_cli delete termbox --yes >/dev/null
rm -f "$MOCKDB/rex_sessions_json"
echo "ok (in-terminal-and-bootstrap)"

# 10. --prepare resolves relative Sandboxfile + bind mount paths before bootstrap runs from another cwd, preserving named volumes
rel_dir="$tmp/rel-work"
mkdir -p "$rel_dir/src"
printf 'image: ubuntu\n' >"$rel_dir/Sandboxfile"
: >"$MOCKDB/msb.log"
(cd "$rel_dir" && run_cli new relbox --file Sandboxfile --mount ./src:/workspace/src:ro --mount myvol:/data --msb-arg --trust-host-cas --prepare --json) |
  jq -e '.name == "relbox" and .creating == true' >/dev/null || fail "--prepare failed"
[ -f "$STATE/sessions/relbox.pending.json" ] || fail "--prepare did not write pending.json"
boot_rel=$(cd / && run_cli bootstrap relbox)
[ "$boot_rel" = "ATTACH-OK:relbox" ] || fail "bootstrap from / failed: $boot_rel"
grep -q -- "create --file $rel_dir/Sandboxfile --name relbox" "$MOCKDB/msb.log" ||
  fail "bootstrap did not pass absolutized Sandboxfile path"
grep -q -- "--volume $rel_dir/src:/workspace/src:ro --volume myvol:/data" "$MOCKDB/msb.log" ||
  fail "bootstrap did not preserve absolutized bind mount + named volume"
grep -q -- "--trust-host-cas" "$MOCKDB/msb.log" || fail "bootstrap dropped dash-prefixed --msb-arg"
run_cli delete relbox --yes >/dev/null
echo "ok (prepare-relative-paths)"

# 11. Pre-existing untracked sandbox fails fast before opening Rex and is NEVER deleted
jq -n '{name:"dupebox",status:"Stopped",image:"python",backend:"local"}' >"$MOCKDB/dupebox.json"
: >"$MOCKDB/rex.log"
if dupe_err=$(PATH="$FAKEBIN:$PATH" MOCKDB="$MOCKDB" REX_MSB_HOME="$STATE" REX_MSB_MSB="$FAKEBIN/msb" \
  REX_MSB_MSB_HOME="$MSBHOME" REX_MSB_REX="$FAKEBIN/rex-mock" \
  bash "$here/bin/rex-msb" new dupebox --image python --in-terminal --json 2>&1); then
  fail "new succeeded despite pre-existing untracked sandbox"
fi
printf '%s' "$dupe_err" | grep -q 'already exists' || fail "unexpected collision error: $dupe_err"
[ ! -s "$MOCKDB/rex.log" ] || fail "collision opened a Rex session before failing"
[ -f "$MOCKDB/dupebox.json" ] || fail "collision deleted pre-existing untracked sandbox"
rm -f "$MOCKDB/dupebox.json"
echo "ok (untracked-collision-guard)"

# 12. Interrupted msb create kills child msb and cleans up half-created sandbox (zero orphans)
: >"$MOCKDB/slow_create"
rm -f "$MOCKDB/slow_create.pid"
PATH="$FAKEBIN:$PATH" MOCKDB="$MOCKDB" REX_MSB_HOME="$STATE" REX_MSB_MSB="$FAKEBIN/msb" \
  REX_MSB_MSB_HOME="$MSBHOME" REX_MSB_REX=none \
  bash "$here/bin/rex-msb" new slowbox --image python --json >/dev/null 2>&1 &
new_pid=$!
i=0
while [ ! -f "$MOCKDB/slow_create.pid" ] && [ "$i" -lt 50 ]; do
  sleep 0.1
  i=$((i + 1))
done
[ -f "$MOCKDB/slow_create.pid" ] || fail "fake msb slow_create never started"
child_msb_pid=$(cat "$MOCKDB/slow_create.pid")
kill -TERM "$new_pid"
wait "$new_pid" 2>/dev/null || true
rm -f "$MOCKDB/slow_create" "$MOCKDB/slow_create.pid"
if kill -0 "$child_msb_pid" 2>/dev/null; then
  kill -KILL "$child_msb_pid" 2>/dev/null || true
  fail "interrupted rex-msb left child msb process alive"
fi
[ ! -f "$MOCKDB/slowbox.json" ] || fail "interrupted rex-msb left orphaned sandbox in msb"
[ ! -f "$STATE/sessions/slowbox.json" ] || fail "interrupted rex-msb left session file behind"
echo "ok (signal-cleanup-no-orphans)"

# 13. Failed msb create inside bootstrap cleans up pending state and lock cleanly
run_cli new failbox --image ubuntu --prepare --json >/dev/null
: >"$MOCKDB/fail_create"
if run_cli bootstrap failbox >/dev/null 2>&1; then
  rm -f "$MOCKDB/fail_create"
  fail "bootstrap succeeded despite msb create failure"
fi
rm -f "$MOCKDB/fail_create"
[ ! -f "$STATE/sessions/failbox.json" ] || fail "failed bootstrap left session file"
[ ! -f "$STATE/sessions/failbox.pending.json" ] || fail "failed bootstrap left pending.json"
[ ! -d "$STATE/sessions/failbox.creating.lock" ] || fail "failed bootstrap left lock dir"
echo "ok (bootstrap-failure-cleanup)"

# 14. modify propagates non-zero exit code + --in-terminal open wakes direct sandboxes non-blockingly
run_cli new wakebox --image alpine --json >/dev/null
: >"$MOCKDB/fail_modify"
if run_cli modify wakebox --secret "GITHUB_TOKEN@api.github.com" >/dev/null 2>&1; then
  rm -f "$MOCKDB/fail_modify"
  fail "modify swallowed non-zero exit code from msb modify"
fi
rm -f "$MOCKDB/fail_modify"
jq '.status = "Stopped"' "$MOCKDB/wakebox.json" >"$MOCKDB/wakebox.json.tmp" && mv "$MOCKDB/wakebox.json.tmp" "$MOCKDB/wakebox.json"
: >"$MOCKDB/msb.log"
wake_out=$(PATH="$FAKEBIN:$PATH" MOCKDB="$MOCKDB" REX_MSB_HOME="$STATE" REX_MSB_MSB="$FAKEBIN/msb" \
  REX_MSB_MSB_HOME="$MSBHOME" REX_MSB_REX="$FAKEBIN/rex-mock" bash "$here/bin/rex-msb" open wakebox --in-terminal --json)
printf '%s' "$wake_out" | jq -e '.state == "waking" and (.session_id | length) > 0' >/dev/null ||
  fail "--in-terminal open did not return waking session immediately: $wake_out"
grep -q '^start ' "$MOCKDB/msb.log" && fail "--in-terminal open blocked on msb start instead of delegating to attach"
run_cli delete wakebox --yes >/dev/null
echo "ok (modify-rc-and-nonblocking-wake)"
