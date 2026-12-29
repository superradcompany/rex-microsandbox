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
    if [ -f "$DB/fail_rm" ]; then
      echo "API error: 503 service unavailable" >&2
      exit 1
    fi
    [ -f "$DB/$name.json" ] || { echo "sandbox '$name' not found" >&2; exit 1; }
    rm -f "$DB/$name.json"
    ;;
  modify)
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
      session.list) echo '{"sessions":[{"session_id":"session:s1","label":"▪ mixbox"},{"session_id":"session:unrelated","label":"mixbox"}]}' ;;
      session.list_blocks)
        if printf '%s' "$payload" | grep -q 'session:s1'; then
          echo '{"blocks":[{"block_id":"b:owned","label":"mixbox","host":null},{"block_id":"b:user","label":"vim","host":null}]}'
        else
          echo '{"blocks":[{"block_id":"b:other","label":"zsh","host":null}]}'
        fi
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

: >"$MOCKDB/fail_inspect"
[ "$(run_cli state serve)" = "unknown" ] || fail "transient inspect failure should report unknown, not gone"
if wake_err=$(run_cli wake serve 2>&1); then
  fail "wake should fail when state is unknown"
fi
printf '%s' "$wake_err" | grep -qi 'delete' && fail "wake on unknown error should not recommend delete: $wake_err"
rm -f "$MOCKDB/fail_inspect"

run_cli delete serve --yes >/dev/null
[ ! -f "$STATE/sessions/serve.json" ] || fail "session file left after delete"
echo "ok (local-lifecycle-and-failure-paths)"

# 4. Safe Rex cleanup: mixed session closes only owned block and NEVER kills the session or unrelated sessions
jq -n '{name:"mixbox",backend:"local",profile:"",mode:"direct",image:"ubuntu",slug:"",user:"root",rex_session_id:"session:s1",rex_host_id:"host:h1",created:"2026-12-29T00:00:00Z"}' \
  >"$STATE/sessions/mixbox.json"
jq -n '{name:"mixbox",status:"Running",image:"ubuntu"}' >"$MOCKDB/mixbox.json"
PATH="$FAKEBIN:$PATH" MOCKDB="$MOCKDB" REX_MSB_HOME="$STATE" REX_MSB_MSB="$FAKEBIN/msb" \
  REX_MSB_MSB_HOME="$MSBHOME" REX_MSB_REX="$FAKEBIN/rex-mock" bash "$here/bin/rex-msb" delete mixbox --yes >/dev/null
grep -q 'KILLED:' "$MOCKDB/rex.log" && fail "rex_forget_session killed a mixed/unrelated Rex session"
grep -q 'block.close {"session_id":"session:s1","block_id":"b:owned"}' "$MOCKDB/rex.log" ||
  fail "rex_forget_session did not close owned block"
echo "ok (safe-rex-cleanup)"

# 5. Profile-only cloud auth (config.json api_key_ref) + rex-host slug resolution + cloud project attach
cat >"$MSBHOME/config.json" <<'EOF'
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
run_cli backends --json | jq -e '.cloud_ready == true and (.profiles | length) == 1' >/dev/null ||
  fail "backends did not detect cloud profile"
out=$(TEST_CLOUD_TOKEN=msb_test_123 run_cli new cloudhost --profile prod --mode rex-host --image python --json)
printf '%s' "$out" | jq -e '.backend == "cloud" and .slug == "slug-cloudhost"' >/dev/null ||
  fail "profile-only cloud rex-host failed: $out"
grep -q 'User slug-cloudhost' "$STATE/ssh.d/cloudhost.conf" || fail "cloud slug missing from ssh config"
run_cli delete cloudhost --yes >/dev/null

# Cloud direct mode runs pending project.sh launcher too
out=$(TEST_CLOUD_TOKEN=msb_test_123 run_cli new cloudproj --profile prod --image python --json)
: >"$MOCKDB/has_project"
attach_out=$(run_cli attach cloudproj)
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
