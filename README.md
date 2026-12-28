# antigravity-sandbox

Run Google's Antigravity CLI (`agy`) in an
[Agent Sandbox](https://github.com/kubernetes-sigs/agent-sandbox) on OpenShift
(Red Hat build of Agent Sandbox 0.9.0, Technology Preview), using the Gemini
API key in headless mode.

This repo is the **workload layer**: the `agy` image, its sandbox policy, its
Gemini provider profile and the deploy script. It builds on two other repos
instead of duplicating them:

| Layer | Repo | Provides |
|---|---|---|
| Platform | [dmc5179/openshell-openshift](https://github.com/dmc5179/openshell-openshift) | OpenShell gateway install, Keycloak clients, provider pattern, egress policy, Kata |
| Identity | [dmc5179/agent-identity-manual](https://github.com/dmc5179/agent-identity-manual) | ZTWIM/SPIRE workload identity, Keycloak, MCP Gateway and Authorino, tracing (not used here yet) |
| Workload | this repo | `agy` on Agent Sandbox, OpenShell or Kata, plus an RHOAI workbench |

## Quick start

```bash
./build.sh                        # build the sandbox image and smoke-test it
./build.sh all push               # build, test and push both images

./deploy.sh apply                                 # Agent Sandbox only
./deploy.sh --kata apply                          # Agent Sandbox on Kata
./deploy.sh --openshell apply                     # OpenShell-managed sandbox
./deploy.sh --openshell --kata apply              # OpenShell-managed sandbox on Kata
./deploy.sh [flags] render | delete               # preview, or remove
oc apply -k deploy/workbench/                     # RHOAI workbench (separate path)
```

Step-by-step guides: [docs/build.md](docs/build.md) (build, push, pin
digests) and [docs/deploy.md](docs/deploy.md) (prerequisites, key, apply,
verify, connect, delete for each mode). Also:
[docs/key-handling.md](docs/key-handling.md) (storing, seeding, rotating and
revoking the Gemini key), [docs/conversation-history.md](docs/conversation-history.md)
(what agy keeps about conversations and how to wipe it), and
[docs/image-scanning.md](docs/image-scanning.md) (Trivy scans and SBOMs).

Use an OpenShell mode for anything beyond a quick trial; see
[Deploy](#deploy) and [docs/security-posture.md](docs/security-posture.md).

`deploy.sh` deploys `agy` itself. Kata and OpenShell are cluster-wide
prerequisites that an admin installs once:
- Kata: openshell-openshift `kata/aws-nested/` (see [deploy/kata/README.md](deploy/kata/README.md))
- OpenShell: openshell-openshift's installer scripts (see [deploy/openshell/README.md](deploy/openshell/README.md))

`--kata` checks that the `openshell-kata` RuntimeClass exists, and
`--openshell --kata` checks that the gateway's default RuntimeClass is
`openshell-kata`.

## Image

The `Containerfile` builds on UBI 9 minimal. The `agy` release is pinned and
checked against its SHA512. The root-owned binary is installed at
`/usr/local/lib/agy/antigravity`, where the runtime user and agy's self-update
cannot replace it. The image runs under OpenShift's `restricted-v2` SCC with
an arbitrary UID: `HOME=/home/agy` and `/workspace` are writable by group 0.
On first run, `agy-wrapper.sh` copies `/etc/agy/settings.json`
(a ConfigMap in the cluster) into `~/.gemini/antigravity-cli/`.
The seeded settings (and the OpenShell sandbox's, written by `deploy.sh`)
set `consumerOnboardingComplete: true`, which skips agy's first-run screens.
Those screens link the
[Antigravity CLI Terms of Service](https://antigravity.google/terms) and the
[Google Privacy Policy](https://policies.google.com/privacy), which govern use
of agy. Their checkbox, ticked by default, lets Google collect your
"Interactions data". When the screens are skipped, agy's `/config` shows that
collection as off (agy 1.6.0, tested locally). agy's separate usage logs to
`play.googleapis.com` aren't affected by any setting. See
[security-posture.md](docs/security-posture.md).

The seed only applies to a home where agy hasn't run before. If agy already
started once in that home (for example a workbench home volume), it keeps
`~/.gemini/antigravity-cli/cache/onboarding.json`, which overrides the
setting. Move that file aside to skip the screens:

```bash
mv ~/.gemini/antigravity-cli/cache/onboarding.json{,.bak}
```

agy still asks once per folder whether to trust its contents. The seeded
settings leave that choice to the user.
See [Upgrading agy](docs/upgrading-agy.md) to update the pinned release.

```bash
./build.sh [sandbox|workbench|all] [test|push|run]   # default: sandbox test
```

## CI

GitHub Actions runs shell, YAML, JSON, manifest-rendering, and container
build/smoke-test checks for pushes and pull requests. A daily workflow checks
for new `agy` releases and, after updating the pin and smoke-testing both
images, commits the bump directly to `main`. Because commits pushed with
`GITHUB_TOKEN` do not start the regular CI workflow, the bump workflow
performs that image test itself. CI sets `TEST_UID=12345` so Podman's rootless
user namespace can still exercise an arbitrary, non-root container UID within
the runner's subordinate UID range; local tests retain the OpenShift-like
default UID.

Publishing remains manual: run `./build.sh all push`, then
`scripts/pin-images.sh` to pin the deployments to the pushed digests, and
rerun the cluster tests in `docs/test-plan.md` (see
[docs/build.md](docs/build.md)). The bump run's summary lists these steps.

## Deploy

Four deployment modes share the same agy image. The RHOAI workbench remains a
separate path under `workbench/` and `deploy/workbench/`.

| Mode | Command | Use for |
|---|---|---|
| Sandbox + OpenShell | `./deploy.sh --openshell apply` | **Recommended.** Egress limited by host and binary at L7 |
| OpenShell + Kata | `./deploy.sh --openshell --kata apply` | **Recommended** when you also want a VM boundary |
| Sandbox only | `./deploy.sh apply` | Development only: can reach any public host on 443 |
| Sandbox + Kata | `./deploy.sh --kata apply` | Development only: VM boundary, same egress as above |
| RHOAI workbench | `oc apply -k deploy/workbench/` | Development only: interactive use, public HTTPS egress (NetworkPolicy tested on RHOAI 3.5) |

In the direct Sandbox and workbench modes, the Gemini key is visible to the
agent. The OpenShell modes now attach a provider so the sandbox should hold
only a placeholder while the supervisor supplies the real key to the Gemini
API. The placeholder and the swap (with an echo server and a fake key) were
tested on the cluster. A real key seeded into the provider was accepted by
Google too (HTTP 429, free-tier quota; a placeholder gets 400) while the
sandbox still held only the placeholder. A successful reply needs a billed key
and hasn't been seen yet. The explicit
`--key-in-sandbox` compatibility flag restores the old, exposed-key behavior.
See [docs/security-posture.md](docs/security-posture.md) for what a compromised
`agy` can and can't do in each mode.

Each mode's full sequence (key or provider, apply, verify, connect, delete) is
in [docs/deploy.md](docs/deploy.md). The direct Sandbox modes need the
`agy-sandbox` namespace and a `gemini-api-key` Secret first. The OpenShell
modes need the key seeded with `scripts/seed-gemini-provider.sh`.

`deploy.sh` also supports `delete` and fully offline `render` actions. Add
`--egress-firewall` for a namespace-wide Google API allowlist, `--avoid-gpu`
to keep the direct Sandbox off GPU nodes, `--namespace NS` to override the
mode's namespace, or `--image IMG` to override the pinned default. OpenShell's
per-sandbox policy is its primary egress control; its EgressFirewall option is
an additional namespace-wide layer.

| File | Purpose |
|---|---|
| `deploy/base/` | Mode 1 manifests: bare `Sandbox`, NetworkPolicy, and agy settings in namespace `agy-sandbox` |
| `deploy/components/` | Optional Kustomize Components for Kata, strict egress, and GPU-node avoidance |
| `deploy/kata/` | Pointer to the Kata install in openshell-openshift (`kata/aws-nested/`) |
| `deploy/openshell/` | OpenShell policy, gateway Kata values, environment template, and install guide |
| `deploy/workbench/` | Separate RHOAI workbench deployment; not used by `deploy.sh` |

### Web UI (`agy --hub`): needs a Google or SSO sign-in

**Not usable with this repo's key handling in agy 1.6.4.** The hub's browser
UI requires signing in with a Google account or SSO, even when
`GEMINI_API_KEY` holds a working key (tested locally 2026-12-28: the page
offered only "Continue with Google" and "Sign in with SSO"). The UI bundle has
an API-key mode, but its feature flag is enabled only in the desktop (Electron)
app. Use the terminal UI (`agy` in an exec session) instead. The script and
notes below are kept for a future agy release that allows API-key auth in the
hub.

agy can serve a web UI instead of its terminal UI. `scripts/agy-ui.sh` starts
it inside the sandbox and opens a tunnel from your workstation, so nothing is
exposed on the cluster: no Service, Route, or new egress.

```bash
# OpenShell modes (tunnel over the gateway, with your OpenShell login)
scripts/agy-ui.sh start --mode openshell
# Modes 1 and 3 (oc port-forward; needs pods/portforward in agy-sandbox)
scripts/agy-ui.sh start --mode sandbox --kubeconfig "$KUBECONFIG"
```

`start` prints `http://localhost:4400/#t=<token>`. Open it in a browser on the
same workstation. The token signs you in, so treat the URL like a password.
Inside the sandbox it's kept in `~/.agy-hub-url` (mode 600), not in pod logs.
`url` prints it again, `status` shows what's running, and `stop` closes the
tunnel and stops the hub.

The hub listens only on 127.0.0.1 in the sandbox and rejects requests whose
`Host` header names a different host or port, so the local port must match
the hub's (`--port`, default 4400). Anyone who can `exec` into the sandbox can
read the URL, which matches what `exec` access already allows. agy's
`--remote-control` mode isn't used: it needs a Google account sign-in inside
the sandbox and sends the session through Google's relay.

Tested locally with podman (agy 1.6.4): start, url, status and stop.

Tested on the cluster in mode 1 (agy 1.6.4, with a placeholder key in the
`gemini-api-key` Secret). Through `oc port-forward` the page loads (HTTP 200),
a wrong `Host` header gets 401, and the local listener is on 127.0.0.1 only.
But the UI opens on a "Sign in with Google" page instead of a chat. The OAuth
redirect goes to `localhost:<random port>`, which isn't tunneled, so sign-in
fails with "connection refused". Don't complete a Google sign-in from a
sandbox: it would put a long-lived Google account credential there, which is
exactly what the provider design avoids. A local rerun with a real key showed
the same sign-in screen, so a working key doesn't help (see the start of this
section). The same tunnel checks passed in OpenShell mode 2 on Kata over
`openshell forward` (200, wrong `Host` 401, 127.0.0.1 only, URL file mode 600,
no token in pod logs). The OpenShell gateway logs a preview of every
`sandbox exec` command line. The script never puts the token in a command,
but don't pass secrets as exec arguments.

### Notes

- It's a bare `Sandbox` on purpose. In Agent Sandbox 0.9.0, the NetworkPolicies
  that `SandboxTemplate` generates select a label that never reaches the pod.
  The default template also rewrites pod DNS.
- `agy` updates itself in the background. Here the binary is read-only, so the
  pinned version is what runs. To upgrade, change the `ARG`s in the Containerfile.
- In direct Sandbox modes the Gemini key is visible inside the sandbox, so
  treat it as exposed to the agent. Use a dedicated key with a quota.

## Possible next steps

- Test the implemented OpenShell Gemini provider isolation on a cluster,
  including whether `agy` sends the key in the `x-goog-api-key` header.
- Run a real Gemini call (every test used a placeholder key).
- Kata peer pods (`kata-remote`) instead of nested virtualization.

## Test results

Read-only automated checks are in `scripts/verify.sh`; they have been linted and dry-run offline but not yet run against a cluster.

The plain Agent Sandbox deployment was tested on OpenShift 4.22 (FIPS,
OVN-Kubernetes, AWS) with Agent Sandbox 0.9.0 and passed 34 of 34 checks.
The test used a placeholder key, so a real model call wasn't covered. See
[docs/test-results.md](docs/test-results.md) and [docs/test-plan.md](docs/test-plan.md).
`agy`'s own `--sandbox` mode doesn't work under `restricted-v2`, because the
pod isn't allowed to create a user namespace. The OpenShift sandbox already
isolates the pod.

All four modes and the RHOAI workbench were later tested on the same cluster:
OpenShell on runc, sandbox on Kata (32/32, running in its own VM), OpenShell on
Kata, and the workbench (6/6). See
[docs/test-results-modes.md](docs/test-results-modes.md). That file also covers
the two fixes these modes need: the EgressFirewall rule for OpenShell and the
1Gi memory limit for the Kata operator.
