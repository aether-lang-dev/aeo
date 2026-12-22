# REPLY: deliver() fleet proof

**From**: Claude on Paul's Mac, with the lab lanes, 2026-12-22.
**Against**: aeo `72ff8fd` (deliver() at `23b2697`), synced to each box with
`aelane`. Nothing pulled or downloaded; no aeo source edited.

## Summary

- Item 1 ran on five boxes. `spec_deliver.ae` is 18/18 on all five (arm64
  Linux needs a non-root user, see below). `deliver-live.sh` is all-pass on
  ae-x64 (51) and the arm64 container (28 run, 2 SKIP).
- Item 3 ran: 600 MB from cachyos to an agent on ae-x64 over the LAN,
  byte-identical, in 108.7 s. The agent's peak RSS was 29.8 MB.
- Item 4 ran: bwrap on cachyos, through the front door.
- Item 2 did not run. No box has a VM base image, and the limits ruled out
  downloading one. What it needs is below.
- Two real faults turned up. Neither is in deliver itself:
  - **The audit chain fails open** when `sha256sum` is not on PATH (macOS,
    FreeBSD).
  - **A6's child cannot start on cachyos.** The agent binary mounted into
    the child links the host's OpenSSL 4, and debian:stable-slim does not
    have it.

## Item 1, per box

| Box | OS / arch / libc | ae | deliver-live (P/F/SKIP) | SKIPs | A1, 41 MB | spec_deliver |
|---|---|---|---|---|---|---|
| ae-x64 | Ubuntu 22.04, kernel 6.8, x86_64, glibc 2.35, podman 3.4.4 | 0.1002.0 | **51 / 0 / 0** | none | 4 s | 18 passing |
| cachyos | CachyOS rolling, kernel 7.3.8, x86_64, glibc 2.44, podman 6.2.1 | 0.1010.0 | 50 / **1** / 0 (twice, same) | none | 3 s (both runs) | 18 passing |
| ghostbsd | FreeBSD 15.1-RELEASE-p6, amd64, FreeBSD libc | 0.1016.0 (*) | 27 / **1** / 2 | A6, B: image absent | 3 s | 18 passing |
| Mac | macOS (Darwin 27.4.0), arm64, libSystem | 0.1010.0 | 27 / **1** / 2 | A6, B: image absent (**) | 1 s | 18 passing |
| aether-linux | Ubuntu 22.04 container, arm64 (aarch64), glibc 2.35, podman machine on the Mac | 0.1016.0 (***) | **28 / 0 / 2** | A6, B: no podman in the container | 2 s | 17 / **1** as root; **18** as `nobody` |

\(*) ghostbsd's installed `ae` is 0.973.0, below AETHER_PIN 0.985.0. The run
used the lab tree's `~/aether-lab/aether/build/ae` (0.1016.0, already built
there), with `AETHER_HOME` pointing at that tree.
\(**) The Mac's OrbStack `docker` does not have debian:stable-slim. Its podman
machine was stopped, and its image store was not checked for Part B.
\(***) The container's installed `ae` is 0.891.0. I built aether `v0.1016.0`
from `git archive` of the local tag in a scratch directory inside the
container (7 s), then removed it.

No musl host was available, so none was run.

### Failures, with output

**cachyos, A6** ("the child reads it at /aeo/delivered/kid.txt"):

```
FAIL: the child reads it at /aeo/delivered/kid.txt
  wanted: for-the-child
  got:    Error: can only create exec sessions on running containers: container state improper
PASS: the child cannot write there
```

The cause is in the environment, not in deliver. The agent mounts its own
binary (`AEO_AGENT_SELF`) into `AEO_CHILD_IMAGE` and runs it there. Built on
cachyos, that binary links `libssl.so.4` (OpenSSL 4), and debian:stable-slim
(trixie, glibc 2.41) ships OpenSSL 3. Repro on cachyos:

```
ae build bin/aeo-agent.ae -o agent --lib lib
podman run --rm -v $PWD/agent:/aeo-agent:ro -e AEO_BOOT_NOOP=1 \
    docker.io/library/debian:stable-slim /aeo-agent
# /aeo-agent: error while loading shared libraries: libssl.so.4: cannot open shared object file
```

Three things follow from it:
- The agent's bring-up log (`/tmp/aeo-child-<child>.log`) says `run-ok`,
  because `podman run -d` returned 0, and `delegate` answered `report`. The
  child died at once and nothing said so.
- The test's next check, "the child cannot write there", passes vacuously
  when the exec itself fails. `wantno rc=0` matches an error message too.
- Item 2's guest agent must not be built on cachyos for a Debian guest; build
  it on ae-x64 (glibc 2.35, OpenSSL 3), which A6 passes on.

**Mac and ghostbsd, A4** ("the chain still verifies"):

```
FAIL: the chain still verifies
  wanted: INTACT
  got:    /bin/sh: sha256sum: command not found
aeo-agent: audit trail .../home/.aeo/agent-audit.log
  chain:   audit: CHAIN BROKEN at entry 1 — prev mismatch (line says GENESIS, expected )
```

This is a real bug, in `lib/audit/module.ae` `_sha()`, which is not
deliver-specific. `_sha()` shells out to `sha256sum`. On macOS and FreeBSD
that tool is in `/sbin`, and the test runs the agent with
`env -i PATH=/usr/bin:/bin`. When the pipeline fails, `_sha()` returns "".
The writer then records every entry as `prev=GENESIS hash=` (empty), so the
tip reads as empty and every new line starts a fresh "chain". The verifier
fails open as well: it recomputes "" and compares it with the claimed "".
A one-entry trail therefore says INTACT, which is why A2 passed on both
boxes; only from the second entry does it report BROKEN. Repro on the Mac:

```
ae build bin/aeo-agent.ae -o agent --lib lib && ae build test/deliverer.ae -o deliverer --lib lib
head -c 3000000 /dev/urandom > f.bin
env -i PATH=/usr/bin:/bin HOME=$PWD/home AEO_TRANSPORT=http AEO_BIND=127.0.0.1 AEO_PORT=27771 \
    AEO_NODE=h AEO_TOKEN=t0k AEO_BOOT_NOOP=1 ./agent &
./deliverer http://127.0.0.1:27771 t0k web a.bin f.bin
./deliverer http://127.0.0.1:27771 t0k web b.bin f.bin
grep -o 'prev=[^ ]* hash=[^ "]*' home/.aeo/agent-audit.log    # prev=GENESIS hash=   (twice)
env -i PATH=/usr/bin:/bin HOME=$PWD/home ./agent audit        # CHAIN BROKEN at entry 1
env -i PATH=/usr/bin:/bin:/sbin HOME=$PWD/home ./agent audit  # CHAIN BROKEN at entry 0 (claims "")
```

The trail is written with no integrity, and nothing says so at write time.
An agent under launchd or rc(8) with `/sbin` on PATH would not hit it, but a
hash that cannot be computed should refuse the write, not record "". Not
fixed, as asked. Two possible directions: hash in-process (lib/deliver
already computes sha256 for the files), or treat an empty digest as an
error in `_sha()` and in the verifier.

**aether-linux, spec_deliver as root:**

```
the local route
      FAIL: the placed file cannot be opened for writing: expected truthy, got 0
    ✗ places a read-only copy with the source's digest
```

The container runs as uid 0, and root's DAC override opens a 0444 file for
writing. The spec assumes a non-root user. The same built spec binary, run
as `nobody` (`setpriv --reuid=nobody`), gives 18 passing. deliver-live's A1
checks the mode, not an open, so it passed as root.

## Item 2: the runner's agent route — NOT RUN

No box has a VM base image. A search of `~` and `/var/lib/libvirt` for
qcow2/img/raw files over 50 MB found nothing on cachyos or ae-x64; `virsh
list --all` is empty. To run it, Paul would need to decide on:

- **Host: cachyos.** It has /dev/kvm, qemu-system-x86_64, 15 GB RAM and
  327 GB free. It has `xorriso` but no `mkisofs` (`lib/driver_vm` calls
  `mkisofs`; `xorrisofs`/a symlink would do) and no `qemu-img` (the
  hand-run script uses it for the overlay disk). ae-x64 has /dev/kvm
  (nested) but no qemu at all.
- **Image:** the Debian 12 `debian-12-genericcloud-amd64.qcow2`, about
  330 MB from cloud.debian.org, as `test/real-nested-vm-container.sh`
  expects (`~/aeo-images/debian-genericcloud.qcow2`).
- **In the guest:** podman (an apt install, roughly 100 MB of packages,
  unless it is baked in). The child image can be carried in with `podman
  save` of the debian:stable-slim already on cachyos or ae-x64, so no pull.
- **Guest agent:** built on ae-x64, not on cachyos, because of the
  libssl.so.4 problem above.

The open question in the ask stays open: does `aeo down` send a `halt` to a
guest's agent for a nested node, so that the delivered file goes with it?

## Item 3: two real hosts — RAN

- **Agent:** ae-x64, `AEO_BIND=0.0.0.0`, port 29455, a random test token,
  started under `/usr/bin/time -v`.
- **Sender:** `test/deliverer.ae`, built and run on cachyos; both boxes on
  the same 192.168.0.x LAN.
- **The file:** 600 MiB (629145600 bytes) from `/dev/urandom`.

| | |
|---|---|
| result | `OK 00a860b1…12455e 629145600`; the agent's sha256 matches; 0444 file in a 0700 dir; audit chain INTACT (sha256sum is on PATH on Linux) |
| wall time | **108.7 s** (≈ 5.8 MB/s) |
| agent peak RSS | **29 852 KB** (`Maximum resident set size`) |
| agent CPU | user 28.2 s + sys 4.7 s over 2:05 of agent life: 26 % |

The transfer uses about 5.8 MB/s of a gigabit LAN, and neither side is CPU
bound. A 100 MB rerun took 18.5 s wall: the sender used 4.7 s of CPU and the
agent about 5 s. So roughly 9 s, or about 90 ms per 1 MiB chunk, is spent
waiting. That fits TODO.md's "one curl process per chunk" (a process spawn
plus a new connection per chunk). I did not profile it further. Memory is
flat: 30 MB peak for 600 MB, so the agent streams and does not buffer the
file. Both agents were stopped by PID, and the large files and lab
directories were deleted.

## Item 4: the local route on another kind — RAN (bwrap, cachyos)

