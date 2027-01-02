#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EXT="$ROOT/dotfiles/rexboard/.config/rexboard/extensions/openrig"
FIX="$ROOT/scripts/ci/fixtures/rexboard-openrig"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "OK: $*"; }

for tool in jq yq; do
  command -v "$tool" >/dev/null || fail "$tool is needed for the openrig adapter"
done
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export XDG_CACHE_HOME="$TMP/cache"

# The request rexboard would send for the rows in rows.json.
request=$(jq -c --arg ws "$FIX" '{contract: 1, extension: "openrig", settings: {workspace: $ws},
  rows: [.[] | {key, host, session, tab, pane, title, process, harness, state, source}]}' "$FIX/rows.json")

got=$(printf '%s' "$request" | PATH="$FIX/bin:$PATH" "$EXT/adapter")
[ "$(printf '%s' "$got" | jq -S .)" = "$(jq -S . "$FIX/expected.json")" ] ||
  fail "answer differs:
$(diff <(printf '%s' "$got" | jq -S .) <(jq -S . "$FIX/expected.json") || true)"
pass "title, label and session matches; ambiguous, plain, wrong-host and unreachable rows left out; project, session and status"

# A Rex label that is not the OpenRig id is looked up by ssh_alias in the workspace's fleet/machines.yaml.
mkdir -p "$TMP/aliasws/fleet"
cp "$FIX/workspace.yaml" "$TMP/aliasws/"
printf 'machines:\n  a:\n    ssh_alias: mini-alias\n    openrig_id: mini\n' >"$TMP/aliasws/fleet/machines.yaml"
got=$(printf '%s' "$request" | jq -c --arg ws "$TMP/aliasws" '.settings.workspace = $ws
  | .rows |= map(if .host == "mini" then .host = "mini-alias" else . end)' | PATH="$FIX/bin:$PATH" "$EXT/adapter")
[ "$(printf '%s' "$got" | jq -S .)" = "$(jq -S . "$FIX/expected.json")" ] || fail "an aliased host changed the answer: $got"
pass "a Rex label with another openrig_id in machines.yaml is asked by that id"

# A host that hangs (asleep, off the network) loses only its own rows, inside the 15 s timeout.
asleep=$(printf '%s' "$request" | jq -c '.rows += [.rows[0] + {key: "asleep/b-title", host: "asleep"}]')
start=$SECONDS
got=$(printf '%s' "$asleep" | PATH="$FIX/bin:$PATH" "$EXT/adapter")
took=$((SECONDS - start))
[ "$took" -lt 15 ] || fail "a hanging host held the run for ${took}s"
[ "$(printf '%s' "$got" | jq -S .)" = "$(jq -S . "$FIX/expected.json")" ] || fail "a hanging host changed the answer: $got"
pass "a hanging host: answered in ${took}s without its rows"

# A workspace.yaml that does not parse costs the project field only, with one stderr line.
mkdir "$TMP/badws"
printf 'projects: [\n  - id: demo\n' >"$TMP/badws/workspace.yaml"
badws=$(printf '%s' "$request" | jq -c --arg ws "$TMP/badws" '.settings.workspace = $ws')
got=$(printf '%s' "$badws" | PATH="$FIX/bin:$PATH" "$EXT/adapter" 2>"$TMP/badws/err") || fail "a broken workspace.yaml failed the run"
[ "$(printf '%s' "$got" | jq -S .)" = "$(jq -S '.rows[].fields.project = null' "$FIX/expected.json")" ] ||
  fail "a broken workspace.yaml changed more than project: $got"
[ "$(wc -l <"$TMP/badws/err" | tr -d ' ')" = 1 ] || fail "want one stderr line, got: $(cat "$TMP/badws/err")"
pass "a broken workspace.yaml: no project, \"$(cat "$TMP/badws/err")\""

# Without rig, or with rig failing here, the run fails with one line, so rexboard shows its alert.
mkdir "$TMP/empty"
rm -rf "$TMP/cache"  # nothing cached, so a failing rig fails the run
for case in missing failing; do
  if [ $case = missing ]; then
    path="$TMP/empty:/usr/bin:/bin" failing=""
    ln -sf "$(command -v jq)" "$TMP/empty/jq"
  else
    path="$FIX/bin:$PATH" failing=1
  fi
  set +e
  err=$(printf '%s' "$request" | PATH="$path" FAKE_RIG_FAIL=$failing "$EXT/adapter" 2>&1 >/dev/null)
  code=$?
  set -e
  [ $code = 1 ] || fail "rig $case: exit $code, want 1"
  [ "$(printf '%s\n' "$err" | wc -l | tr -d ' ')" = 1 ] || fail "rig $case: want one stderr line, got: $err"
  pass "rig $case: exit 1, \"$err\""
done

# The send action turns what rexboard confirmed into one `rig send`: --host only for another host,
# --verify always, the text after `--` as one argument, whatever it holds.
# A caller is not a seat unless SEAT is set: OPENRIG_SESSION_NAME is then SEAT, else it is removed
# from the environment, whatever the shell running this test has.
send() { # HOST SESSION TEXT [settings json]
  rm -f "$TMP/sent"
  local settings=${4-}
  [ -n "$settings" ] || settings='{}'
  if [ -n "${SEAT+set}" ]; then
    env OPENRIG_SESSION_NAME="$SEAT" REXBOARD_SETTINGS="$settings" FAKE_RIG_SENT="$TMP/sent" PATH="$FIX/bin:$PATH" "$EXT/send" "${@:1:3}"
  else
    env -u OPENRIG_SESSION_NAME REXBOARD_SETTINGS="$settings" FAKE_RIG_SENT="$TMP/sent" PATH="$FIX/bin:$PATH" "$EXT/send" "${@:1:3}"
  fi
}
sent() { tr '\n' ' ' <"$TMP/sent" | sed 's/ $//'; }

send local dev-impl@api "hello there" >/dev/null
[ "$(sent)" = "sender=<unset> arg=--verify arg=-- arg=dev-impl@api arg=hello there" ] || fail "local send: $(sent)"
send host-b lead-owner@web "hello there" >/dev/null
[ "$(sent)" = "sender=<unset> arg=--host arg=host-b arg=--verify arg=-- arg=lead-owner@web arg=hello there" ] || fail "remote send: $(sent)"
send mini-alias lead-owner@web "hello there" "{\"workspace\": \"$TMP/aliasws\"}" >/dev/null
[ "$(sent)" = "sender=<unset> arg=--host arg=mini arg=--verify arg=-- arg=lead-owner@web arg=hello there" ] || fail "aliased send: $(sent)"
pass "send: local without --host, another host with --host HOST, --verify, session and text after --"

for text in "-rf --help" "it's \"quoted\"; \$(touch pwned) \`id\` *" "日本語 🙂 é" "  padded  " "--host evil"; do
  send local dev-impl@api "$text" >/dev/null
  [ "$(sed -n '$p' "$TMP/sent")" = "arg=$text" ] && [ "$(grep -c '^arg=' "$TMP/sent")" = 4 ] || fail "text $text: $(sent)"
done
[ ! -e pwned ] || fail "the text ran"
pass "send: dashes, quotes, ; \$( ) backticks, a glob, unicode and spaces arrive as one argument"

# Who the seat sees as the sender. The board's operator is not a seat and signs with the sender
# setting; a seat that runs the script (the lead calling `rexboard ext run`) speaks as itself.
who() { sed -n '1p' "$TMP/sent"; }
captain='{"sender": "captain@global"}'
send local seat-b@web "hi" "$captain" >/dev/null
[ "$(who)" = "sender=captain@global" ] || fail "a non-seat caller with sender: $(who)"
send local seat-b@web "hi" >/dev/null
[ "$(who)" = "sender=<unset>" ] || fail "a non-seat caller without sender: $(who)"
SEAT=seat-a@api send local seat-b@web "hi" "$captain" >/dev/null
[ "$(who)" = "sender=seat-a@api" ] || fail "a seat with sender signs as itself: $(who)"
SEAT=seat-a@api send local seat-b@web "hi" >/dev/null
[ "$(who)" = "sender=seat-a@api" ] || fail "a seat without sender keeps its name: $(who)"
SEAT="" send local seat-b@web "hi" "$captain" >/dev/null
[ "$(who)" = "sender=captain@global" ] || fail "an empty OPENRIG_SESSION_NAME is not a seat: $(who)"
# Values nobody should have to trust: they reach rig send whole, as the sender or as the seat's
# name, and nothing in them runs.
for value in "ops desk@x" "a*b?[c]" "\$(touch pwned-sender)" "\`touch pwned-sender\`" "-n --help" "x'y\"z; rm -rf /" "日本語 🙂" "  padded  "; do
  settings=$(jq -nc --arg s "$value" '{sender: $s}')
  send local seat-b@web "hi" "$settings" >/dev/null
  [ "$(who)" = "sender=$value" ] || fail "hostile sender $value: $(who)"
  [ "$(grep -c '^arg=' "$TMP/sent")" = 4 ] || fail "hostile sender $value changed the arguments: $(sent)"
  SEAT="$value" send local seat-b@web "hi" "$captain" >/dev/null
  [ "$(who)" = "sender=$value" ] || fail "hostile seat name $value: $(who)"
done
[ ! -e pwned-sender ] || fail "a sender ran"
configured=$(yq -p toml -o json '.extensions.settings.openrig.sender' "$ROOT/dotfiles/rexboard/.config/rexboard/config.toml")
[ "$configured" = '"captain@global"' ] || fail "config.toml should sign the board's sends as captain@global, not $configured"
pass "send: the config signs the board as captain@global; a board sender signs as captain; a seat keeps its own name, with or without sender; no sender is unset; an empty name is no seat; hostile values arrive whole"

send local dev-impl@api "hi" '{"wait_for_idle": 30, "sender": "operator@desk"}' >/dev/null
[ "$(sent)" = "sender=operator@desk arg=--verify arg=--wait-for-idle arg=30 arg=-- arg=dev-impl@api arg=hi" ] || fail "settings: $(sent)"
set +e
send local dev-impl@api "hi" '{"wait_for_idle": "soon"}' 2>"$TMP/err" >/dev/null
code=$?
set -e
if [ $code != 2 ] || [ -e "$TMP/sent" ] || ! grep -q "whole number of seconds" "$TMP/err"; then
  fail "a bad wait_for_idle: exit $code, $(cat "$TMP/err")"
fi
set +e
send local 2>"$TMP/err" >/dev/null; [ $? = 2 ] || fail "too few arguments"
FAKE_RIG_SEND_EXIT=3 send local dev-impl@api "hi" 2>"$TMP/err" >/dev/null
code=$?
set -e
if [ $code != 3 ] || ! grep -q "not delivered" "$TMP/err"; then
  fail "a failed rig send: exit $code, $(cat "$TMP/err")"
fi
# The wait the script allows must fit inside the action's timeout with a delivery budget, or
# rexboard kills a send that is still waiting: a wait that is accepted always has time to finish.
max_wait=$(sed -n 's/^max_wait=\([0-9][0-9]*\).*/\1/p' "$EXT/send")
timeout=$(yq -p toml -o json '.actions[0].timeout' "$EXT/extension.toml")
[ -n "$max_wait" ] && [ "$timeout" -ge $((max_wait + 15)) ] ||
  fail "the action timeout (${timeout:-?}s) must be at least max_wait (${max_wait:-?}s) plus 15s to deliver"
send local dev-impl@api "hi" "{\"wait_for_idle\": $max_wait}" >/dev/null || fail "wait_for_idle at the cap ($max_wait) was refused"
set +e
send local dev-impl@api "hi" "{\"wait_for_idle\": $((max_wait + 1))}" 2>"$TMP/err" >/dev/null
code=$?
set -e
if [ $code != 2 ] || [ -e "$TMP/sent" ] || ! grep -q "at most $max_wait seconds" "$TMP/err"; then
  fail "a wait over the cap: exit $code, $(cat "$TMP/err")"
fi
pass "send: wait_for_idle up to $max_wait s, inside the ${timeout}s action timeout; more is refused"

pass "send: wait_for_idle and sender only from settings; a bad wait or a failed rig send fails with its message"

# The human seat, and only it, is marked: a seat that is not human, a row with no seat and a seat
# row that answers nothing else carry no "mark" key at all.
got=$(printf '%s' "$request" | PATH="$FIX/bin:$PATH" "$EXT/adapter")
marked=$(printf '%s' "$got" | jq -S '.rows | with_entries(select(.value | has("mark"))) | map_values(.mark)')
[ "$marked" = "$(printf '{\n  "local/b-human": true\n}' | jq -S .)" ] || fail "want only local/b-human marked, got: $marked"
for key in local/b-title local/b-label local/b-session mini/b-remote; do
  [ "$(printf '%s' "$got" | jq --arg k "$key" '.rows[$k] | has("mark")')" = false ] || fail "$key is not a human seat but has a mark"
done
for key in local/b-ambiguous local/b-shell mini/b-wronghost down/b-unreached; do
  [ "$(printf '%s' "$got" | jq --arg k "$key" '.rows | has($k)')" = false ] || fail "$key has no seat but has an answer"
done
pass "mark: the human seat (logicalId ending .human) is marked; other seats and rows with no seat have no mark key"

# rexboard's own check, when it is installed (REXBOARD names another binary): the manifest loads and
# the answer keeps contract 1. A rexboard from before extension marks drops the key as `unknown key
# mark` and still works, so there the mark is the only problem; with marks, the count is reported.
rexboard=${REXBOARD:-rexboard}
if command -v "$rexboard" >/dev/null && "$rexboard" ext run --help >/dev/null 2>&1; then
  mkdir -p "$TMP/config/rexboard/extensions"
  cp -R "$EXT" "$TMP/config/rexboard/extensions/"
  printf '[extensions.settings.openrig]\nworkspace = "%s"\n' "$FIX" > "$TMP/config/rexboard/config.toml"
  extest() { # [--json]
    PATH="$FIX/bin:$PATH" XDG_CONFIG_HOME="$TMP/config" XDG_STATE_HOME="$TMP/state" XDG_RUNTIME_DIR="$TMP/run" TMPDIR="$TMP" \
      "$rexboard" "$@" ext test openrig --rows "$FIX/rows.json"
  }
  mkdir -p "$TMP/run"
  set +e
  text=$(extest 2>&1)
  code=$?
  set -e
  if printf '%s' "$text" | grep -q ', marks '; then
    [ $code = 0 ] || fail "rexboard ext test openrig: exit $code: $text"
    printf '%s' "$text" | grep -q 'fields for 5 of 9 rows, marks 1$' || fail "ext test should report 5 of 9 rows and marks 1: $text"
    printf '%s' "$text" | grep -q 'local/b-human .*mark$' || fail "ext test should show the mark on local/b-human: $text"
    [ "$(extest --json | jq -c '[.ok, .marks]')" = '[true,1]' ] || fail "ext test --json should give ok and marks 1"
    pass "rexboard ext test openrig --rows rows.json: fields for 5 of 9 rows, marks 1 (and --json marks: 1)"
  else
    printf '%s' "$text" | grep -q 'unknown key mark' || fail "an older rexboard should name only the mark key: $text"
    pass "an older rexboard (no extension marks) drops the mark as \`unknown key mark\`: $(printf '%s' "$text" | grep 'unknown key mark' | head -1)"
  fi
else
  echo "SKIP: rexboard with actions (ext run) not installed"
fi
