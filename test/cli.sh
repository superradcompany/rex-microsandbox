#!/bin/sh
# End-to-end CLI tests for bin/rex-msb using isolated fake msb/rex/curl shims.
# Exercises local + cloud backends, direct + rex-host modes, secret validation,
# sleep/wake, sleep-guarded ProxyCommand, and delete cleanup.
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

FAKEBIN="$tmp/bin"
MOCKDB="$tmp/mockdb"
STATE="$tmp/state"
mkdir -p "$FAKEBIN" "$MOCKDB" "$STATE"

# Fake msb supporting create, inspect, list, start, stop, rm, exec, ssh (authorize & serve --stdio).
cat >"$FAKEBIN/msb" <<'EOF'
#!/bin/bash
set -eu
DB="${MOCKDB:?}"
LOG="$DB/msb.log"
printf '%s | backend=%s profile=%s\n' "$*" "${MSB_BACKEND:-}" "${MSB_PROFILE:-}" >>"$LOG"

cmd=${1:-}
shift || true
case "$cmd" in
  --version)
    echo "msb 0.6.6-mock"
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
    jq -n --arg n "$name" --arg i "${image:-from-sandboxfile}" --arg b "${MSB_BACKEND:-local}" \
      '{name: $n, status: "Running", image: $i, backend: $b, slug: (if $b == "cloud" then ("slug-" + $n) else null end)}' \
      >"$DB/$name.json"
    ;;
  inspect)
    name=$1
    [ -f "$DB/$name.json" ] || exit 1
    cat "$DB/$name.json"
    ;;
  list)
    jq -s '.' "$DB"/*.json 2>/dev/null || echo '[]'
    ;;
  start)
    name=""
    for a in "$@"; do case "$a" in -*) ;; *) name=$a ;; esac; done
    [ -f "$DB/$name.json" ] || exit 1
    jq '.status = "Running"' "$DB/$name.json" >"$DB/$name.json.tmp" && mv "$DB/$name.json.tmp" "$DB/$name.json"
    ;;
  stop)
    name=""
    for a in "$@"; do case "$a" in -*) ;; *) name=$a ;; esac; done
    [ -f "$DB/$name.json" ] || exit 1
    jq '.status = "Stopped"' "$DB/$name.json" >"$DB/$name.json.tmp" && mv "$DB/$name.json.tmp" "$DB/$name.json"
    ;;
  rm)
    name=""
    for a in "$@"; do case "$a" in -*) ;; *) name=$a ;; esac; done
    rm -f "$DB/$name.json"
    ;;
  modify)
    echo '{"modified":true}'
    ;;
  exec)
    # Consume stdin so piped guest bundle uploads succeed.
    cat >/dev/null || true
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
      *)
        echo "ATTACH-OK:$sub"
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

run_cli() {
  MOCKDB="$MOCKDB" REX_MSB_HOME="$STATE" REX_MSB_MSB="$FAKEBIN/msb" REX_MSB_REX=none \
    bash "$here/bin/rex-msb" "$@"
}

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# 1. Secret validation must reject inline ENV=VALUE@HOST
if run_cli new bad-sec --secret "GITHUB_TOKEN=ghp_leak@api.github.com" >/dev/null 2>&1; then
  fail "inline secret value was not rejected"
fi
echo "ok (secret-validation)"

# 2. Local direct mode create + list + sleep + connect refusal + wake + delete
out=$(run_cli new devbox --image ubuntu --cpus 2 --memory 2G --idle 20 --secret "GITHUB_TOKEN@api.github.com" --json)
printf '%s' "$out" | jq -e '.name == "devbox" and .backend == "local" and .mode == "direct" and .image == "ubuntu"' >/dev/null ||
  fail "unexpected local new output: $out"
grep -q -- '--secret GITHUB_TOKEN@api.github.com' "$MOCKDB/msb.log" || fail "secret flag not forwarded to msb create"
grep -q -- '--idle-timeout 20m' "$MOCKDB/msb.log" || fail "idle-timeout not forwarded to msb create"
grep -q -- '--label rex-microsandbox=1' "$MOCKDB/msb.log" || fail "label not forwarded to msb create"

list=$(run_cli list --json)
printf '%s' "$list" | jq -e '.[0].name == "devbox" and .[0].state == "awake"' >/dev/null || fail "unexpected list: $list"

run_cli sleep devbox >/dev/null
[ "$(run_cli state devbox)" = "asleep" ] || fail "expected devbox asleep after sleep"

# ProxyCommand connect MUST refuse asleep sandbox (never accidentally wake)
if run_cli connect devbox >/dev/null 2>&1; then
  fail "connect should fail when sandbox is asleep"
fi

# Wake brings it back
wake=$(run_cli wake devbox --json)
printf '%s' "$wake" | jq -e '.state == "awake" and .was == "asleep"' >/dev/null || fail "unexpected wake: $wake"
[ "$(run_cli connect devbox)" = "SERVE-STDIO-OK:devbox" ] || fail "connect did not invoke msb ssh serve --stdio"

run_cli delete devbox --yes >/dev/null
[ ! -f "$STATE/sessions/devbox.json" ] || fail "session file left after delete"
echo "ok (local-direct-lifecycle)"

# 3. Local rex-host mode authorizes SSH key, runs guest setup, writes ssh.d entry
out=$(run_cli new hostbox --mode rex-host --image ubuntu --json)
printf '%s' "$out" | jq -e '.name == "hostbox" and .mode == "rex-host" and .host == "hostbox.msb"' >/dev/null ||
  fail "unexpected rex-host output: $out"
grep -q 'ssh authorize --file' "$MOCKDB/msb.log" || fail "msb ssh authorize was not called"
[ -f "$STATE/ssh.d/hostbox.conf" ] || fail "ssh.d/hostbox.conf missing"
grep -q 'ProxyCommand env REX_MSB_HOME=' "$STATE/ssh.d/hostbox.conf" || fail "ProxyCommand missing in ssh config"
run_cli delete hostbox --yes >/dev/null
[ ! -f "$STATE/ssh.d/hostbox.conf" ] || fail "ssh.d/hostbox.conf left after delete"
echo "ok (local-rex-host)"

# 4. Cloud backend resolves slug and writes msb.run SSH config
out=$(run_cli new cloudbox --backend cloud --image python --json)
printf '%s' "$out" | jq -e '.name == "cloudbox" and .backend == "cloud" and .slug == "slug-cloudbox"' >/dev/null ||
  fail "unexpected cloud output: $out"
grep -q 'HostName msb.run' "$STATE/ssh.d/cloudbox.conf" || fail "msb.run missing from cloud ssh config"
grep -q 'User slug-cloudbox' "$STATE/ssh.d/cloudbox.conf" || fail "cloud slug missing from ssh config"
run_cli delete cloudbox --yes >/dev/null
echo "ok (cloud-backend)"

# 5. Projects listing from config
printf 'REPOS=superradcompany/microsandbox,acme/api\nAGENT=claude\n' >"$STATE/config"
proj=$(run_cli projects --json)
printf '%s' "$proj" | jq -e '.agent == "claude" and (.repos | length) == 2' >/dev/null || fail "unexpected projects: $proj"
echo "ok (projects)"

# 6. ICON override & native-icon cache
lbl_empty=$(REX_MSB_HOME="$STATE" REX_MSB_ICON="" bash -c '. "$1"; rex_label demo' _ "$here/bin/rex-msb")
[ "$lbl_empty" = "demo" ] || fail "expected empty ICON to produce 'demo', got '$lbl_empty'"
lbl_custom=$(REX_MSB_HOME="$STATE" REX_MSB_ICON="[msb]" bash -c '. "$1"; rex_label demo' _ "$here/bin/rex-msb")
[ "$lbl_custom" = "[msb] demo" ] || fail "expected custom ICON label, got '$lbl_custom'"
echo "ok (icon-config)"

# 7. Sandboxfile (--file) layering + --msb-arg forwarding
printf 'image: ubuntu\n' >"$tmp/Sandboxfile"
printf 'memory: 2G\n' >"$tmp/override.yaml"
if run_cli new bad-file --file "$tmp/does-not-exist" >/dev/null 2>&1; then
  fail "missing Sandboxfile should fail"
fi
out=$(run_cli new sfbox --file "$tmp/Sandboxfile" --file "$tmp/override.yaml" --msb-arg --trust-host-cas --json)
printf '%s' "$out" | jq -e '.name == "sfbox"' >/dev/null || fail "unexpected sandboxfile output: $out"
grep -q -- "create --file $tmp/Sandboxfile --file $tmp/override.yaml --name sfbox" "$MOCKDB/msb.log" ||
  fail "expected layered --file flags without default positional image in msb create"
grep -q -- '--trust-host-cas' "$MOCKDB/msb.log" || fail "--msb-arg not forwarded to msb create"
run_cli delete sfbox --yes >/dev/null
echo "ok (sandboxfile-and-extra-args)"

# 8. Runtime modify (live secret, mount + restart, inline secret rejection) & browse JSON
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

mkdir -p "$tmp/browse-root/sub-a" "$tmp/browse-root/sub-b"
printf 'x\n' >"$tmp/browse-root/Sandboxfile"
b_dirs=$(run_cli browse "$tmp/browse-root")
printf '%s' "$b_dirs" | jq -e '(.entries | length) == 2 and (.entries | all(.kind == "dir"))' >/dev/null ||
  fail "browse dirs unexpected: $b_dirs"
b_files=$(run_cli browse "$tmp/browse-root" --files)
printf '%s' "$b_files" | jq -e '(.entries | length) == 3 and (.entries[2].name == "Sandboxfile")' >/dev/null ||
  fail "browse --files unexpected: $b_files"
echo "ok (modify-and-browse)"