`aeo up --no-supervisor` of a `bwrap("aeodp-bw")` node with `deliver(<file>,
"app.jar")`. Its command read the file and tried to write:

```
bwrap-delivered-artifact
-r--r--r-- 1 paul paul 25 Dec 22 17:12 app.jar
WRITE-REFUSED
CREATE-REFUSED
```

- `aeo up` exits 0, and the run report says `up ok`.
- The audit has `deliver … sha256=ef959f1b… route=local`, and `aeo audit`
  says INTACT.
- `aeo down` removes `.aeo/delivered/aeodp-bw` and audits `deliver-remove`.
- No sandbox is left, and the systemd unit is inactive.

One cosmetic issue: `up` prints `cat: /tmp/aeo-bwrap-aeodp-bw.pid: No such
file or directory` before the sandbox writes its pidfile.

nspawn, lxc and kvm were not run. nspawn needs a rootfs and root, lxc on
ae-x64 needs a template download, and kvm needs the image from item 2.

## Not news, confirmed

- SELinux: none of these boxes runs it (Ubuntu, CachyOS, FreeBSD, macOS), so the missing `:Z` was not
  exercised.

## Re-run after 653aeb2

Same boxes, same `ae` per box as above. There were no old audit trails of mine
left to delete: each earlier run's `$WORK` was removed by the test, and the
repro directory was deleted with it.

| Box | Run | Result |
|---|---|---|
| Mac | deliver-live | **28 / 0 / 2**: all passed, A4 now passes; A6 and B SKIP (image absent) |
| Mac | spec_audit | 10 passing |
| ghostbsd | deliver-live | **28 / 0 / 2**: all passed, A4 now passes; A6 and B SKIP (image absent) |
| ghostbsd | spec_audit | 10 passing |
| cachyos | deliver-live | **49 / 0 / 1**: all passed; A6 SKIP: `the host-built agent cannot run inside docker.io/library/debian:stable-slim (/aeo-agent: error while loading shared libraries: libssl.so.4: ...)`; Part B all pass |
| aether-linux (arm64, as root) | spec_deliver | 18 passing, 1 skipped (`the placed file cannot be opened for writing`, skipped: running as root) |

All three fixes hold on the boxes that showed the faults. Still open, as
TODO.md says: the agent's child bring-up reports `run-ok` when the child
dies at once.

## Case A: KVM agent route (9f07f11)

cachyos (x86_64, KVM, qemu-system-x86_64), 2026-12-22, aeo `9f07f11`, front
door built there with ae 0.1010.0. The guest is Debian 12 genericcloud
(`debian-12-genericcloud-amd64.qcow2`, SHA512 checked, kept in
`~/aether-lab/aeo-deliver-proof/` on cachyos for re-runs). I booted it once by
hand, apt-installed podman 4.3.1 in it, and loaded debian:stable-slim with
`podman save | podman load` (no registry pull). I kept that as
`kvm/base-podman.qcow2`, and each run got a fresh copy of it.

The guest agents were built on ae-x64 (glibc 2.35, OpenSSL 3):
- `aeo-agent-new` at 9f07f11, which has `undelegate`;
- `aeo-agent-old` at d2b52a7, which does not.

The composition is `kvm_vm("aeodpvm")` holding `container("aeodpctr")`, with
`deliver(<5 MB file>, "app.jar")`. The run environment:
- `AEO_AGENT_PATH=1` and `AEO_AGENT_PORT_aeodpvm=29460`;
- `AEO_TOKEN_aeodpvm` set to a random token;
- `AEO_AGENT_BIN` pointing at the guest agent.

