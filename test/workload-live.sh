#!/bin/sh
# workload-live.sh — a nested node runs what the composition DECLARED, not a
# stand-in.
#
#   sh test/workload-live.sh
#
# `delegate` carries only a node's name, so a guest's agent used to start a
# stock image with an agent in it and drop the declared image, env, health and
# dockerfile. Now the parent first sends `workload <tok> <node> <spec>`
# (sealed), and the agent starts exactly that. test/spec_workload.ae proves
# the spec's rules. This proves the agent half with a real aeo-agent on
# loopback and real podman:
#   1. a declared DOCKERFILE is built and run as aeo-<node>, with its env
#      (a value with spaces and a comma arrives whole), with what was
#      delivered for it mounted read-only, and `status` says up only once the
#      declared health command passes;
#   2. the declaration is kept 0600 in a 0700 directory and audited WITHOUT
#      any env value; no env value is in the agent's log or the start log;
#   3. a declared ENTRYPOINT (a program plus a base image) is built and run;
#   4. refusals: unsealed, a wrong token, an unknown field, an env item that
#      is an engine flag, a declaration with nothing to run. Each keeps nothing;
#   5. a workload whose container exits, and one whose build fails, report
#      `failed`, not up and not pending for ever;
#   6. `undelegate` removes the container, the declaration and the build files;
#   7. with NO declaration, `delegate` still starts the old stand-in;
#  11. push_image() through the front door: a LOCAL container runs an image
#      that exists only as an archive (the host engine loads it; audited with
#      its sha256); a missing archive, or a nested node on the ssh route,
#      refuses before anything starts;
#   9. a PUSHED image (push_image()): the archive arrives as a delivered file,
#      the agent loads it into its engine, removes it, and runs the image; the
#      node never sees the archive;
#  10. a guest told not to pull fails at once with `failed:image-absent` when
#      its image is not there;
#   8. through the front door, with no VM: a nested node that declares what is
#      not carried into a guest (command(), limit{}) is refused before
#      anything starts, by name, and its guest VM is never attempted.
#
# NOT proven here: the runner's half (it sends the declaration before every
# delegate, and refuses the node if the agent does not take it). That needs a
# VM guest: a container in a kvm_vm or bhyve_vm with AEO_AGENT_PATH=1.
#
# Needs curl, podman and the image (AEO_SPEC_IMAGE, default
# docker.io/library/debian:stable-slim) present locally. Nothing is pulled.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMG="${AEO_SPEC_IMAGE:-docker.io/library/debian:stable-slim}"
WORK="${TMPDIR:-/tmp}/aeo-workload-$$"
N="aeo-wlt"
fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails + 1)); }
has()  { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
want()   { if has "$1" "$2"; then pass "$3"; else fail "$3"; echo "  wanted: $2"; echo "  got:    $1" | head -8; fi; }
wantno() { if has "$1" "$2"; then fail "$3"; echo "  did not want: $2"; else pass "$3"; fi; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

command -v ae >/dev/null 2>&1 || { echo "SKIP: ae is not on this host — nothing was exercised"; exit 0; }
command -v curl >/dev/null 2>&1 || { echo "SKIP: curl is not on this host — nothing was exercised"; exit 0; }
command -v podman >/dev/null 2>&1 || { echo "SKIP: podman is not on this host — nothing was exercised"; exit 0; }
podman image inspect "$IMG" >/dev/null 2>&1 || { echo "SKIP: image $IMG is not present locally — nothing was exercised"; exit 0; }

mkdir -p "$WORK" && cd "$WORK" || exit 1
APID=""
cleanup() {
    [ -n "$APID" ] && kill "$APID" 2>/dev/null
    for c in df ep exits badbuild standin push absent; do podman stop -t 0 "aeo-$N-$c" >/dev/null 2>&1; podman rm -f "aeo-$N-$c" >/dev/null 2>&1; done
    podman rmi -f "localhost/aeo-wl-$N-df:latest" "localhost/aeo-wl-$N-ep:latest" >/dev/null 2>&1
    podman rm -f "$N-local" >/dev/null 2>&1
    podman rmi -f "localhost/aeo-wlt-local:v1" "localhost/aeo-wlt-pushed:v1" >/dev/null 2>&1
    cd /; rm -rf "$WORK"
}
trap cleanup EXIT

for t in "test/deliverer.ae:deliverer" "test/workloader.ae:workloader"; do
    srcf="${t%%:*}"; outf="${t##*:}"
    if ! ae build "$ROOT/$srcf" -o "$WORK/$outf" --lib "$ROOT/lib" >"$WORK/build-$outf.log" 2>&1; then
        echo "FAIL: $srcf did not build"; tail -15 "$WORK/build-$outf.log"; exit 1
    fi
done
if ! sh "$ROOT/tools/build-agent.sh" -o "$WORK/agent" >"$WORK/build-agent.log" 2>&1; then
    echo "FAIL: the agent did not build"; tail -15 "$WORK/build-agent.log"; exit 1
fi

PORT="${AEO_PORT:-$((20000 + $$ % 20000))}"; TOK="courier-$$"; BASE="http://127.0.0.1:$PORT"
KPORT=$((PORT + 1))
SECRET="s3cret-$$-value"
# this agent runs podman, so it keeps the real HOME (the image store); its
# delivery root, declarations and audit trail are under $WORK
env AEO_TRANSPORT=http AEO_BIND=127.0.0.1 AEO_PORT="$PORT" AEO_NODE=guest AEO_TOKEN="$TOK" \
    AEO_DELIVER_ROOT="$WORK/droot" AEO_WORKLOAD_ROOT="$WORK/wroot" AEO_AUDIT="$WORK/audit.log" \
    AEO_AGENT_SELF="$WORK/agent" AEO_CHILD_IMAGE="$IMG" "AEO_PORT_$N-standin=$KPORT" \
    "$WORK/agent" >"$WORK/agent.log" 2>&1 &
APID=$!
i=0
while ! curl -fsS "$BASE/health" >/dev/null 2>&1; do
    i=$((i + 1)); [ $i -gt 100 ] && { echo "FAIL: the agent never listened"; cat "$WORK/agent.log"; exit 1; }
    sleep 0.1
done

post()   { curl -sS --max-time 30 -X POST --data "$1" "$BASE/dispatch" 2>/dev/null; }
# poll `status` until it says up or failed (or 90 s pass); print the last reply
settle() {
    j=0; r=""
    while [ $j -lt 90 ]; do
        r="$(post "status $TOK $1")"
        if has "$r" " up" || has "$r" " failed"; then break; fi
        sleep 1; j=$((j + 1))
    done
    echo "$r"
}

echo "== 1. a declared dockerfile, with env, a delivered file and a health command"
printf 'the-private-artifact\n' > "$WORK/app.jar"
out="$("$WORK/deliverer" "$BASE" "$TOK" "$N-df" app.jar "$WORK/app.jar" 2>&1 | tail -1)"
want "$out" "OK " "a file is delivered for the node first"
DF="FROM $IMG
RUN echo built-from-the-declaration > /marker
CMD [\"sh\", \"-c\", \"sleep 8; touch /ready; sleep 600\"]"
out="$("$WORK/workloader" "$BASE" "$TOK" "$N-df" dockerfile "$DF" env "GREETING=hi there, you" env "PASSWORD=$SECRET" health "test -f /ready" 2>&1 | tail -1)"
want "$out" "OK held" "the agent takes the declaration"
rep="$(post "delegate $TOK $N-df")"
want "$rep" "pending" "delegate starts it in the background"
j=0; while [ $j -lt 120 ]; do [ "$(podman inspect -f '{{.State.Running}}' "aeo-$N-df" 2>/dev/null)" = "true" ] && break; sleep 0.5; j=$((j + 1)); done
rep="$(post "status $TOK $N-df")"
if podman exec "aeo-$N-df" test -f /ready 2>/dev/null; then
    echo "SKIP: the health command already passed when first looked at — running-but-not-healthy was not checked"
else
    want "$rep" "pending" "running but not yet healthy is pending, not up"
fi
rep="$(settle "$N-df")"
want "$rep" " up" "status says up once the health command passes"
got="$(podman exec "aeo-$N-df" cat /marker 2>&1)"
want "$got" "built-from-the-declaration" "what runs was built from the declared dockerfile"
got="$(podman exec "aeo-$N-df" sh -c 'echo "[$GREETING]"' 2>&1)"
want "$got" "[hi there, you]" "an env value with spaces and a comma arrives whole"
got="$(podman exec "aeo-$N-df" sh -c 'echo "$PASSWORD"' 2>&1)"
want "$got" "$SECRET" "the secret env value reaches the node"
got="$(podman exec "aeo-$N-df" cat /aeo/delivered/app.jar 2>&1)"
want "$got" "the-private-artifact" "the node reads what was delivered for it"
got="$(podman exec "aeo-$N-df" sh -c 'echo x > /aeo/delivered/app.jar; echo rc=$?' 2>&1)"
if has "$got" "rc=" && ! has "$got" "rc=0"; then pass "and cannot write there"; else fail "and cannot write there"; echo "  got: $got"; fi
got="$(podman inspect -f '{{.HostConfig.NetworkMode}}' "aeo-$N-df" 2>&1)"
want "$got" "host" "it is on the guest's own network, as on the ssh route"

echo "== 2. where the declaration is kept, and what is written about it"
[ "$(mode "$WORK/wroot")" = "700" ] && pass "the declarations directory is 0700" || fail "the declarations directory is $(mode "$WORK/wroot")"
[ "$(mode "$WORK/wroot/$N-df.spec")" = "600" ] && pass "the declaration is 0600" || fail "the declaration is $(mode "$WORK/wroot/$N-df.spec")"
[ "$(mode "$WORK/wroot/$N-df.log")" = "600" ] && pass "the start log is 0600" || fail "the start log is $(mode "$WORK/wroot/$N-df.log")"
AUD="$(cat "$WORK/audit.log")"
want "$AUD" "\"event\":\"workload\",\"detail\":\"from=dockerfile inline env=2 health=yes\"" "the audit trail says what was declared"
wantno "$AUD" "$SECRET" "the audit trail has no env value"
wantno "$(cat "$WORK/agent.log")" "$SECRET" "the agent's log has no env value"
wantno "$(cat "$WORK/wroot/$N-df.log")" "$SECRET" "the start log has no env value"
wantno "$(cat "$WORK/wroot/$N-df.spec")" "$SECRET" "the kept declaration does not show it in the clear (hex)"
out="$("$WORK/agent" audit 2>&1)"; out="$(AEO_AUDIT="$WORK/audit.log" "$WORK/agent" audit 2>&1)"
want "$out" "INTACT" "the agent's audit chain verifies"

echo "== 3. a declared entrypoint: a program and a base image"
out="$("$WORK/workloader" "$BASE" "$TOK" "$N-ep" entrypoint "echo from-the-entrypoint > /tmp/said; sleep 600" base "$IMG" ep_file "run.sh" ep_run "sh" 2>&1 | tail -1)"
want "$out" "OK held" "the agent takes it"
rep="$(post "delegate $TOK $N-ep")"
rep="$(settle "$N-ep")"
want "$rep" " up" "it comes up (no health command: running is up)"
got="$(podman exec "aeo-$N-ep" cat /tmp/said 2>&1)"
want "$got" "from-the-entrypoint" "the declared program is what runs"

echo "== 4. refusals: each keeps nothing"
SP="image:$(printf '%s' "$IMG" | od -An -tx1 | tr -d ' \n')"
rep="$(post "workload $TOK $N-r1 $SP")"
want "$rep" "refused:unsealed" "an unsealed declaration is refused"
out="$("$WORK/workloader" "$BASE" "not-the-token" "$N-r2" image "$IMG" 2>&1 | tail -1)"
want "$out" "ERR" "a wrong token is refused"
out="$("$WORK/workloader" "$BASE" "$TOK" "$N-r3" image "$IMG" volume "/:/host" 2>&1 | tail -1)"
want "$out" "refused:unknown-key" "a field the agent does not know is refused, not skipped"
out="$("$WORK/workloader" "$BASE" "$TOK" "$N-r4" image "$IMG" env "--privileged" 2>&1 | tail -1)"
want "$out" "refused:bad-env" "an env item that is an engine flag is refused"
out="$("$WORK/workloader" "$BASE" "$TOK" "$N-r5" env "A=1" 2>&1 | tail -1)"
want "$out" "refused:nothing-to-run" "a declaration with nothing to run is refused"
out="$("$WORK/workloader" "$BASE" "$TOK" "../$N-r6" image "$IMG" 2>&1 | tail -1)"
want "$out" "refused:bad-node" "a node name that is a path is refused"
left="$(ls "$WORK/wroot" | grep -c -- "-r[0-9]")"
[ "$left" -eq 0 ] && pass "no refused declaration was kept" || fail "$left refused declaration(s) were kept"
want "$(cat "$WORK/audit.log")" "workload-refuse" "refusals are audited"

echo "== 5. a workload that does not stay up says failed"
out="$("$WORK/workloader" "$BASE" "$TOK" "$N-exits" image "$IMG" 2>&1 | tail -1)"    # the image's own command exits at once
rep="$(post "delegate $TOK $N-exits")"
rep="$(settle "$N-exits")"
want "$rep" " failed" "a container that exits is failed"
out="$("$WORK/workloader" "$BASE" "$TOK" "$N-badbuild" dockerfile "FROM $IMG
RUN exit 7" 2>&1 | tail -1)"
rep="$(post "delegate $TOK $N-badbuild")"
rep="$(settle "$N-badbuild")"
want "$rep" " failed" "a build that fails is failed"
podman container exists "aeo-$N-badbuild" && fail "a failed build starts nothing" || pass "a failed build starts nothing"

echo "== 6. undelegate removes the container, the declaration and the build files"
rep="$(post "undelegate $TOK $N-df")"
want "$rep" " down" "undelegate reports down"
podman container exists "aeo-$N-df" && fail "the container is gone" || pass "the container is gone"
[ ! -e "$WORK/wroot/$N-df.spec" ] && [ ! -e "$WORK/wroot/$N-df.ctx" ] && [ ! -e "$WORK/wroot/$N-df.state" ] \
    && pass "the declaration and build files are gone" || fail "declaration or build files remain: $(ls "$WORK/wroot")"
[ ! -e "$WORK/droot/$N-df" ] && pass "what was delivered for it is gone" || fail "what was delivered for it remains"
podman image exists "localhost/aeo-wl-$N-df:latest" && fail "the image built from the declaration is gone" || pass "the image built from the declaration is gone"
want "$(cat "$WORK/audit.log")" "workload-remove" "the removal is audited"
rep="$(post "status $TOK $N-df")"
wantno "$rep" " up" "status no longer says up"
rep="$(post "present $TOK $N-df")"
want "$rep" " absent" "present says the container is absent"
rep="$(post "present $TOK $N-ep")"
want "$rep" " present" "and present for one that is still there"

echo "== 7. with no declaration, delegate starts the old stand-in"
rep="$(post "delegate $TOK $N-standin")"
want "$rep" "pending" "delegate is accepted"
j=0; while [ $j -lt 60 ]; do podman container exists "aeo-$N-standin" 2>/dev/null && break; sleep 0.5; j=$((j + 1)); done
sleep 1
if [ "$(podman inspect -f '{{.State.Running}}' "aeo-$N-standin" 2>/dev/null)" != "true" ] \
    && has "$(podman logs "aeo-$N-standin" 2>&1)" "error while loading shared libraries"; then
    echo "SKIP: the host-built agent cannot run inside $IMG — the stand-in was not exercised"
else
    got="$(podman inspect -f '{{.Config.Cmd}} {{.Config.Entrypoint}}' "aeo-$N-standin" 2>&1)"
    want "$got" "aeo-agent" "what runs is the stand-in (an agent in the stock image)"
fi
# the stand-in is not the agent's to remove by declaration; stop it the way
# podman 3 and 4 both accept
post "undelegate $TOK $N-standin" >/dev/null
post "undelegate $TOK $N-ep" >/dev/null
post "undelegate $TOK $N-exits" >/dev/null
post "undelegate $TOK $N-badbuild" >/dev/null

echo "== 8. the runner refuses, before anything starts, a nested node it cannot carry"
# no VM is needed: the composition alone decides this, so nothing is booted
cat > "$WORK/uncarried.ae" <<AEOEOF
import compose (system, kvm_vm, container)
import compose (cpus, memory, image, command, limit, limit_maxproc)
exports ( aeo_orchestration )
aeo_orchestration() {
    system("aeowlpre") {
        vm = kvm_vm("$N-vm") {
            cpus(1)
            memory("512M")
            image("/nonexistent/disk.qcow2")
            ctr = container("$N-nested") {
                image("$IMG")
                command("sleep 600")
                limit("$N-nested") { limit_maxproc(32) }
            }
        }
    }
}
AEOEOF
if ae build "$ROOT/bin/aeo.ae" -o "$WORK/aeo" --lib "$ROOT/lib" >"$WORK/build-aeo.log" 2>&1; then
    out="$(AEO_AGENT_PATH=1 AEO_HOME="$ROOT" AEO_WORK="$WORK/stage" "$WORK/aeo" up "$WORK/uncarried.ae" --no-supervisor 2>&1)"; rc=$?
    want "$out" "REFUSED — a container in guest '$N-vm'" "the nested node is refused"
    want "$out" "command() limit{}" "and the refusal names what would have been dropped"
    want "$out" "nothing was started" "nothing was started"
    [ "$rc" -ne 0 ] && pass "aeo up exits non-zero ($rc)" || fail "aeo up exited 0"
    wantno "$out" "lingering" "the teardown of a tree that never started calls nothing lingering"
    J="$(cat "$(ls "$WORK"/.aeo/reports/*-up.json | tail -1)")"
    want "$J" "refused before anything started" "the run report gives the reason"
    want "$J" "\"name\":\"$N-vm\",\"system\":\"aeowlpre\",\"kind\":\"kvm\",\"outcome\":\"not-attempted\"" "and the guest VM was never attempted"
else
    tail -5 "$WORK/build-aeo.log"; fail "the front door did not build"
fi

echo "== 9. a PUSHED image: the agent loads the archive, removes it, and runs the image"
PTAG="localhost/aeo-wlt-pushed:v1"
printf 'FROM %s\nRUN echo from-the-pushed-image > /pushed\nCMD ["sh", "-c", "sleep 600"]\n' "$IMG" > "$WORK/Dockerfile.push"
if podman build -q -t "$PTAG" -f "$WORK/Dockerfile.push" "$WORK" >"$WORK/push-build.log" 2>&1 \
    && podman save -o "$WORK/pushed.tar" "$PTAG" >>"$WORK/push-build.log" 2>&1 \
    && podman rmi -f "$PTAG" >>"$WORK/push-build.log" 2>&1; then
    podman image exists "$PTAG" && fail "the image is gone from the engine before the push" || pass "the image is gone from the engine before the push"
    out="$("$WORK/deliverer" "$BASE" "$TOK" "$N-push" aeo-image-0.tar "$WORK/pushed.tar" 2>&1 | tail -1)"
    want "$out" "OK " "the archive goes down the delivery channel"
    out="$("$WORK/workloader" "$BASE" "$TOK" "$N-push" image "$PTAG" load aeo-image-0.tar pull never 2>&1 | tail -1)"
    want "$out" "OK held" "the declaration names the archive to load, and forbids a pull"
    rep="$(post "delegate $TOK $N-push")"
    rep="$(settle "$N-push")"
    want "$rep" " up" "the node comes up from the pushed image"
    got="$(podman exec "aeo-$N-push" cat /pushed 2>&1)"
    want "$got" "from-the-pushed-image" "what runs is the pushed image"
    [ ! -e "$WORK/droot/$N-push/aeo-image-0.tar" ] && pass "the archive was removed after the load" || fail "the archive is still in the delivery directory"
    got="$(podman exec "aeo-$N-push" ls /aeo/delivered 2>&1)"
    wantno "$got" "aeo-image" "the node does not see its own image archive"
    want "$(cat "$WORK/audit.log")" "\"event\":\"image-load\"" "the load is audited"
    post "undelegate $TOK $N-push" >/dev/null
    podman rmi -f "$PTAG" >/dev/null 2>&1
else
    tail -5 "$WORK/push-build.log"; fail "could not build and save the image to push"
fi

echo "== 10. a guest that may not pull says so at once when its image is absent"
out="$("$WORK/workloader" "$BASE" "$TOK" "$N-absent" image "localhost/aeo-wlt-not-there:v9" pull never 2>&1 | tail -1)"
want "$out" "OK held" "the declaration is taken"
t0=$(date +%s)
rep="$(post "delegate $TOK $N-absent")"
rep="$(settle "$N-absent")"
t1=$(date +%s)
want "$rep" "failed:image-absent" "status gives the reason: the image is absent and may not be pulled"
[ $((t1 - t0)) -lt 20 ] && pass "and says so quickly ($((t1 - t0))s), not after a pull times out" || fail "it took $((t1 - t0))s"
podman container exists "aeo-$N-absent" && fail "nothing was started" || pass "nothing was started"
post "undelegate $TOK $N-absent" >/dev/null
out="$("$WORK/workloader" "$BASE" "$TOK" "$N-badload" image "$IMG" load "../../etc/passwd" 2>&1 | tail -1)"
want "$out" "refused:bad-load" "a load that is a path is refused"

echo "== 11. push_image() through the front door: a local container"
LTAG="localhost/aeo-wlt-local:v1"
printf 'FROM %s\nRUN echo local-push > /pushed\nCMD ["sh", "-c", "sleep 600"]\n' "$IMG" > "$WORK/Dockerfile.local"
if [ -x "$WORK/aeo" ] && podman build -q -t "$LTAG" -f "$WORK/Dockerfile.local" "$WORK" >"$WORK/local-build.log" 2>&1 \
    && podman save -o "$WORK/local.tar" "$LTAG" >>"$WORK/local-build.log" 2>&1 \
    && podman rmi -f "$LTAG" >>"$WORK/local-build.log" 2>&1; then
    aeo() { AEO_HOME="$ROOT" AEO_WORK="$WORK/stage" "$WORK/aeo" "$@" 2>&1; }
    cat > "$WORK/pushlocal.ae" <<AEOEOF
import compose (system, container)
import compose (image, push_image)
exports ( aeo_orchestration )
aeo_orchestration() {
    system("aeowlpush") {
        container("$N-local") {
            push_image("$WORK/local.tar")
            image("$LTAG")
        }
    }
}
AEOEOF
    out="$(aeo up "$WORK/pushlocal.ae" --no-supervisor)"; rc=$?
    [ "$rc" -eq 0 ] && pass "aeo up exits 0" || { fail "aeo up exited $rc"; echo "$out" | tail -8; }
    want "$out" "image archive loaded into the host engine" "the host engine loaded the archive"
    got="$(podman exec "$N-local" cat /pushed 2>&1)"
    want "$got" "local-push" "the node runs the pushed image (it was not in the engine, and no registry has it)"
    want "$(cat "$WORK/.aeo/audit.log")" "\"event\":\"image-push\"" "the push is audited"
    want "$(cat "$WORK/.aeo/audit.log")" "sha256=$(sha256sum "$WORK/local.tar" | cut -d' ' -f1) route=local" "with the archive's sha256"
    out="$(aeo down "$WORK/pushlocal.ae" --no-supervisor)"
    podman rm -f "$N-local" >/dev/null 2>&1; podman rmi -f "$LTAG" >/dev/null 2>&1

    sed "s|$WORK/local.tar|$WORK/not-there.tar|" "$WORK/pushlocal.ae" > "$WORK/pushmissing.ae"
    out="$(aeo up "$WORK/pushmissing.ae" --no-supervisor)"; rc=$?
    want "$out" "push_image(): $WORK/not-there.tar is not there" "a missing archive refuses the node"
    want "$out" "nothing was started" "before anything starts"
    [ "$rc" -ne 0 ] && pass "aeo up exits non-zero" || fail "aeo up exited 0"

    cat > "$WORK/pushssh.ae" <<AEOEOF
import compose (system, kvm_vm, container)
import compose (cpus, memory, image, push_image)
exports ( aeo_orchestration )
aeo_orchestration() {
    system("aeowlpushssh") {
        vm = kvm_vm("$N-vm2") {
            cpus(1)
            memory("512M")
            image("/nonexistent/disk.qcow2")
            ctr = container("$N-nested2") {
                push_image("$WORK/local.tar")
                image("$LTAG")
            }
        }
    }
}
AEOEOF
    out="$(aeo up "$WORK/pushssh.ae" --no-supervisor)"; rc=$?
    want "$out" "push_image(): no route" "a nested container NOT on the agent route refuses a pushed image"
    want "$out" "nothing was started" "before anything starts"
else
    tail -5 "$WORK/local-build.log" 2>/dev/null; fail "could not prepare the local push (front door or image build)"
fi

echo
if [ "$fails" -eq 0 ]; then
    echo "workload-live: all passed  ($(uname -m), $(podman --version), $(ae version 2>/dev/null | head -1))"
    exit 0
fi
echo "workload-live: $fails FAILED"
exit 1
