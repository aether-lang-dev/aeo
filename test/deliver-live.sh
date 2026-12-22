#!/bin/sh
# deliver-live.sh — deliver(): a file PUSHED into a node, on both routes.
#
#   sh test/deliver-live.sh
#
# test/spec_deliver.ae proves the rules and the receiver in-process. This
# proves what only exists with real processes:
#   A. the AGENT route — a real aeo-agent on loopback takes a 40 MB file over
#      its port as sealed chunks: what lands is byte-identical, read-only, in
#      the agent's own directory; the agent's audit trail records it and still
#      verifies; the same verbs sent UNSEALED, a wrong token, a name that is a
#      path, and a chunk replayed after the fact are all refused and place
#      nothing; `halt` removes what was delivered; an agent with no token takes
#      no files at all; a child container the agent starts for a `delegate`
#      reads what was delivered to it at /aeo/delivered and cannot write there
#      (needs podman and the image; SKIP otherwise).
#   B. the LOCAL route, through the front door — `aeo up` of a container with
#      deliver(): the node reads its file at /aeo/delivered/<name> and cannot
#      write there; the audit chain has the delivery with its sha256; `aeo down`
#      removes the copy, on the plain path and through a real aeo-supervisord;
#      a missing source or a path for a name REFUSES the node.
#
# Part A needs curl. Part B needs podman and the test image locally
# (AEO_SPEC_IMAGE, default docker.io/library/debian:stable-slim); without them
# it says SKIP for that part and does not count it as passed. Nothing is pulled.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMG="${AEO_SPEC_IMAGE:-docker.io/library/debian:stable-slim}"
WORK="${TMPDIR:-/tmp}/aeo-deliver-$$"
N="aeo-dlv"
fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails + 1)); }
has()  { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
want()   { if has "$1" "$2"; then pass "$3"; else fail "$3"; echo "  wanted: $2"; echo "  got:    $1" | head -8; fi; }
wantno() { if has "$1" "$2"; then fail "$3"; echo "  did not want: $2"; else pass "$3"; fi; }
# the shell inside the node must have RUN and been refused: output with an
# "rc=" and no "rc=0". (A failed `podman exec` has no rc= at all, and used to
# count as "cannot write" — a pass that had checked nothing.)
refused() { if has "$1" "rc=" && ! has "$1" "rc=0"; then pass "$2"; else fail "$2"; echo "  got: $1" | head -4; fi; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
sha()  { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

command -v ae >/dev/null 2>&1 || { echo "SKIP: ae is not on this host — nothing was exercised"; exit 0; }
command -v curl >/dev/null 2>&1 || { echo "SKIP: curl is not on this host — nothing was exercised"; exit 0; }

mkdir -p "$WORK/home" && cd "$WORK" || exit 1
APID=""; APID2=""
cleanup() {
    [ -n "$APID" ] && kill "$APID" 2>/dev/null
    [ -n "$APID2" ] && kill "$APID2" 2>/dev/null
    command -v podman >/dev/null 2>&1 && podman rm -f "$N-app" "aeo-$N-kid" >/dev/null 2>&1
    cd /; rm -rf "$WORK"
}
trap cleanup EXIT

for t in "bin/aeo-agent.ae:agent" "test/deliverer.ae:deliverer" "test/sealer.ae:sealer"; do
    srcf="${t%%:*}"; outf="${t##*:}"
    if ! ae build "$ROOT/$srcf" -o "$WORK/$outf" --lib "$ROOT/lib" >"$WORK/build-$outf.log" 2>&1; then
        echo "FAIL: $srcf did not build"; tail -15 "$WORK/build-$outf.log"; exit 1
    fi
done

head -c 41000000 /dev/urandom > "$WORK/app.jar"       # 40 chunks, the last one short
SRCSHA="$(sha "$WORK/app.jar")"

# ============================ A. the agent route ============================
PORT="${AEO_PORT:-$((20000 + $$ % 20000))}"; TOK="courier-$$"; BASE="http://127.0.0.1:$PORT"
DROOT="$WORK/home/.aeo/delivered"
env -i PATH=/usr/bin:/bin HOME="$WORK/home" AEO_TRANSPORT=http AEO_BIND=127.0.0.1 AEO_PORT="$PORT" \
    AEO_NODE=host1 AEO_TOKEN="$TOK" AEO_BOOT_NOOP=1 "$WORK/agent" >"$WORK/agent.log" 2>&1 &
APID=$!
i=0
while ! curl -fsS "$BASE/health" >/dev/null 2>&1; do
    i=$((i + 1)); [ $i -gt 100 ] && { echo "FAIL: the agent never listened"; cat "$WORK/agent.log"; exit 1; }
    sleep 0.1
done

echo "== A1. a 41 MB file, pushed as sealed chunks"
t0=$(date +%s)
out="$("$WORK/deliverer" "$BASE" "$TOK" web app.jar "$WORK/app.jar" 2>&1)"
t1=$(date +%s)
want "$out" "OK $SRCSHA 41000000" "the sender is told it was placed, with the file's own sha256"
echo "  (took $((t1 - t0))s)"
if [ -f "$DROOT/web/app.jar" ]; then
    [ "$(sha "$DROOT/web/app.jar")" = "$SRCSHA" ] && pass "what landed is byte-identical" || fail "what landed is byte-identical"
    [ "$(mode "$DROOT/web/app.jar")" = "444" ] && pass "it is read-only (444)" || fail "it is read-only (got $(mode "$DROOT/web/app.jar"))"
    [ "$(mode "$DROOT/web")" = "700" ] && pass "its directory is private (700)" || fail "its directory is private (got $(mode "$DROOT/web"))"
else
    fail "the file is at the agent's own path for the node"; ls -la "$DROOT" 2>&1 | head
fi
[ ! -e "$DROOT/web/app.jar.part" ] && pass "no partial file is left" || fail "no partial file is left"
if grep -a -q "$(head -c 64 "$WORK/app.jar" | od -An -tx1 | tr -d ' \n' | cut -c1-32)" "$WORK/agent.log" 2>/dev/null; then fail "the agent's log holds file content"; else pass "the agent's log holds no file content"; fi

echo "== A2. the agent's audit trail"
aud="$(cat "$WORK/home/.aeo/agent-audit.log" 2>/dev/null)"
want "$aud" "deliver" "an entry for the delivery"
want "$aud" "sha256=$SRCSHA" "with the sha256 of what was placed"
out="$(env -i PATH=/usr/bin:/bin HOME="$WORK/home" "$WORK/agent" audit 2>&1)"
want "$out" "INTACT" "aeo-agent audit: the chain verifies"

echo "== A3. refusals: each places nothing"
rep="$(curl -sS --max-time 20 -X POST --data "put-begin $TOK web plain.jar 5 $SRCSHA" "$BASE/dispatch" 2>/dev/null)"
want "$rep" "refused:unsealed" "put-begin outside a sealed frame is refused"
out="$("$WORK/deliverer" "$BASE" "not-the-token" web wrongtok.jar "$WORK/app.jar" 2>&1)"
want "$out" "ERR" "a sender with the wrong token is refused"
out="$("$WORK/deliverer" "$BASE" "$TOK" web "../escape.jar" "$WORK/app.jar" 2>&1)"
want "$out" "ERR" "a name that is a path is refused by the sender"
frame="$("$WORK/sealer" seal "$TOK" "put-begin $TOK web ../escape.jar 5 $SRCSHA")"
rep="$("$WORK/sealer" open "$TOK" "$(curl -sS --max-time 20 -X POST --data "$frame" "$BASE/dispatch")")"
want "$rep" "refused:bad-name" "and by the agent, when a sender sends it anyway"
frame="$("$WORK/sealer" seal "$TOK" "put-begin $TOK ../web x.jar 5 $SRCSHA")"
rep="$("$WORK/sealer" open "$TOK" "$(curl -sS --max-time 20 -X POST --data "$frame" "$BASE/dispatch")")"
want "$rep" "refused:bad-name" "a node that is a path is refused"
# a transfer whose declared digest is not the file's
printf 'hello' > "$WORK/five"
frame="$("$WORK/sealer" seal "$TOK" "put-begin $TOK web lie.jar 5 $SRCSHA")"
rep="$("$WORK/sealer" open "$TOK" "$(curl -sS --max-time 20 -X POST --data "$frame" "$BASE/dispatch")")"
want "$rep" "ready:" "(a transfer opens)"
xf="$(echo "$rep" | sed 's/.*ready:\([0-9a-f]*\).*/\1/')"
code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 -X POST --data-binary @"$WORK/five" "$BASE/put?x=$xf&o=0&n=00112233445566778899aabbccddeeff")"
[ "$code" = "409" ] && pass "a chunk that is not sealed with the key is refused (409)" || fail "a chunk that is not sealed with the key is refused (got $code)"
code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 -X POST --data-binary @"$WORK/five" "$BASE/put?x=0000000000000000&o=0&n=00112233445566778899aabbccddeeff")"
[ "$code" = "409" ] && pass "a chunk for a transfer nobody opened is refused (409)" || fail "a chunk for an unknown transfer is refused (got $code)"
frame="$("$WORK/sealer" seal "$TOK" "put-end $TOK web lie.jar $xf")"
rep="$("$WORK/sealer" open "$TOK" "$(curl -sS --max-time 20 -X POST --data "$frame" "$BASE/dispatch")")"
want "$rep" "refused:short" "ending a transfer that never got its bytes is refused"
left="$(ls -A "$DROOT/web" 2>/dev/null | tr '\n' ' ')"
[ "$left" = "app.jar " ] && pass "only the one good file is in the node's directory" || fail "only the one good file is in the node's directory (found: $left)"
[ ! -e "$WORK/home/.aeo/escape.jar" ] && [ ! -e "$DROOT/escape.jar" ] && pass "nothing was written outside it" || fail "nothing was written outside it"
aud="$(cat "$WORK/home/.aeo/agent-audit.log" 2>/dev/null)"
want "$aud" "deliver-refuse" "the refusals are in the audit trail"

echo "== A4. halt removes what was delivered"
frame="$("$WORK/sealer" seal "$TOK" "halt $TOK web")"
rep="$("$WORK/sealer" open "$TOK" "$(curl -sS --max-time 20 -X POST --data "$frame" "$BASE/dispatch")")"
want "$rep" "report $TOK web down" "the agent reports the node down"
[ ! -e "$DROOT/web" ] && pass "the node's delivered files are gone" || fail "the node's delivered files are gone"
want "$(cat "$WORK/home/.aeo/agent-audit.log")" "deliver-remove" "and the removal is audited"
out="$(env -i PATH=/usr/bin:/bin HOME="$WORK/home" "$WORK/agent" audit 2>&1)"
want "$out" "INTACT" "the chain still verifies"
kill "$APID" 2>/dev/null; APID=""

echo "== A5. an agent with no token takes no files"
PORT2=$((PORT + 1)); BASE2="http://127.0.0.1:$PORT2"
mkdir -p "$WORK/home2"
env -i PATH=/usr/bin:/bin HOME="$WORK/home2" AEO_TRANSPORT=http AEO_BIND=127.0.0.1 AEO_PORT="$PORT2" \
    AEO_NODE=host2 AEO_BOOT_NOOP=1 "$WORK/agent" >"$WORK/agent2.log" 2>&1 &
APID2=$!
i=0
while ! curl -fsS "$BASE2/health" >/dev/null 2>&1; do
    i=$((i + 1)); [ $i -gt 100 ] && { echo "FAIL: the second agent never listened"; exit 1; }
    sleep 0.1
done
out="$("$WORK/deliverer" "$BASE2" "" web app.jar "$WORK/app.jar" 2>&1)"
want "$out" "ERR no token" "the sender will not push without a token"
out="$("$WORK/deliverer" "$BASE2" "any-token" web app.jar "$WORK/app.jar" 2>&1)"
want "$out" "ERR" "and the agent refuses one that tries"
[ ! -e "$WORK/home2/.aeo/delivered/web/app.jar" ] && pass "nothing was placed" || fail "nothing was placed"
kill "$APID2" 2>/dev/null; APID2=""

echo "== A6. a child the agent starts sees what was delivered to it"
if ! command -v podman >/dev/null 2>&1; then
    echo "SKIP: podman is not on this host — the child mount was not exercised"
elif ! podman image inspect "$IMG" >/dev/null 2>&1; then
    echo "SKIP: image $IMG is not present locally — the child mount was not exercised"
else
    # this agent runs podman, so it keeps the real HOME (the image store); its
    # delivery root and audit trail are still under $WORK
    PORT3=$((PORT + 2)); BASE3="http://127.0.0.1:$PORT3"; KPORT=$((PORT + 3))
    env AEO_TRANSPORT=http AEO_BIND=127.0.0.1 AEO_PORT="$PORT3" AEO_NODE=host3 AEO_TOKEN="$TOK" \
        AEO_DELIVER_ROOT="$WORK/droot3" AEO_AUDIT="$WORK/audit3.log" AEO_AGENT_SELF="$WORK/agent" \
        AEO_CHILD_IMAGE="$IMG" "AEO_PORT_$N-kid=$KPORT" "$WORK/agent" >"$WORK/agent3.log" 2>&1 &
    APID=$!
    i=0
    while ! curl -fsS "$BASE3/health" >/dev/null 2>&1; do
        i=$((i + 1)); [ $i -gt 100 ] && { echo "FAIL: the third agent never listened"; exit 1; }
        sleep 0.1
    done
    printf 'for-the-child\n' > "$WORK/kid.txt"
    out="$("$WORK/deliverer" "$BASE3" "$TOK" "$N-kid" kid.txt "$WORK/kid.txt" 2>&1)"
    want "$out" "OK " "a file is delivered for a child not yet started"
    rep="$(curl -sS --max-time 20 -X POST --data "delegate $TOK $N-kid" "$BASE3/dispatch" 2>/dev/null)"
    want "$rep" "report" "the agent accepts the delegate"
    i=0
    while [ $i -lt 60 ]; do podman container exists "aeo-$N-kid" 2>/dev/null && break; sleep 0.5; i=$((i + 1)); done
    sleep 1
    klog="$(podman logs "aeo-$N-kid" 2>&1)"
    if [ "$(podman inspect -f '{{.State.Running}}' "aeo-$N-kid" 2>/dev/null)" != "true" ] && has "$klog" "error while loading shared libraries"; then
        # the child runs THIS host's agent binary inside $IMG; where the host's
        # libraries are newer than the image's (cachyos: libssl.so.4) it cannot
        # start, and there is no running child to look inside
        echo "SKIP: the host-built agent cannot run inside $IMG ($(echo "$klog" | head -1)) — the child mount was not exercised"
    else
        got="$(podman exec "aeo-$N-kid" cat /aeo/delivered/kid.txt 2>&1)"
        want "$got" "for-the-child" "the child reads it at /aeo/delivered/kid.txt"
        got="$(podman exec "aeo-$N-kid" sh -c 'echo x > /aeo/delivered/kid.txt; echo rc=$?' 2>&1)"
        refused "$got" "the child cannot write there"
        rep="$(curl -sS --max-time 30 -X POST --data "undelegate wrong-token $N-kid" "$BASE3/dispatch" 2>/dev/null)"
        podman container exists "aeo-$N-kid" && pass "undelegate with a wrong token removes nothing" || fail "undelegate with a wrong token removes nothing"
        t0=$(date +%s)
        rep="$(curl -sS --max-time 30 -X POST --data "undelegate $TOK $N-kid" "$BASE3/dispatch" 2>/dev/null)"
        t1=$(date +%s)
        want "$rep" " down" "undelegate reports the child down"
        [ $((t1 - t0)) -lt 8 ] && pass "and answers inside the runner's patience ($((t1 - t0))s)" || fail "undelegate took $((t1 - t0))s"
        podman container exists "aeo-$N-kid" && fail "undelegate removes the child container" || pass "undelegate removes the child container"
        [ ! -e "$WORK/droot3/$N-kid" ] && pass "and what was delivered for it" || fail "and what was delivered for it"
        want "$(cat "$WORK/audit3.log")" "deliver-remove" "and audits the removal"
    fi
    podman rm -f "aeo-$N-kid" >/dev/null 2>&1
    kill "$APID" 2>/dev/null; APID=""
fi

# ============================ B. the local route ============================
echo "== B. through the front door, a real container"
if ! command -v podman >/dev/null 2>&1; then
    echo "SKIP: podman is not on this host — the local route was not exercised"
elif ! podman image inspect "$IMG" >/dev/null 2>&1; then
    echo "SKIP: image $IMG is not present locally (pull it, or set AEO_SPEC_IMAGE) — the local route was not exercised"
else
    if ! ae build "$ROOT/bin/aeo.ae" -o "$WORK/aeo" --lib "$ROOT/lib" >"$WORK/build-aeo.log" 2>&1; then
        echo "FAIL: the front door did not build"; tail -15 "$WORK/build-aeo.log"; exit 1
    fi
    aeo() { AEO_HOME="$ROOT" AEO_WORK="$WORK/stage" "$WORK/aeo" "$@" 2>&1; }
    printf 'the-private-artifact\n' > "$WORK/secret.jar"
    compose() {   # compose FILE SRC NAME
        cat > "$1" <<AE
import compose (system, container)
import compose (image, command, health, deliver)
exports ( aeo_orchestration )
aeo_orchestration() {
    system("dlv") {
        container("$N-app") {
            image("$IMG")
            command("sleep 600")
            health("true")
            deliver("$2", "$3")
        }
    }
}
AE
    }
    compose "$WORK/good.ae" "$WORK/secret.jar" "app.jar"
    out="$(aeo up "$WORK/good.ae" --no-supervisor)"; rc=$?
    [ "$rc" -eq 0 ] && pass "aeo up exits 0" || { fail "aeo up exits 0 (got $rc)"; echo "$out" | grep -v "^warning\|^ \|^[0-9]* |" | tail -12; }
    got="$(podman exec "$N-app" cat /aeo/delivered/app.jar 2>&1)"
    want "$got" "the-private-artifact" "the node reads its file at /aeo/delivered/app.jar"
    got="$(podman exec "$N-app" sh -c 'echo x > /aeo/delivered/app.jar; echo rc=$?; echo y > /aeo/delivered/new; echo rc=$?' 2>&1)"
    refused "$got" "the node cannot write there"
    [ "$(cat "$WORK/.aeo/delivered/$N-app/app.jar" 2>/dev/null)" = "the-private-artifact" ] && pass "the host copy is unchanged" || fail "the host copy is unchanged"
    aud="$(cat "$WORK/.aeo/audit.log" 2>/dev/null)"
    want "$aud" "sha256=$(sha "$WORK/secret.jar") route=local" "the audit chain has the delivery with its sha256"
    out="$(aeo audit "$WORK/good.ae")"
    want "$out" "INTACT" "aeo audit: the chain verifies"
    out="$(aeo down "$WORK/good.ae" --no-supervisor)"
    [ ! -e "$WORK/.aeo/delivered/$N-app" ] && pass "aeo down removes the delivered copy" || fail "aeo down removes the delivered copy"
    want "$(cat "$WORK/.aeo/audit.log" 2>/dev/null)" "deliver-remove" "and audits the removal"

    echo "== B2. the same through a real aeo-supervisord (the default path)"
    if ae build "$ROOT/bin/aeo-supervisord.ae" -o "$WORK/aeo-supervisord" --lib "$ROOT/lib" >"$WORK/sup-build.log" 2>&1; then
        SPORT=$((PORT + 7))
        export AEO_SUP_TOKEN="dlv-$$" AEO_SUP_URL="http://127.0.0.1:$SPORT"
        AEO_SUP_PORT=$SPORT AEO_SUP_WATCH=0 "$WORK/aeo-supervisord" >"$WORK/sup.log" 2>&1 &
        SUP=$!
        i=0; while [ $i -lt 40 ]; do curl -fsS --max-time 2 "$AEO_SUP_URL/health" >/dev/null 2>&1 && break; sleep 0.25; i=$((i + 1)); done
        out="$(aeo up "$WORK/good.ae")"
        got="$(podman exec "$N-app" cat /aeo/delivered/app.jar 2>&1)"
        want "$got" "the-private-artifact" "supervised up: the node reads its delivered file"
        out="$(aeo down "$WORK/good.ae")"
        want "$out" "torn down (via supervisor)" "the down went through the supervisor"
        [ ! -e "$WORK/.aeo/delivered/$N-app" ] && pass "supervised down removes the delivered copy" || fail "supervised down removes the delivered copy"
        kill "$SUP" 2>/dev/null; wait "$SUP" 2>/dev/null
        unset AEO_SUP_TOKEN AEO_SUP_URL
    else
        tail -5 "$WORK/sup-build.log"; fail "aeo-supervisord failed to build"
    fi

    echo "== B3. refusals"
    compose "$WORK/missing.ae" "$WORK/not-there.jar" "app.jar"
    out="$(aeo up "$WORK/missing.ae" --no-supervisor)"; rc=$?
    want "$out" "REFUSED — deliver()" "a source that is not there refuses the node"
    [ "$rc" -ne 0 ] && pass "aeo up exits non-zero" || fail "aeo up exits non-zero"
    podman container exists "$N-app" 2>/dev/null && fail "nothing was started" || pass "nothing was started"
    compose "$WORK/path.ae" "$WORK/secret.jar" "../../etc/app.jar"
    out="$(aeo up "$WORK/path.ae" --no-supervisor)"
    want "$out" "REFUSED — deliver()" "a path for a name refuses the node"
    podman container exists "$N-app" 2>/dev/null && fail "nothing was started" || pass "nothing was started"
    J="$(cat "$(ls "$WORK"/.aeo/reports/*-up*.json | tail -1)")"
    want "$J" '"command":"up","outcome":"failed"' "the run report says the up failed"
    want "$J" "deliver()" "and gives the refusal as the node's reason"
    [ ! -e "$WORK/.aeo/delivered/$N-app" ] && pass "a refused run leaves no delivered copy" || fail "a refused run leaves no delivered copy"
fi

echo
if [ "$fails" -eq 0 ]; then echo "deliver-live: all passed"; else echo "deliver-live: $fails FAILED"; fi
exit "$fails"