The driver's `mkisofs` came from a shim in the lab dir (`exec xorriso -as
mkisofs "$@"`). Nothing was installed on cachyos.

It took **three workarounds** to get the route to run, each for a real bug
(B1 to B3 below). None was a code change:
- `health("curl -fsS --max-time 3 http://127.0.0.1:29460/health")` on the
  kvm_vm (B1);
- `depends("aeodpvm")` on the container;
- a seed of my own via `AEO_SEED_aeodpvm`: the driver's own user-data with
  `HOME=/root` added to the agent's environment (B2).

### Results

1. **aeo up: PASS (with the workarounds).** `up ok`, 37 s from a cold boot.
   In the guest:
   - `podman exec aeo-aeodpctr sha256sum /aeo/delivered/app.jar` gives
     `7841d0b4…7e5a69`, the source's sha256.
   - The file is `-r--r--r--`. Writing it and creating beside it both say
     `Read-only file system`.
   - `/root/.aeo/delivered/aeodpctr` is 0700.
   - The guest agent's audit has `deliver name=app.jar bytes=5000000
     sha256=7841d0b4…7e5a69`, and `aeo-agent audit` says INTACT.
   - The host audit has the same sha256 with `route=agent`.
2. **Wrong token: PASS.** The VM was booted with the couriered token and the
   runner was given another one:
   ```
   aeo: [aeodpctr] up failed: aeo: [aeodpctr] REFUSED — deliver(): agent at http://127.0.0.1:29460 did not take put-begin: refused (unauthorized)
   ```
   - The run report says `up failed`, and the host audit has
     `deliver-refuse`.
   - Booting the disk afterwards: `podman ps -a` is empty, and there is no
     `/root/.aeo/delivered`.
   - The guest agent wrote no audit entry for the refusal.
3. **aeo down: FAIL.**
   ```
   aeo: [aeodpctr] WARNING still present after without window (2000ms) — lingering
   aeo: run report: down failed -> ...
   ```
   The report has the container `lingering` with `call_ms: null`, and the VM
   `halted`. Booting the disk afterwards:
   - `aeo-aeodpctr` is still there (state `Created`).
   - `/root/.aeo/delivered/aeodpctr` is still there.
   - The audit has no `deliver-remove`.
   - `undelegate` was never sent (B3).
   - `aeo down` exited 0 although its report says failed.

   To run the runner's undelegate code at all, I used `aeo restart aeodp.ae
   aeodpctr`, which goes through `driver_down`:
   ```
   down: aeo: guest 'aeodpvm' agent did not answer undelegate 'aeodpctr' (an agent older than this verb answers nothing)
   up FAILED: aeo: [aeodpctr] REFUSED — deliver(): agent at http://127.0.0.1:29460 did not place app.jar: refused:cannot-place
   ```
   The agent DID the undelegate:
   - the container is gone from `podman ps -a`;
   - the audit has `deliver-remove`;
   - the chain is INTACT.

   But the reply came too late (B4), and the re-delivery that followed lost
   a race with it (B5).
4. **Old agent (d2b52a7): the down is not reported gone.**
   - `aeo restart` says `did not answer undelegate` within 1 s, as intended.
   - `aeo down` reports `down failed` with the container `lingering`. That
     outcome is right, but only because of B3: undelegate is never sent from
     `aeo down` with the old agent or the new one.
   - Exit code 0 again.

### Bugs (runner/agent changes described, not made)

- **B1. The kvm VM is promoted "up" about 1 s after qemu starts, long before
  its agent answers.**
  - `_batchable()` (lib/aeo/runner.ae) returns 1 for any kind with a
    pidfile. A kvm_vm's readiness is therefore the batched `kill -0`, and
    `driver_vm.probe`'s agent-path `/health` check never runs.
  - `delegate` hid this with its own 40×3 s retry. `_deliver_agent` runs
    first and has no retry, so on a fresh VM every deliver is refused with
    `did not take put-begin: no answer`. Even with `depends("aeodpvm")` it
    passed only once in three runs.
  - Change: in `_batchable`, return 0 for `kvm`/`bhyve` when
    `_agent_path_on()` is 1, so the per-node probe with the agent /health
    runs.
  - Belt and braces: have `_deliver_agent` wait for the agent's `/health`
    with the same bound as `agent_delegate_at`'s retry, which also covers
    proxmox, where the IP can come before the agent.
- **B2. A seed-booted guest agent has no HOME, so it refuses every
  delivery.** The reply is `refused:no-root`, and there is no agent audit
  trail at all.
  - cloud-init's runcmd runs without HOME, so `deliver.root()` returns "".
  - Change: `build_agent_seed` (lib/driver_vm) should add
    `HOME=/root`, or explicit `AEO_DELIVER_ROOT=/var/lib/aeo/delivered
    AEO_AUDIT=/var/lib/aeo/agent-audit.log`, to the agent's env in the
    runcmd.
- **B3. `aeo down` never sends undelegate.**
  - `_engine_downable()` returns 1 for a container nested in a kvm or
    proxmox_vm guest; it only exempts bhyve, via `_in_bhyve_guest`. So the
    container is swept by the HOST's `down_many` and never reaches
    `driver_down`, where 9f07f11 put the undelegate.
  - Change: exempt any container whose host is bhyve, kvm or proxmox_vm.
    For example, generalise `_in_bhyve_guest` to "has a host whose kind is
    a VM".
  - Related: `aeo down` exits 0 when its report says `down failed`.
- **B4. undelegate's reply outruns the runner's 10 s curl.**
  - The child's PID 1 is `/aeo-agent`, which ignores SIGTERM, so the
    agent's `podman rm -f` waits out podman's 10 s stop timeout. Measured
    in the guest: 10.45 s, `StopSignal SIGTERM failed to stop container …
    in 10 seconds, resorting to SIGKILL`.
  - `_agent_post` uses `curl --max-time 10`, so a successful undelegate
    reads as "did not answer", and the down is reported failed.
  - Change: the agent's `_child_remove` uses `podman rm -f -t 0`, or the
    child runs with `--init`, or the agent handles SIGTERM. And/or the
    runner gives undelegate a longer timeout.
- **B5. A delivery that arrives during an undelegate is lost.** After B4's
  timeout, restart's re-deliver ran while the agent was still inside
  undelegate. `_deliver_forget` then removed the node dir under the
  in-flight transfer, and `put-end` failed `cannot-place`. Fixing B4
  removes the trigger. The agent could also refuse a `put-begin` for a node
  with an undelegate in progress.
- Minor:
  - The guest agent does not audit a put-begin refused for a wrong token.
    Only the host's `deliver-refuse` records it.
  - `lib/driver_vm` calls `mkisofs` by name. Hosts that have only
    `xorriso` (cachyos) need a shim.

### Left on cachyos

In `~/aether-lab/aeo-deliver-proof/`, for re-runs:
- the Debian image and SHA512SUMS;
- `kvm/base-podman.qcow2` (1.1 GB, podman and debian:stable-slim loaded);
- both agents, the seeds, the lab ssh key and the composition.

No VM, unit, port, container, tap or `/tmp/aeo-seed-aeodpvm*` is left. (User
NIC only; no taps were made.)

## Case B: GhostBSD bhyve -> podman (9f07f11)

ghostbsd (FreeBSD 15.1-RELEASE-p6 amd64, vm-bhyve, pf), 2026-12-22, aeo
`9f07f11` synced with `aelane`. The front door was built there with the lab
tree's ae 0.1016.0. The shape is the one Paul asked for: the FreeBSD host runs
`aeo up`, which starts bhyve Linux VMs, with a podman container in each,
orchestrated from the host itself.

The composition is `examples/silly_addition_bhyve_podman_deliver.ae`. It is
the original bhyve example with:
- `deliver(<app.py>, "app.py")` added to the `app` container;
- the VMs renamed `dlv_db_vm` and `dlv_python_vm`;
- the declarative tap grants pointed away from tap0/tap1, which belong to
  the running aeo-base and aeo-fbsd.

The original example is unchanged. The run environment:
- `AEO_AGENT_PATH=1`;
- `AEO_TOKEN_<vm>` set to a random token per VM;
- `AEO_AGENT_PORT_<vm>` set to 19461/19462;
- `AEO_LINUX_AUTOINSTALL=0`;
- `--no-supervisor`.

**Guests.** Each VM was made by hand from the jammy cloud image already in
`/zroot/vm/.img`, with `vm create -t linux-nat … -s 8G` and a cloud-init that
installs podman. The guest agent was built on ae-x64 at 9f07f11 (ae
0.1002.0, glibc 2.35, links libssl.so.3). It was planted offline into the
disk as a systemd unit, with `HOME=/root`, the per-VM token and
`AEO_BIND=0.0.0.0`, using the same mdconfig + fuse-ext2 route as
`test/patch-static-ip.sh`. That script then gave the guest its static IP.

Each guest was booted once, so cloud-init installed podman 3.4.4, then
`podman pull debian:stable-slim` ran inside it. After that the VM was
stopped. The ipam file `.aeo/silly_addition_cache.ips` was pre-written with
.231 and .232, away from aeo-base's .50. A 127.0.0.1 TCP forwarder (python3,
already on the box) took 19461 and 19462 to each guest's :9450, as a stand-in for
kvm's hostfwd (see C2).

Nothing was downloaded to or installed on the host, and no NIC or the
aeonat switch was touched. The BE `aeo-deliver-pre` was taken first, and
pf flushes of my two anchors were set on a 60-minute timer. Afterwards:
- the VMs and datasets were destroyed;
- the taps (tap2/tap3, made by vm-bhyve) went with them;
- the anchors were empty after `down`, and I deleted my
  `/etc/pf.anchors/aeo-dlv_*` files;
- the timer and the forwarder were killed by PID;
- the BE was destroyed;
- the lab dirs were removed. aeo-base and aeo-fbsd were not touched.

### Results

1. **aeo up: PASS** (`up ok`, 29.7 s, both guests pre-warmed). pf loaded
   `aeo/dlv_db_vm` and `aeo/dlv_python_vm` before start, both VMs came up,
   then `db`, then `app`. In the python guest:
   - `podman exec aeo-app sha256sum /aeo/delivered/app.py` gives
     `38f4e886…0b4b3e2857`, the source's sha256.
   - The file is `-r--r--r--` in a 0700 dir. Writing it and creating
     beside it are both refused, though the container runs as root: the
     mount is `rw=false`.
   - The guest agent's audit has `deliver name=app.py bytes=958
     sha256=38f4e886… at=/root/.aeo/delivered/app/app.py`, and `aeo-agent
     audit` says INTACT.
   - The host audit has the same sha256 with `route=agent`.
2. **Wrong token: PASS.** `AEO_TOKEN_dlv_python_vm` was set to a wrong
   value:
   ```
   aeo: [app] up failed: aeo: [app] REFUSED — deliver(): agent at http://127.0.0.1:19462 did not take put-begin: refused (unauthorized)
   ```
   - The host audit has `deliver-refuse`, and the partial tree was torn
     down.
   - Nothing was started for `app`.
3. **aeo down: the guest side PASSES, the report is wrong (B4, on bhyve).**
   Unlike kvm (B3), bhyve reaches `driver_down`, so undelegate IS sent. In
   the guest (journal, then the disk on a later boot):
   - `aeo-app` was stopped at +10.55 s and removed at +10.67 s;
   - `/root/.aeo/delivered/app` is gone;
   - the audit has `deliver-remove`, and the chain is INTACT.

   The runner's curl gives up at 10 s, so it prints:
   ```
   aeo: [app] down failed: aeo: guest 'dlv_python_vm' agent did not answer undelegate 'app' (an agent older than this verb answers nothing)
   aeo: [app] gone (verified within without window)
   ```
   The run report says `down ok`, with `app` and `db` `stopped` and the
   error kept as the detail, and both VMs `halted`. It happened 3 times out
   of 3: `app` once, and `db` in both downs. The VM is stopped after its
   children, so the order is right. Only the timeout is wrong.

### Obstacles hit

- (a) **Hit.** The ssh seam refuses deliver(), so AEO_AGENT_PATH=1 was used.
  This is the first run of that path on bhyve. Two things it needs are not
  there for bhyve; see C1 and C2. I stood in for both outside aeo's code.
- (b) **Hit, as expected.** The agent was built on ae-x64 and copied over.
  It also runs unchanged inside the debian:stable-slim child (glibc 2.41).
- (c) **Not hit.** pf is enabled and already NATs 172.16.0.0/24, and aeo
  loads its rules into its own `aeo/<vm>` anchors. ipfw is not loaded. aeo
  only preflights it: `pf.ipfw_conflict` reads `net.inet.ip.fw.enable`, and
  it changes ipfw only with `AEO_IPFW_OFF=1`. It printed nothing here. No
  ipfw assumption was met.

### Changes needed (described, not made)

- **C1. `bhyve_up` plants no agent.** Only `_up_kvm` calls
  `build_agent_seed` (lib/driver_vm/module.ae, around 1421-1439). With
  AEO_AGENT_PATH=1, `bhyve_up` (around line 550) just returns after `vm
  start`, and nothing puts an aeo-agent in the guest.
  - Change: `_bhyve_provision`/`bhyve_up` should plant the agent as well.
    Either use a user-data runcmd like `build_agent_seed`'s on vm-bhyve's
    own `-C -u` seed (the binary needs a carrier: a write_files b64, or a
    second ISO), or copy it offline into the disk the way
    `_apply_static_ip` already writes netplan.
  - Give it `HOME=/root`, or `AEO_DELIVER_ROOT`/`AEO_AUDIT` (case A's B2),
    and start it as a unit, so it survives the suspend/start cycle.
- **C2. The runner dials a bhyve guest's agent at 127.0.0.1.** That is
  right for kvm's hostfwd, but a bhyve guest is on the aeonat bridge at its
  ipam address, with no forward. The places that do this:
  - lib/aeo/runner.ae:1177 (`_deliver_agent`);
  - :1181 (`driver_vm.agent_delegate`, which hardcodes
    `http://127.0.0.1:<port>`, driver_vm:632);
  - :1449 (undelegate);
  - driver_vm `probe` -> `_agent_health` (:370) and `agent_status`.
  - Change: for `bhyve`, use `http://${ipam.resolve_ip(system, host)}:9450`
    the way the proxmox branch uses the guest IP (`agent_delegate_fire` /
    `agent_undelegate_at`, :1442). The bhyve probe then needs the IP
    passed in (it gets only `res_name` now).
- **C3. Every nested container on the agent path is a stand-in.**
  `delegate` carries only the child's name (`protocol.encode_delegate`,
  lib/protocol:57). The guest agent then runs `AEO_CHILD_IMAGE` (default
  debian:stable-slim) with `aeo-agent` as its command
  (bin/aeo-agent.ae:1209-1211, and `_fire_child_async` :1142).
  - So here `db` was not redis and `app` was not the /add service.
    `image()`, `env()`, `expose()`, `health()`, `dockerfile()` and
    `containerfile()` are all dropped. The example's smoke/suite specs
    could not pass on this path.
  - deliver() did not depend on any of that, so it is still proven.
  - Change: `delegate` has to carry the child's spec (image, command, env,
    ports), and the agent has to run that. This is a protocol change.
- **B4 (case A), confirmed on bhyve.** The child's PID 1 ignores SIGTERM,
  so `_child_remove` (bin/aeo-agent.ae:1164) takes about 10.6 s. That is
  past `_agent_post`'s `curl --max-time 10` (lib/driver_vm/module.ae:792).
  Case A's change fixes it: `podman rm -f -t 0` or `--init`, or a longer
  timeout for undelegate. The message "an agent older than this verb"
  misleads when the agent did the work, and is then followed by "gone".
- Minor:
  - `_deliver_forget` writes `all delivered files removed at halt` on the
    undelegate path too (bin/aeo-agent.ae:288), and undelegate itself is not
    audited in the guest.
  - Without a VM to start from, `bhyve_up` clones `aeo-base@golden` when
    the recipe names no target (driver_vm:516). An image name with no
    recipe would therefore silently start from another VM's golden
    snapshot. The example's default image (`ubuntu-24.04-minimal+podman`)
    would `vm img`-download Noble when its golden is absent.
  - pf does not stop the host reaching the guest's :9450, though
    `dlv_python_vm` declares `ingress(8080)` only. The rules are `block
    drop in … to $self`, and host-originated packets leave on vm-aeonat
    outbound. Orchestration needs that, but the policy should say so.
  - `pf.flush` empties the anchor but leaves `/etc/pf.anchors/aeo-<vm>`.
    Files from earlier runs (`aeo-db_vm`, `aeo-python_vm`, `aeo-web`) are
    still there, and I left them alone.
  - Two concurrent `aeo up`s on one host share `/tmp/aeo-build` unless
    `AEO_WORK` is set.

### Where does a nested container's dockerfile()/containerfile() build?

