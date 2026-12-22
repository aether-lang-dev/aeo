# Getting software into a guest that may not fetch it

A guest with a network policy (`constrain(vm) { deny_egress() … }`) is, by
default, behind that policy **before it first boots**. From then on it can
fetch nothing: no image pull, no package install, no DNS. That is the point of
the policy, and it means the software the guest runs has to arrive some other
way. There are three, and a composition can mix them node by node.

| | Who moves the bytes | The guest is ever unfiltered | What you maintain |
|---|---|---|---|
| **Push** | aeo, from the orchestrating host | no | the archive |
| **Golden image** | you, when you build the image | no | the image |
| **Provisioning phase** | the guest, from wherever it likes | yes, until the tree is up | nothing |

## 1. Push it

    container("app") {
        push_image("target/app-image.tar")     // what `podman save` writes
        image("localhost/acme/app:1.4")         // what to run; the archive must provide it
        deliver("target/app.jar", "app.jar")    // a file, read-only at /aeo/delivered/app.jar
    }

`push_image()` is `deliver()` for images. For a local container the host's
engine loads the archive. For a container in a guest the archive goes to the
guest's agent over the sealed channel, the agent loads it into its engine and
removes the archive (the node never sees it), then starts the node. Both are
audited with the archive's sha256. Repeat it for a base image and an app image.

Nothing pulls, so no node needs a registry credential and no private registry
has to be reachable from inside the tree.

Needs the agent route for a nested node (`proxmox_vm`, or `kvm_vm`/`bhyve_vm`
with `AEO_AGENT_PATH=1`). On the ssh route into a guest it is refused.

## 2. Bake it into the golden image

Build the guest's disk with the container images already in its engine (and
podman, and the agent's unit). aeo does nothing at run time, and that is the
appeal: the image is an artifact you built, scanned and signed once.

aeo's part is to fail clearly when the image is not what you thought. A node in
a guest that is policed from its first boot is started with pulling forbidden;
if its image is not in the guest's engine the node fails at once with

    its image is not in the guest and the guest may not pull …

instead of waiting on a pull that cannot succeed.

Put the image in the store of the user that starts containers: root's, for the
agent route.

## 3. Declare a provisioning phase

    db_vm = bhyve_vm("db_vm") { … container("db") { image("docker.io/library/redis:alpine") } }
    suspend(db_vm)                    // the end of phase 1
    constrain(db_vm) { ingress_from(6379, "python_vm"); deny_egress() }

`suspend(vm)` says the guest has a first phase in which it is **not** policed:
it boots, installs, pulls, and everything inside it comes up. When the whole
tree is up, aeo loads the policy. `aeo up` says so, twice:

    aeo: [db_vm] network policy DEFERRED — … this node is UNFILTERED until the whole tree is up
    aeo: [db_vm] pf deny-default policy loaded: the provisioning phase is over

and the audit trail has `netpolicy-deferred` then `netpolicy-loaded`.

This is the least work and the weakest position: for the length of the bring-up
the guest can reach anything, and what it pulled is whatever the registry
served that day. A `strict()` system refuses it, because strict never runs a
node unfiltered.

## Mixing

They compose per node and per guest. A common shape: a golden image with podman
and a public base image; `push_image()` for the proprietary app image;
`deliver()` for its configuration; no provisioning phase at all.

## What is proven

2026-12-22, aeo f1a0759, a GhostBSD host (FreeBSD 15.1) with two bhyve Linux
guests running podman 3.4.4: all three, each under the generated pf policy.

- **Provisioning phase:** both guests deferred, redis pulled, both policies
  loaded once the tree was up; the service answered, a third guest and the
  internet were blocked. A bring-up that failed never loaded the policy.
  `strict()` with `suspend()` was refused before anything started.
- **Golden:** with the image absent the node failed with the reason above; with
  it present the node was up in 30 s and nothing was pulled.
- **Push:** archives of 129 MiB and 54 MiB went down at about 11 MiB/s, were
  loaded and removed, and the service answered with no pull.

Not yet run: the runner stopping as soon as the agent reports a failure (in
that run it waited out the window, about two minutes; fixed since).
