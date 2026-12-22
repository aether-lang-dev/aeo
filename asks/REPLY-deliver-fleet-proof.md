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