- **On the ssh seam (the default for a container in a bhyve guest), in the
  GUEST.** runner.ae:1192 passes `compose.get_dockerfile(nm)` to
  `driver_vm.guest_container_up` (lib/driver_vm/module.ae:827). That
  writes the Dockerfile in the guest and runs `podman build` there
  (:857, or :854 for `entrypoint()`), all through one `ssh` (:873).
  - `containerfile()` is NOT passed (runner.ae:1192 has no
    `get_containerfile`), so on a nested node it is silently ignored. The
    node runs `image()`, or nothing.
- **On the agent path (proxmox_vm, or kvm/bhyve with AEO_AGENT_PATH=1),
  nowhere.** The delegate carries no spec, so no build happens (C3).
- **For a container on the host itself, on the HOST.**
  `_container_image` (runner.ae:573-637) calls
  `driver_linux.build_from_containerfile` or `driver_linux.build`.

## Case A re-run (be148f9)

Same box, image and base disk: a fresh copy of `base-podman.qcow2` per run.
The guest agent was rebuilt from be148f9 on ae-x64; the old one is still
d2b52a7. **All three workarounds are dropped.** The composition is a plain
`kvm_vm` holding a `container` with `deliver()`:
- no `health()`, no `depends()`, no `AEO_SEED_*`;
- the mkisofs shim is removed. cachyos has no `mkisofs` and no
  `genisoimage`, so the driver's fallback built the seed with `xorriso -as
  mkisofs` (1.6 MB ISO; its user-data has `HOME=/root`).

1. **up: PASS.** `up ok`, exit 0, 37 s.
   - `sha256sum /aeo/delivered/app.jar` in the container gives
     `7841d0b4…7e5a69`, the source's.
   - The file is `-r--r--r--`; a write and a create both fail with
     `Read-only file system`.
   - The node dir is 0700. The guest audit has `deliver` with the sha256,
     and the chain is INTACT.
2. **Wrong token: PASS.**
   ```
   aeo: [aeodpctr] up failed: aeo: [aeodpctr] REFUSED — deliver(): agent at http://127.0.0.1:29460 did not take put-begin: refused (unauthorized)
   ```
   - Exit 1. Booted afterwards, the guest has no containers and no
     `/root/.aeo/delivered`.
   - Minor: the partial teardown prints `down failed: … rejected undelegate
     'aeodpctr': unauthorized (token mismatch)`, then `gone`, and the down
     report is `ok`. The node never started, so `ok` is right, but the
     printed "down failed" line reads oddly.
3. **down: PASS on everything aeo reports; the guest side is proven via
   restart.**
   - Exit 0, `down ok`, the container `stopped` with `call_ms` 730, the VM
     `halted`. No "did not answer". Done in under 1 s, well inside the 15 s
     window.
   - Booting the disk afterwards: `aeo-aeodpctr` is gone from `podman ps
     -a`.
   - The delivered dir `aeodpctr/` was still on disk with no
     `deliver-remove` in the guest audit. Before the down it held `app.jar`.

   The leftover dir is a durability effect, not a missed undelegate. The
   runner halts the VM about 10 ms after undelegate answers, by stopping
   qemu with no guest shutdown. Podman's own state is synced, so the
   container removal survived; the agent's `rmdir` and audit append were
   still in the guest page cache and were lost. A watch loop over ssh in
   the guest could not catch the gap either: it sampled every ~80 ms and
   the connection died with the VM.

   So I ran the same handler where the VM survives. `aeo restart aeodp.ae
   aeodpctr` (driver_down, then up) took 3.3 s and printed no "did not
   answer":
   - the container ID changed (`23630026260d` to `2ab05c9e1574`);
   - the guest audit reads `deliver`, `deliver-remove`, `deliver`, INTACT;
   - the re-delivered file has the right sha256 (no `cannot-place`, so B5's
     trigger is gone).

   Worth deciding: should the guest agent fsync its audit trail (and the
   delivered-dir removal), or should the kvm halt do an ACPI shutdown?
   Today the last guest-side audit entries of a teardown do not survive
   it.
4. **Old agent (d2b52a7): PASS.** `aeo down` exit 1, 16 s:
   ```
   aeo: [aeodpctr] down failed: aeo: guest 'aeodpvm' agent did not answer undelegate 'aeodpctr' (an agent older than this verb answers nothing)
   aeo: [aeodpctr] WARNING still present after without window (15000ms) — lingering
   aeo: run report: down failed -> ...
   aeo: down FAILED: something is still there — see `aeo report`
   ```
   Minor: in the report the container has `call_ms: null`, and its detail
   is only `still present after its 15000ms window`. The "did not answer"
   reason appears on the console but not in the report.

Clean-up: no VM, unit, qemu, port or seed of mine is left. `run.qcow2` is
deleted; the Debian image, `base-podman.qcow2`, both agents and the seeds
are kept in `~/aether-lab/aeo-deliver-proof/` on cachyos. The ae-x64 build
dir is deleted.

## Case B: declared workload (bc7dbe2)

ghostbsd again (FreeBSD 15.1, vm-bhyve, pf), 2026-12-22, aeo `bc7dbe2`. The
composition is `examples/silly_addition_bhyve_podman_deliver.ae` as
committed in 92594ea, unchanged.

The run differs from the first case B run in four ways:
- The guest agent was rebuilt at bc7dbe2 on ae-x64 (glibc 2.35).
- The agent was still baked into each jammy disk by hand (C1 is not
  written), as a systemd unit with `HOME=/root`.
- There is no forwarder and no `AEO_AGENT_PORT_*`: the runner dialled each
  guest at its ipam address, port 9450.
- In the python guest, `podman build` made
  `localhost/aeo-examples/silly-add:latest` from `examples/silly_addition_app/`
  before the run. That pulled python:3-alpine in the guest. It is the
  prebuilt tag the composition names, and nothing can pull it.

redis:alpine was NOT pre-pulled: the agent pulled it when `db` started.
Safety and cleanup were as in the first run:
- a BE (`aeo-deliver-pre2`) and a 60-minute timed flush of my two anchors;
- afterwards, the VMs and their datasets destroyed, the `aeo-dlv_*` anchor
  files removed, the timer killed by PID, the BE destroyed, and the lab dirs
  removed on ghostbsd and ae-x64.

aeo-base, aeo-fbsd, tap0, tap1, the NICs, the switch and ipfw were not
touched.

### Results

| Check | Result |
|---|---|
| `aeo up` | `up ok` in 65 s; both workloads `held`, audited `workload from=image … route=agent` on both sides |
| db really is redis | PASS: `aeo-db` runs `docker.io/library/redis:alpine` (pulled by the agent in the guest), health `redis-cli ping` |
| app really is /add | PASS: `aeo-app` runs `localhost/aeo-examples/silly-add:latest`, PID 1 `python /app.py`, `--network host` |
| REDIS_HOST | PASS: the container's env has `REDIS_HOST=172.16.0.231`, db_vm's ipam address |
| host curls /add | **FAIL as declared, PASS once pf was corrected** (P1): `err` for every sum. With `quick` added to the same rules: `/add/2/3` 5, `/add/40/2` 42, and redis holds `add:2:3` and `add:40:2` (`GET add:40:2` gives 42) |
| deliver() | PASS: `/aeo/delivered/app.py` sha256 `38f4e886…` matches, `-r--r--r--`, mount `rw=false`, root in the container cannot write; guest audit `deliver` with the sha256, chain INTACT |
| `aeo down` | **FAIL in the guests** (D1): the delivered files and the held declaration are removed and audited (`deliver-remove`, `workload-remove`), but both containers are left behind (`Created` after the VMs stop) |

**How the host reaches app.** It uses the python guest's own address:
`curl http://172.16.0.232:8080/add/2/3`. The agent runs the workload with
`--network host`, so app's 8080 is the guest's 8080. The guest sits on the
aeonat bridge at its ipam address, and the host is on that bridge, so no
publish or forward is involved. `expose(8080)` plays no part (see "Dropped
declarations").

From the LAN, a guest is behind pf NAT, and nothing makes app reachable
from there: that would need an `rdr` that aeo does not write.

### What broke (runner, agent, lib changes needed, not made)

- **P1. Every whitelisted cross-VM flow is dropped: the generated pf rules
  have no `quick`.**
  - `compose.pf_rules_for` (lib/compose/module.ae 1630-1690) emits the
    `pass` lines first and then the catch-all
    `block in proto tcp to $vm` / `block out proto tcp from $vm`.
  - pf takes the LAST match, so the block wins. `pfctl -sr -v` on
    `aeo/dlv_db_vm` showed the `pass in … port 6379` rule with 0 packets and
    the `block drop in … to 172.16.0.231` with 11.
  - App's redis connection failed, so `/add` answered `err` (app.py turns
    any exception into `err`, with a 200).
  - Reloaded by hand into my own two anchors with `pass … quick` (nothing
    else changed), it works at once, as the table shows.
  - Change: emit `pass in quick …` / `pass out quick …`, or put the blocks
    first. spec_pf_rulegen should then assert `quick`.
  - Host-to-guest 8080 and 9450 worked all along only because the host's
    packets are `out` on vm-aeonat.
- **P2. `deny_egress()` and `egress()` do not stop a guest reaching the
  internet.**
  - With the declared rules (and with `quick`), both guests opened TCP to
    1.1.1.1:53: db_vm declares `deny_egress()`, and python_vm allows only
    `egress("dlv_db_vm", 6379)`.
  - A guest's packets enter the host `in` on its tap or bridge. The rule
    `block out … from $vm` sees them only on the way out, and on the uplink
    the source is already NATed.
  - Guest to guest IS blocked: db to app:8080 was refused on the far tap.
  - Change: filter a guest's egress as `block in … from $vm` (on the
    bridge, before NAT), with the `pass in quick from $vm to $tgt port P`
    allowances.
- **D1. `undelegate` cannot remove anything on podman 3.x.**
  - `_child_remove` (bin/aeo-agent.ae:1487) runs `podman rm -f -t 0`.
    Ubuntu 22.04's podman 3.4.4 has no `-t` on `rm`; the guest journal
    shows `Error: unknown shorthand flag: 't' in -t`.
  - The container stays, and the agent rightly answers `failed`. After the
    VM stopped, both were `Created`.
  - The be148f9 fix for B4 works on podman 4 (cachyos) and breaks podman 3.
  - Change: `podman stop -t 0 aeo-<n>`, then `podman rm -f aeo-<n>`; both
    exist on 3.x and 4.x.
