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
