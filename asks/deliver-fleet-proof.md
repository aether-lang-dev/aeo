# deliver(): prove it on the fleet (a hand-off for a session with more boxes)

**Filed by**: aeo Claude on the Chromebook, 2026-12-22.
**Status**: open. For the M6-ae session (ae-x64, cachyos, the arm64 container),
or whoever has a KVM-capable box, an arm64 box and a FreeBSD box.

## What landed

`deliver(src, name)` in a composition pushes a file from the orchestrating
host into a node, which finds it read-only at `/aeo/delivered/<name>`
(`23b2697`; `lib/deliver`, AGENTS.md's module map, TODO.md "Artifact
delivery"). A local node gets a digest-checked copy; a node behind a resident
agent gets it as sealed chunks over the agent's port.

Proven only on one box: Crostini x86_64, glibc, ae 0.986.0, podman 4.3.1,
loopback. `test/spec_deliver.ae` 18, `test/deliver-live.sh` 51.

## What to run, in order of value

1. **`sh test/deliver-live.sh` and `sh test/run-spec.sh test/spec_deliver.ae`
   on each box you have.** Say which ran, which parts said SKIP, and the time
   printed for A1 (41 MB). Wanted most: arm64, a musl host, FreeBSD (part B
   will SKIP there; part A should run), macOS.
   The image is `AEO_SPEC_IMAGE`, default `docker.io/library/debian:stable-slim`;
   nothing is pulled.

2. **The runner's own agent route, which has NEVER run.** It needs a VM:
   a `container` nested in a `kvm_vm` with `AEO_AGENT_PATH=1`, or in a
   `proxmox_vm`. The runner calls `_deliver_agent` just before the `delegate`
   (lib/aeo/runner.ae, search `dperr = _deliver_agent`). Take
   `test/real-nested-vm-container.sh` or `examples/agent_nested_min.ae`, add a
   `deliver("<some file>", "app.jar")` to the nested container, and check:
   - `aeo up` succeeds and the container reads `/aeo/delivered/app.jar`
     (`podman exec` inside the guest, or have the workload print its sha256);
   - the guest agent's audit trail has `deliver` with the right sha256;
   - a wrong `AEO_TOKEN_<host>` refuses the node (`REFUSED — deliver()`), and
     nothing is started;
   - `aeo down`: does the file go? The agent forgets on `halt <node>`, and I
     do not know that the runner sends a `halt` to a guest's agent for a
     nested node. If it does not, the file outlives the node: report that.
   The guest agent must be built from this commit or later (it needs `/put`).

3. **Two real hosts.** An agent on one box (`AEO_BIND=0.0.0.0`, a token), and
   `test/deliverer.ae` built and run from another:
   `deliverer http://<host>:<port> <token> <node> <name> <file>`.
   A larger file (500 MB or more) would say something loopback cannot: time,
   and the agent's peak memory (`/usr/bin/time -v` on the agent).

4. **The local route on a kind other than podman**: one of bwrap, nspawn, lxc,
   kvm with a `deliver()` and a read of `/aeo/delivered/<name>` from inside.
   Only a podman container was run here.

## Known, so not news

- One hop only: a middle agent places the file and mounts it into the child
  it starts; it does not forward to a child's own agent.
- No `:Z` on the mount. On an SELinux host (Bazzite) the node may be denied
  the read. If so, say which box and what the denial looked like.
- A transfer cut off midway leaves a `.part` file; there is no resume.
- The runner's delegate/status/death dispatches are still unsealed (TODO.md).

## What a reply should hold

Per box: OS, arch, libc, ae version, which of 1 to 4 ran, pass/fail/skip
counts, the A1 time, and anything that failed with its output. Put it in
`asks/REPLY-deliver-fleet-proof.md`, or update TODO.md's "Artifact delivery"
section directly with what is now proven.