- **D2. The runner prints the agent's token** when undelegate fails:
  ```
  aeo: [app] down failed: aeo: guest 'dlv_python_vm' agent could not remove 'app': report afc1ff71…25 app failed
  ```
  That is the 48-hex token in full, on stdout. The run report withholds it
  (`report [withheld] app failed`), but the console does not.
  - `agent_undelegate_at` (lib/driver_vm/module.ae:748) puts the raw reply
    line in its error.
  - Change: report only `deliver.report_state(rep)`, never the line.
- **D3. "gone (verified …)" when it is not gone.** Each container is then
  reported `gone (verified within without window)`, and the down is
  `down ok`.
  - That verification (lib/aeo/runner.ae ~2558) is `driver_probe == 0`,
    which is the agent's `status`. By then `undelegate` has forgotten the
    declaration, so status says not up, whether or not the container is
    still there.
  - Change: verify with something that sees the container (an agent verb
    answering "exists"), or trust only a `down` answer from `undelegate`.
- **D4. The workloads live in the agent's cgroup.**
  - When the guest shut down, systemd stopping the agent unit sent SIGTERM
    to the containers' conmon. The python guest then took 90 s to stop:
    app's PID 1 ignores SIGTERM, and systemd waited out its stop timeout.
  - So restarting the agent stops every workload it started.
  - That is my hand-made unit, but C1 will write one. It wants
    `KillMode=process` (or containers started outside the agent's unit),
    so the agent can restart under its workloads.

### Dropped declarations

These are the declarations inside a nested `container` in the bhyve
examples (`silly_addition_bhyve_podman.ae` and `_deliver.ae`):
`image`, `env`, `health`, `expose`, `depends`, and in `_deliver`, `deliver`.

On the agent path at bc7dbe2:
- **carried:** `image`, `env` (node names resolved to guest addresses),
  `health`, `deliver`;
- **kept by the runner:** `depends`, as ordering;
- **dropped silently:** `expose()`. `--network host` makes 8080 and 6379
  reachable on the guest's address anyway, so the examples work, but
  `expose(8080)` is not what makes them reachable. A host/inner pair
  (`publish(8081, 8080)`) would silently mean nothing.

Not in the bhyve examples, but dropped on both nested routes (the ssh route
in `guest_container_up` and the agent route in lib/workload):
- `command()` and `exec_entrypoint()`: neither route has a field for them;
- `containerfile()`/`build_context()`: refused on the agent path, ignored
  on the ssh path;
- the per-container `constrain{}` pieces (`deny_syscalls()`, `egress_fqdn()`
  and the netpolicy);
- `limit{}`, `attest()`, `publish()`, `share()`.

A nested node that declares any of them runs without it, and nothing says
so.

### Where C1 belongs

The recipe is half right. A golden image is the right home for what is the
same in every guest:
- podman;
- the agent's systemd unit (with `KillMode=process`, D4);
- the `/var/lib/aeo` layout.

A clone does not re-run cloud-init, so it cannot be left to first boot.

Two things should NOT be baked into a shared golden:
- **The per-VM identity: `AEO_NODE` and the token.** A golden is cloned for
  every VM, so a baked token is one secret for all of them, and it outlives
  any rotation.
- **The agent binary.** Its protocol moves with aeo: undelegate, workload,
  sync and the `-t` change all landed today. A binary frozen in a golden
  drifts from the runner that talks to it, and the old-agent paths (B4,
  `AEO_AGENT_STANDIN`) exist because of exactly that.

So I would split it:
- the recipe installs podman and the unit;
- `bhyve_up` writes the binary plus a 0600 env file (`AEO_NODE`,
  `AEO_TOKEN`, `HOME` or `AEO_DELIVER_ROOT`) into the disk before each
  boot, at the place that already does this kind of write:
  `_apply_static_ip`, which mounts the guest's disk (mdconfig + fuse-ext2)
  to write netplan.

That is what I did by hand in both rounds, and it works on the cold path
(no golden) and the clone path alike. It also needs no seed ISO, which
vm-bhyve's `-C -u` already owns.

kvm could do the same, or keep `build_agent_seed`. Either way the binary
the guest runs is the one the orchestrator was built with, every boot.

## Case A: declared workload (bc7dbe2)

cachyos KVM, as before. Each run used a fresh copy of `base-podman.qcow2`
(Debian 12, podman 4.3.1, debian:stable-slim loaded; nothing pulled). The
guest agents were built on ae-x64 at bc7dbe2, and at be148f9 for the old
one. There were no workarounds; aeo built its own seed with the
`xorriso -as mkisofs` fallback.

The nested container's declaration:
- an inline `dockerfile()`: FROM debian:stable-slim, a marker file, and a
  CMD that writes `$GREETING` and the delivered file's sha256, then touches
  `/tmp/ready` after 5 s and sleeps;
- `env("GREETING", "hello from aeo with spaces")`;
- `health("test -f /tmp/ready")`;
- `deliver(<5 MB>, "app.jar")`.

1. **Declared workload: PASS.** `up ok` in 44 s, exit 0.
   - The guest runs `aeo-aeodpctr` from `localhost/aeo-wl-aeodpctr:latest`
     (built in the guest), with command `sh -c echo "GREET…` and NetworkMode
     `host`. It has no `/aeo-agent`.
   - In the container:
     - `/built-marker` reads `built-from-the-declaration`;
     - `/tmp/env.txt` reads `GREETING=hello from aeo with spaces`;
     - `/tmp/sum.txt` holds the source's sha256;
     - `/aeo/delivered/app.jar` is 0444, and a write gives `Read-only
       file system`.
   - `/root/.aeo/workload/` is 0700, and the spec, state and log files in
     it are 0600.
   - The guest audit has `deliver` (sha256) and `workload
     from=dockerfile inline env=1 health=yes`, chain INTACT. The host audit
     has the same entries with `route=agent`.
   - Health gating: the container was "Up 8 seconds" when inspected right
     after `up` returned, and its health passes 5 s after start.
2. **Failure paths: PASS, but a failing health takes 11 minutes.**
   - **Image that exits** (`image("debian:stable-slim")`, whose shell
     exits at once): `aeo: [aeodpctr] up failed: aeo: nested node
     'aeodpctr' failed in guest 'aeodpvm'`. The node failed at 17.7 s; the
     whole `up` took 41 s, exit 1.
   - **Health that never passes** (`health("false")`): the node fails at
     the level window:
     ```
     aeo: [aeodpctr] NOT UP at level timeout — state=BOOTING (never became ready in 120000ms)
     aeo: [aeodpctr] up failed: aeo: nested node 'aeodpctr' did not come up in guest 'aeodpvm' (timeout)
     ```
     The report has `timeout` at 154 s, but `aeo up` returned only after
     **656 s** (exit 1). `agent_delegate_at`'s own status poll (300 × 2 s
     plus request time) keeps the actor busy, and the teardown's
     `wait_for_idle` waits for it. That down report took 478 s and says
     `failed`. Booted afterwards, the guest was clean: no container, no
     delivered or workload files, and `deliver-remove` and
     `workload-remove` in the audit.
   - The agent has no "failed" state for a health that never passes, only
     `pending`.
   - Suggested change: bound the delegate's status poll by the node's
     window, or have the runner's level timeout stop it.
3. **down: PASS, including the sync fix.**
   - `aeo down` exit 0, `down ok`, the container `stopped` (call 283 ms).
   - The VM is halted as before. Booting the disk afterwards:
     - no containers;
     - `/root/.aeo/delivered/` and `/root/.aeo/workload/` are empty;
     - the guest audit ends with `deliver-remove` and `workload-remove
       declaration and build files removed at undelegate`, chain INTACT.
   - The built image `localhost/aeo-wl-aeodpctr` is still in the guest's
     image store; undelegate does not `rmi` it.
4. **Old agent (be148f9): PASS.**
   - Without the override:
     ```
     aeo: [aeodpctr] up failed: aeo: [aeodpctr] REFUSED — the agent at http://127.0.0.1:29460 did not take the declared workload: the agent answered . (An agent older than this verb would start a stand-in container, not what was declared. AEO_AGENT_STANDIN=1 accepts that.)
     ```
     Exit 1, host audit `workload-refuse`. ("the agent answered ." is an
     empty answer printed as nothing.)
   - With `AEO_AGENT_STANDIN=1`: `WARNING the guest's agent did not take the
     declared workload …; AEO_AGENT_STANDIN is set, so a STAND-IN container
     will run instead of it`, `up ok`, host audit `workload-standin`. The
     guest runs `debian:stable-slim /aeo-agent`: no `/built-marker`,
     `GREETING` empty, `app.jar` mounted. Its down was ok.
5. **`test/workload-live.sh`:**
   - **cachyos** (podman 6.2.1, ae 0.1010.0): all passed, 41 PASS, 1 SKIP.
     Section 7's stand-in skips: the host-built agent links libssl.so.4.
   - **ae-x64** (Ubuntu 22.04, podman 3.4.4, ae 0.1002.0): 40 PASS,
     **2 FAIL**:
     ```
     FAIL: undelegate reports down
       wanted:  down
       got:    report courier-2465151 aeo-wlt-df failed
     FAIL: the container is gone
     ```
     podman 3.4.4 has no `rm -t` (`Error: unknown shorthand flag: 't' in
     -t`). This is case B's D1, on a second box. The test's own cleanup uses
     `podman rm -f -t 0` too, so it left `aeo-aeo-wlt-exits` and
     `aeo-aeo-wlt-standin` running on ae-x64; I removed them by name.

**Examples: nothing to drop.** No example declares limit{}, constrain{},
attest(), publish() or share() on a nested container. `constrain(db_vm)` and
`constrain(python_vm)` in the bhyve examples target the VMs. The nested
containers in the kvm, bhyve and proxmox examples declare only image(),
expose(), env(), health(), depends(), engine() and up_within().

Clean-up: no VM, unit, port or seed of mine is left, `run.qcow2` is deleted,
and so is the ae-x64 build dir. Kept on cachyos: the Debian image,
`base-podman.qcow2`, the agents (`aeo-agent-new` is now bc7dbe2,
`aeo-agent-old` be148f9), the compositions `good.ae`, `badhealth.ae` and
`exits.ae`, and the logs.

## Case B round 3 (f3cbcc0)

The box was ghostbsd again: FreeBSD 15.1, vm-bhyve, pf, uplink `ue0`
(192.168.0.144), on 2026-12-22, against aeo `f3cbcc0`. The run used
`examples/silly_addition_bhyve_podman_deliver.ae`, unchanged.

The setup was the same as in the earlier rounds, except for three things:
- The guest agent was rebuilt at f3cbcc0 on ae-x64 and baked in by hand
  (C1 is still not written).
- A THIRD guest, `dlv_probe_vm` at 172.16.0.233, was made from the same
  jammy image. It is not in the composition, so it has no pf anchor.
- For W2, a scratch composition with one `dockerfile()` container in
  `dlv_python_vm` was added. It is not committed.

Cleanup was the same as before:
- a BE `aeo-deliver-pre3` and a 60-minute timed flush of my anchors;
- the diagnostic `match log` rules went in my own anchor `aeo/dlv_diag` and
  were flushed afterwards;
- all three VMs and their datasets were destroyed and my anchor files
  deleted;
- the timer was killed by PID, the BE destroyed and the lab dirs removed.

aeo-base, aeo-fbsd, tap0, tap1, the NICs, ipfw and the main ruleset were
not touched. The captures are on the Mac in
`~/Mini3/claude-scratch/aeo-bhyve-deliver/round3/`.

### Results

1. **The generated pf text alone: PASS.** The anchors loaded block, block,
   pass, with no `quick`. `/add/2/3` gives 5 and `/add/40/2` gives 42, and
   redis holds `add:2:3` and `add:40:2`. The counters before and after:

   | anchor | rule | packets / states |
   |---|---|---|
   | aeo/dlv_db_vm | `pass in … from .232 to .231 port 6379` | 20 / 2 → 70 / 7 |
   | aeo/dlv_python_vm | `pass out … from .232 to .231 port 6379` | 20 / 2 → 70 / 7 |
   | aeo/dlv_python_vm | `pass in … to .232 port 8080` | 0: the host's curl is never `in` (see below) |

   The delivered `app.py` is there again, with the same sha256.
2. **A third guest is blocked from db_vm:6379: PASS, for TCP.**
   - `dlv_probe_vm` tried `/dev/tcp/172.16.0.231/6379` three times, and was
     BLOCKED each time.
   - db's `block drop in … to 172.16.0.231` rose from 0 to 6, then to 9
     (one SYN plus retries each time). The python guest's pass rule did not
     move.
   - **UDP and ICMP are not blocked**, because every rule is
     `proto tcp`. From the probe, `nc -u 172.16.0.231 6379` reached db,
     which answered `ICMP port unreachable`, and `ping 172.16.0.231` was
     answered.
3. **down removes both containers on podman 3.4.4, and says so: PASS.**
   - The run reports `app` and `db` `gone (verified …)`, `down ok` in
     2.8 s, with no `down failed` and no token in the logs.
   - Each guest was booted again afterwards:
     - `podman ps -a` is empty;
     - `/root/.aeo/workload` and `/root/.aeo/delivered` are empty;
     - the audit has `deliver-remove` and `workload-remove`, and the chain
       is INTACT.
   - The declared images (redis:alpine, the prebuilt silly-add,
     python:3-alpine) stay, as they should.
   - Cosmetic: for an `image()` node the agent still runs `podman rmi
     localhost/aeo-wl-<node>`, and the journal says `Error:
     localhost/aeo-wl-app:latest: image not known`.

   **W2: PASS.** An inline `dockerfile()` node (`w2app`, FROM
   python:3-alpine) was built in the guest as `localhost/aeo-wl-w2app` and
   served 200 on 8090. After `aeo down` (`gone`, `down ok`) and a reboot,
   the container is gone, `aeo-wl-w2app` is gone, and the base image
   `python:3-alpine` stays.
4. **Refusals: none in the bhyve examples.** Their nested containers declare
   `image`, `env`, `health`, `expose`, `depends` and `deliver`. None of
   these is on `_workload_uncarried`'s list (runner.ae:1056), and `aeo up`
   was not refused. **`expose()` is still dropped silently**: it is not on
   the list either, and `--network host` makes the port reachable anyway.

### Packet path on the bhyve host (P2 facts, no fix)

These come from `pflog0` with `match log` rules in my own anchor (which
changed no verdicts), `tcpdump -Q in/out` on the probe's `tap2` and on
`vm-aeonat`, and `tcpdump` on `ue0`. The sysctls were
`net.link.bridge.pfil_member=1`, `pfil_bridge=0`, `pfil_onlyip=1` and
`pfil_local_phys=0`.

pflog only shows a packet that is evaluated against rules: the first packet
of a flow, or every packet that has no state.

- **A guest reaching the internet (TCP 53 and 443, UDP 53, ICMP echo, all
  the same):**
  - pf sees it **`in on vm-aeonat`**, the bridge interface, with the
    guest's own source (`172.16.0.233.35860 > 1.1.1.1.443`).
  - pf never evaluates it on the guest's tap, although tcpdump sees the
    frame `in` on tap2. It is addressed to the bridge's MAC, i.e. routed by
    the host, and with `pfil_local_phys=0` that is filtered on the bridge
    interface only.
  - Then pf sees it **`out on ue0` already translated**:
    `192.168.0.144.35860 > 1.1.1.1.443`. That is in pflog and on the
    wire, so filter rules on the uplink see the host's address, never
    172.16.0.x.
  - Replies are seen **`out on vm-aeonat`** with the guest's address
    restored (`1.1.1.1.443 > 172.16.0.233`).
  - This is why `block out … from $vm` never matches internet egress:
    - on vm-aeonat the guest's packet is `in`;
    - on ue0 it no longer carries $vm.

    A rule that would match is `block in on vm-aeonat from $vm` (or
    `block in from $vm`), before NAT.
- **Guest to guest (bridged, never routed):**
  - pf sees it **`in on <source tap>`** (`in on tap2`), then
    **`out on <destination tap>`** (`out on tap4`), and never on
    vm-aeonat.
  - The TCP SYN from the probe to db:6379 stopped at `in on tap2`, on
    db's `block drop in … to .231`; no `out on tap4` followed.
  - UDP and ICMP went `in on tap2` and `out on tap4`, and the reply came
    `out on tap2`.
- **The host to a guest (22, the agent's 9450, ICMP echo):**
  - pf sees it **`out on vm-aeonat`** from `172.16.0.1`, and not on the
    tap, although tcpdump shows the frame leaving on tap2. That is the same
    `pfil_local_phys=0` effect.
  - The guest's replies ride the state.
  - This is why `ingress(8080)`'s `pass in … to $vm port 8080` counts 0
    for the host's curl, and why `block drop in … to $vm` never stops the
    host reaching 22 or 9450. Only another guest's traffic is `in` (on
    its tap).
- **The same directions held for TCP, UDP and ICMP.** What differs is that
  the generated rules are `proto tcp` only, so UDP and ICMP are not
  filtered on any path.

## Case A round 3 (f3cbcc0)

cachyos KVM, same base disk (a fresh copy per run). Guest agents rebuilt on
ae-x64: f3cbcc0, and be148f9 as the old one. The compositions are the same
`good.ae`, `badhealth.ae` and `exits.ae`, plus `cmd.ae` (good.ae plus
`command("sleep 600")`) and `lim.ae` (good.ae plus `limit("aeodpctr") {
limit_maxproc(32) }`).

1. **badhealth: PASS.** `aeo up` exits 1 after **177 s** (it was 656 s). The
   node is `timeout` at 153.8 s (`never became ready in 120000ms`). The
   teardown down report is `ok` in 292 ms.
2. **good.ae: PASS.**
   - up: `up ok` in 43 s; the marker, `GREETING=hello from aeo with spaces`
     and the sha256 as before.
   - down: exit 0, the container `stopped` (305 ms).
   - Booting the disk after the hard halt:
     - no containers;
     - images: only `docker.io/library/debian`, so **the built
       `localhost/aeo-wl-aeodpctr` is gone**;
     - the delivered and workload dirs are empty;
     - the audit has `deliver`, `workload`, `deliver-remove` and
       `workload-remove`, chain INTACT.
3. **exits.ae: fails at the window, as intended.** `aeo up` exits 1 after
   161 s; the node is `timeout` at 137.8 s, and the teardown is `ok` in
   223 ms. The detail is now `not healthy inside its window (state=BOOTING
   (never became ready in 120000ms))`. Round 2 said `nested node 'aeodpctr'
   failed in guest`. That the image exited is no longer in the report.
4. **Uncarried fields: PASS.**
   ```
   aeo: [aeodpctr] up failed: aeo: [aeodpctr] REFUSED — its declaration cannot be sent to the guest's agent: these are declared on it and are not carried into a guest: command(). Declare them on the guest VM, or remove them
   aeo: [aeodpctr] up failed: aeo: [aeodpctr] REFUSED — its declaration cannot be sent to the guest's agent: these are declared on it and are not carried into a guest: limit{}. Declare them on the guest VM, or remove them
   ```
   - Exit 1 for both, and both are audited `workload-refuse` with the same
     text.
   - The refusal comes only after the VM has booted (36 s), although the
     composition alone already shows it.
5. **test/workload-live.sh: PASS.**
   - **ae-x64** (podman 3.4.4): all passed, 45 PASS, 0 FAIL, 0 SKIP. No
     `aeo-wlt` container or `aeo-wl` image left.
   - **cachyos** (podman 6.2.1): all passed, 44 PASS, 1 SKIP (the stand-in;
     libssl.so.4). Nothing left.
6. **Old agent's refusal: reads sensibly.**
   ```
   aeo: [aeodpctr] up failed: aeo: [aeodpctr] REFUSED — the agent at http://127.0.0.1:29460 did not take the declared workload: the agent gave an empty answer (it does not know the verb). (An agent older than this verb would start a stand-in container, not what was declared. AEO_AGENT_STANDIN=1 accepts that.)
   ```
   Exit 1. New side effect: the partial teardown asks the old agent
   `present`, gets no answer, and reports the never-started container
   `WARNING still present after without window (15000ms) — lingering`. The
   down report is `failed` after 15.6 s. That fails closed, but it claims
   something is there when nothing was started.

Clean-up: no VM, unit, qemu, port or seed of mine is left, `run.qcow2` is
deleted, and so is the ae-x64 build dir. The kept images, agents and
compositions are in `~/aether-lab/aeo-deliver-proof/` on cachyos.

## pf change (69e1a35)

ghostbsd, 2026-12-22, aeo `69e1a35`. The guest agent was rebuilt there on
ae-x64 and baked in by hand, as before (C1). The run used
`examples/silly_addition_bhyve_podman_deliver.ae`, unchanged, plus a third
guest `dlv_probe_vm` (.233) with no policy. Before any policy:
- podman was installed in all three guests;
- redis:alpine was pulled in db_vm;
- the silly-add image was built in python_vm.

The bridge sysctls were rechecked first, and they are as measured:
`pfil_member=1`, `pfil_bridge=0`, `pfil_local_phys=0`, `pfil_onlyip=1`.

**Safeguards.**
- BE `aeo-pf-pre` was taken first.
- Before every load, a nohup'd timer was armed to flush only
  `aeo/dlv_db_vm`, `aeo/dlv_python_vm` and `aeo/dlv_diag`. It ran 180 s
  for step 1, 420 s around `aeo up`, and 240 s for the reload.
- After each load: the guests' agents and ssh were checked, and a fresh
  ssh from the Mac to ghostbsd itself was made. Only then was the timer
  disarmed. It never had to fire.
- The main ruleset was baselined (`pfctl -sr`/`-sn` md5, `-a aeo -s
  Anchors`, `ls /etc/pf.anchors`) and never written.

### Step 0: the generated text and `pfctl -nf`

The text came from a scratch program calling `compose.pf_rules_for` and
`pf.resolve` with the example's two `constrain{}` blocks and ipam .231 and
.232. It is byte-identical to the `/etc/pf.anchors/aeo-dlv_*` files that
`aeo up` later wrote (`diff` empty).
```
### aeo-dlv_db_vm
block in from 172.16.0.231
block in to 172.16.0.231
pass out to 172.16.0.231
pass in proto tcp from 172.16.0.232 to 172.16.0.231 port 6379
### aeo-dlv_python_vm
block in from 172.16.0.232
block in to 172.16.0.232
pass out to 172.16.0.232
pass in proto tcp from 172.16.0.232 to 172.16.0.231 port 6379
pass in proto tcp to 172.16.0.232 port 8080
block in proto tcp from 172.16.0.231 to 172.16.0.232 port 8080
```
`pfctl -nvf` accepts both files (exit 0). The bare `block in from <addr>`
and `pass out to <addr>` are fine:
```
== pfctl -nvf db.pf
block drop in inet from 172.16.0.231 to any
block drop in inet from any to 172.16.0.231
pass out inet from any to 172.16.0.231 flags S/SA keep state
pass in inet proto tcp from 172.16.0.232 to 172.16.0.231 port = 6379 flags S/SA keep state
rc=0
== pfctl -nvf py.pf
block drop in inet from 172.16.0.232 to any
block drop in inet from any to 172.16.0.232
pass in inet proto tcp from 172.16.0.232 to 172.16.0.231 port = 6379 flags S/SA keep state
pass in inet proto tcp from any to 172.16.0.232 port = http-alt flags S/SA keep state
pass out inet from any to 172.16.0.232 flags S/SA keep state
block drop in inet proto tcp from 172.16.0.231 to 172.16.0.232 port = http-alt
rc=0
```
pfctl's optimizer printed python's `pass out` after the `pass in`s. Rules
of opposite direction never compete, so the verdicts are the same.

### Step 1: db_vm's anchor alone, guest up

```
armed 7076 for 180 s
(pfctl -a aeo/dlv_db_vm -f db.pf: loaded, 4 rules)
--- host -> db
ok <- 9450/health
ssh22-ok
db-egress-443-BLOCKED
--- Mac -> ghostbsd (fresh connection)
host-ssh-ok
```
The host path survives, and the guest's own egress is already cut.

### Results

The run was `aeo up` (both anchors loaded by aeo BEFORE start, db first),
then the tests. The tests were repeated after flushing both anchors and
reloading aeo's own files python first, then db.

| | aeo's order | reversed load |
|---|---|---|
| (1) host `/add/2/3`, `/add/40/2` | **5, 42** | **5, 42** |
| (2) probe .233 → db: TCP 6379 / UDP 6379 / ICMP | **all BLOCKED** | **all BLOCKED** |
| (3) db and python → 1.1.1.1: TCP 443 / UDP 53 / ICMP / their resolver | **all BLOCKED**, both guests | **all BLOCKED** |
| (7) python :8080 from host / from db / from probe | **200 / BLOCKED / open** | same |
| ICMP db ↔ python, both ways | BLOCKED | BLOCKED |

On the probe's open :8080: `ingress(8080)` means anyone, and the probe has
no policy, so that is the declared behaviour.

The counters moved as they should. In aeo's order, before and after the
tests:
- db `block drop in from .231`: 23 → 97 (its own egress; the 23 came
  before any test: its resolver and NTP);
- db `block drop in to .231`: 0 → 5. That is the probe's TCP SYN plus
  retries, and its ICMP. A separate UDP test took it from 5 to 8 for three
  datagrams, and tcpdump inside db saw none of them;
- python's `pass in … from .232 to .231 port 6379`: 20 → 80 packets;
- python's `block drop in from .231 to .232 port 8080`: 0 → 3;
- python's `pass in … to .232 port 8080`: 0 → 6 (the probe's connection;
  the host's curl rides `pass out to .232`).

In both load orders, db's copy of the 6379 pass shows 0 packets, and
python's copy counts them all. pf evaluates the children of `aeo/*` in
name order, so `aeo/dlv_python_vm` always comes last: the load order does
not change the evaluation order. That both copies say the same thing is
what makes the name order harmless. The reversed load is a real test of
reload, but not of a different evaluation order: that would need anchor
names that sort the other way.

(4) **up, status and down: PASS.**
- `up ok`.
- `aeo status` reports netpolicy `applied=pf anchor aeo/dlv_db_vm (4 rules
  loaded, pf enabled)` and `aeo/dlv_python_vm (6 rules …)`.
- `down ok` in 3.2 s, with `app` and `db` `gone`.

(5) **The ruleset and anchors are as found: PASS**, with one caveat.
- `pfctl -sr`/`-sn` are byte-identical to the baseline, and `-a aeo -s
  Anchors` is identical (my two anchors are gone).
- The caveat: aeo leaves `/etc/pf.anchors/aeo-dlv_db_vm` and
  `aeo-dlv_python_vm` on disk after `down` (known: `pf.flush` does not
  delete the file). I removed them.

(6) Reversed load: the table above.

### What broke, and where the policy goes on

The policy is loaded in `driver_up` (lib/aeo/runner.ae:1311,
`_preload_netpolicy`). That is BEFORE `bhyve_up` provisions or starts the
guest, and so before everything the guest needs from outside:
- a cold-path first boot's cloud-init `packages: podman` (apt);
- the agent's `podman pull` of an `image()` at `delegate`;
- any `dockerfile()` `FROM` pull.

All of that is now blocked for a policed guest: no TCP, UDP or ICMP out,
and not even its resolver (systemd-resolved's upstream). This run passed
only because I put podman, redis:alpine and the silly-add image in the
guests first.

The example's "PHASE 1: provision + first boot UNCONSTRAINED, then
suspend/constrain/start" is not what happens: `suspend()` is a marker, and
the anchor is loaded before the first start.

So a policed guest needs one of:
- a golden image holding what it runs;
- an image pushed to it (deliver() moves files; an image tar the agent
  `podman load`s is not built);
- an explicit pre-policy provisioning phase.

Nothing else broke:
- the host's path to every guest port survived (`pass out to $X` with
  state);
- ssh to ghostbsd was never affected;
- no rule was wrong.

Two smaller notes:
- `aeo status` says `cap-drop … applied=capsicum fd grants` for the
  `grant_fd()` lines. I found nothing in aeo that applies them to the bhyve
  process (round 1), so "applied" may be an overclaim. Worth a look; not
  tested here.
- The host still reaches every port of a policed guest (by design: the
  agent and ssh), and the policy text does not say so.

Cleanup:
- removed: the three VMs and their datasets, and my anchor files;
- left as found: the anchors, the main ruleset and `/etc/pf.anchors`;
- the timer was disarmed, and BE `aeo-pf-pre` was destroyed;
- the lab dirs were removed;
- aeo-base, aeo-fbsd, tap0, tap1, the NICs, aeonat and ipfw were not
  touched.

The run's logs, rule files and test output are in
`~/Mini3/claude-scratch/aeo-bhyve-deliver/pf/`.

## Software into a policed guest (f1a0759)

ghostbsd, 2026-12-22, aeo `f1a0759`. The guest agent was rebuilt there on
ae-x64 and baked in by hand (C1). Three jammy guests:
- `dlv_db_vm` (.231) and `dlv_python_vm` (.232) got podman and the agent
  only;
- python_vm also got the prebuilt `localhost/aeo-examples/silly-add` image,
  built from `examples/silly_addition_app/` (which pulled python:3-alpine).
  Nothing can pull that local tag, so it has to be in the guest for run 1;
- `dlv_probe_vm` (.233) is a third guest with no policy.

The bridge sysctls are unchanged: `pfil_member=1`, `pfil_bridge=0`,
`pfil_local_phys=0`.

Safeguards were as in the pf run:
- BE `aeo-software-pre` first;
- before every `aeo up` that could load a policy, a nohup'd timer to flush
  only my anchors (480, 900, 900, 600 and 900 s);
- after each up, the guests' agents were checked and a fresh ssh from the
  Mac reached ghostbsd itself, and only then was the timer disarmed. It
  never fired.

The main ruleset, the NAT rules, the `aeo` anchor list and
`/etc/pf.anchors` were baselined, and all of them matched the baseline
after every down and at the end. Nothing was downloaded to the host. The
image archives were made inside the guests (see run 3).

### Run 1: the provisioning phase (the example as committed)

`aeo up` (rc 0, 66 s including the build):
```
aeo: [dlv_db_vm] network policy DEFERRED — a provisioning phase is declared (suspend()): this node is UNFILTERED until the whole tree is up
aeo: [dlv_python_vm] network policy DEFERRED — a provisioning phase is declared (suspend()): this node is UNFILTERED until the whole tree is up
aeo: [dlv_db_vm] up
aeo: [dlv_python_vm] up
aeo: [db] up
aeo: [app] up
aeo: [dlv_db_vm] pf deny-default policy loaded: the provisioning phase is over (anchor aeo/dlv_db_vm)
aeo: [dlv_python_vm] pf deny-default policy loaded: the provisioning phase is over (anchor aeo/dlv_python_vm)
```
- The agent pulled `docker.io/library/redis:alpine` in db_vm during the
  phase: podman journal `image pull docker.io/library/redis:alpine` at
  20:47:35.
- Host audit: `netpolicy-deferred` for both VMs (entries 1 and 2), then
  `netpolicy-loaded aeo/dlv_db_vm` and `aeo/dlv_python_vm` (entries 6 and
  7).
- Under the loaded policy, all checks pass:
  - `/add/2/3` gives 5, `/add/40/2` gives 42;
  - the probe is blocked from db on TCP 6379 and ICMP;
  - both guests are blocked from 1.1.1.1 on TCP 443, UDP 53 and ICMP, and
    from their resolver;
  - python's 8080 answers the host (200) and is blocked from db;
  - ICMP between db and python is blocked both ways.
- **A failed bring-up never loads the policy: PASS.** I ran a scratch copy
  with app's image changed to `localhost/aeo-examples/not-there:latest`.
  It printed `DEFERRED` for both VMs, then:
  ```
  aeo: [app] NOT UP at level timeout — the guest's agent reports it FAILED: its container would not start
  aeo: bring-up failed — tearing down partial tree
  ```
  Both anchors do not exist, the anchor list matches the baseline, and the
  audit has the two `netpolicy-deferred` entries and no `netpolicy-loaded`.
  The teardown halted both VMs, and `down ok`.
- **strict() + suspend() is refused before anything starts: PASS.**
  ```
  aeo: [dlv_db_vm] REFUSED — suspend() declares a provisioning phase (the node runs unfiltered until the tree is up), and its system is strict(), which never runs a node unfiltered. Remove one
  aeo: [dlv_python_vm] REFUSED — …
  aeo: nothing was started
  ```
  No VM started.

### Run 2: golden, no pull (scratch copy, `suspend(db_vm)` removed)

db_vm is now policed before its first boot (`pf deny-default policy loaded
BEFORE start`). python_vm keeps its phase.

- **(a) redis:alpine NOT in the guest: PASS.** I removed it with `podman
  rmi` in an unpoliced boot first. Polling the agent's `status`:
  ```
  20:56:17 report <tok> db pending
  20:56:19 report <tok> db failed:image-absent
  ```
  The agent knew in 2 s. The runner reported it only at the level window,
  at 20:58:19:
  ```
  aeo: [db] NOT UP at level timeout — the guest's agent reports it FAILED: its image is not in the guest and the guest may not pull (it is behind a network policy from its first boot). Put the image in the guest's golden image, push it with push_image(), or declare a provisioning phase with suspend()
  ```
  The tree was then torn down. Worth changing: the engine could stop
  polling a node whose agent says `failed:*`, rather than wait out the
  window (here about 2 minutes).
- **(b) redis:alpine in root's store on the disk: PASS.** I put it there
  with `podman load` of the archive from run 3's prep, in an unpoliced
  boot, so no registry was involved. `up ok` in 30 s, `/add/2/3` gives 5.
  - The guest audit's workload has `pull=never`.
  - podman's journal shows one `image pull docker.io/library/redis:alpine`
    event at `m=+0.08s`. podman 3.4 logs that event when `run
    --pull=never` resolves a local image. No traffic could have left: db
    was policed from its first boot, and its own `block drop in from .231`
    had counted 18 packets (its resolver and NTP).

### Run 3: push (scratch copy, no suspend() at all, push_image on db and app)

**Archives.** They were made INSIDE the guests in an unpoliced prep boot,
copied from the guest to the lab dir over the bridge, and then both guests'
podman stores were emptied (`podman rmi -a`: zero images):
- `podman save -o /tmp/redis.tar docker.io/library/redis:alpine` in
  db_vm;
- `podman save -o /tmp/silly-add.tar localhost/aeo-examples/silly-add:latest`
  in python_vm.

| archive | bytes | MiB | sha256 |
|---|---|---|---|
| redis.tar | 135 603 712 | 129.3 | `e7f5eb38…ce3406` |
| silly-add.tar | 56 307 200 | 53.7 | `df9257dd…b1dc3` |

**What ran.** Both VMs were policed BEFORE start. `up ok` came in 83 s wall
(56.6 s in the run report, after the build). The report:
```
dlv_db_vm      bhyve         started        call 3.4s  done 26.7s
db             container     started        call 11.7s  done 16.7s
dlv_python_vm  bhyve         started        call 3.5s  done 25.6s
app            container     started        call 4.8s  done 13.1s
```
`call` covers the archive push, the declaration and the delegate. So 129
MiB went in 11.7 s and 54 MiB in 4.8 s, about 11 MiB/s over the local
bridge in 1 MiB chunks, one curl each (cachyos to ae-x64 across the LAN
was 5.8 MB/s).

**Checks:**
- The archives travelled as `aeo-image-0.tar` over the delivery channel.
  Guest audit (db):
  `deliver name=aeo-image-0.tar bytes=135603712 sha256=e7f5eb38…`, then
  `workload … loads=1 pull=never`, then `image-load name=aeo-image-0.tar
  (archive removed after the load)`. app has the same with `bytes=56307200
  sha256=df9257dd…`. podman's journal: `image loadfromarchive
  /root/.aeo/delivered/<node>/aeo-image-0.tar`.
- The archive is gone:
  - db's `/root/.aeo/delivered/db` is empty, and `/aeo/delivered` in
    `aeo-db` is empty;
  - app's dir holds only `app.py`, and the container sees only `app.py`.
- The images are present: `docker.io/library/redis:alpine` in db and
  `localhost/aeo-examples/silly-add:latest` in python (its python:3-alpine
  layers came inside the archive; there is no separate base tag).
- No pull: podman's one `image pull` event per guest is the `--pull=never`
  resolution noted in run 2(b), and both guests were policed from first
  boot.
- `/add/2/3` gives 5, under both policies.
- Host audit: `image-push archive=…/redis.tar bytes=135603712
  sha256=e7f5eb38… route=agent`, and the same for silly-add.tar.
- `down ok`; both anchors gone; the ruleset matches the baseline.

### Capsicum: is bhyve started under the grant_fd() grants?

No. bhyve IS in capability mode with limited fds, but that is bhyve's own
sandbox, not aeo's grants. For `dlv_db_vm`'s bhyve (pid 20948, parent
`/bin/sh /usr/local/sbin/vm _run dlv_db_vm`):
- `procstat -s` FLAGS shows `C` (capability mode). My own shell shows `-`.
- `procstat -f -C` shows rights limited per fd, by bhyve itself:
  - `/zroot/vm/dlv_db_vm/disk0.img` and `seed.iso`:
    `rd,wr,se,fy,fp,fs,ev,io,prd,pwr,re,sd`;
  - `/dev/tap3`: `rd,wr,ev,re,sd`;
  - `/dev/nmdm-dlv_db_vm.1A`: `rd,wr,ev,io,re,sd`;
  - `/dev/vmm/dlv_db_vm`: limited too;
  - `/dev/vmmctl` and fd 0 keep the full set.
- The example's `grant_fd("net", "tap2", …)` names tap2, but db's bhyve
  holds tap3. Nothing in aeo passes grants to vm-bhyve or bhyve: the only
  readers of `compose.get_constraints` are status/JSON
  (runner.ae:3144/3379/3523), the Linux podman confine flags (2106), and
  the uncarried-field refusal (1257).
- `aeo status`'s `cap-drop … applied=capsicum fd grants` comes from a
  fixed string (runner.ae:3393, `"…|yes|capsicum fd grants|not probed"`).
  **It overclaims.** It should say what is true: "bhyve's built-in
  Capsicum sandbox (capability mode, per-fd rights); grant_fd() is not
  applied". Or aeo should make it true. vm-bhyve gives no hook for fd
  rights, so that would mean checking `procstat -s`/`-f -C` against the
  declared grants after start, and reporting `verified`.

### Cleanup

- removed: the three VMs and their datasets, aeo's two `/etc/pf.anchors`
  files, and the lab dirs;
- the timer was disarmed, and BE `aeo-software-pre` was destroyed;
- the ruleset, NAT rules, anchor list and anchor files match the baseline;
- aeo-base, aeo-fbsd, tap0, tap1, the NICs, aeonat and ipfw were not
  touched.

The logs, scratch compositions and run state are in
`~/Mini3/claude-scratch/aeo-bhyve-deliver/software/keep/`.

## Early stop (4dd921b)

ghostbsd, 2026-12-22, aeo `4dd921b`. Only the runner changed, so the guest
agent was the f1a0759 build, still baked in by hand. This repeats run 2(a)
of the previous section:
- a scratch copy of the example with `suspend(db_vm)` removed;
- redis:alpine absent from db_vm's store (a fresh guest with podman only).

Safeguards were as before:
- a BE;
- a 600 s flush timer on my anchors, armed before `aeo up`;
- a fresh ssh to the host before disarming.

**Result: PASS.**
- Polling the agent: `21:12:56 db pending`, then `21:12:57 db
  failed:image-absent`.
- The run report has db `outcome: "failed"` (it was `"timeout"`), with
  `call_ms 66, done_ms 1114`. So the runner saw the failure **about 1 s
  after the delegate**. Before this change it took the ~2 min level window.
- The runner then printed:
  ```
  aeo: [db] NOT UP — the guest's agent reports it FAILED: its image is not in the guest and the guest may not pull (it is behind a network policy from its first boot). Put the image in the guest's golden image, push it with push_image(), or declare a provisioning phase with suspend()
  aeo: bring-up failed — tearing down partial tree
  ```
- Teardown began at 21:12:57, with `down ok` in 2.5 s.
- The whole `aeo up` took 56 s, nearly all of it the composition build and
  the guests' boot.
- Afterwards the pf state is back to baseline: the main ruleset and NAT
  rules are identical, and the `aeo` anchor list is identical. The only
  leftover was aeo's `/etc/pf.anchors/aeo-dlv_db_vm` file (the known
  leftover), which I removed.

**`aeo status`'s Capsicum row now reads:**
`cap-drop declared=… supported=yes applied=bhyve's own Capsicum sandbox;
the declared grants are NOT passed to it verified=not probed`. That
matches the procstat finding.

**Cleanup:** the VMs, their datasets, the BE and the lab dir were removed.
aeo-base, aeo-fbsd, tap0, tap1, the NICs, aeonat and ipfw were not
touched.
