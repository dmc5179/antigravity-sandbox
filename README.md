# antigravity-sandbox

Run Google's Antigravity CLI (`agy`) in an
[Agent Sandbox](https://github.com/kubernetes-sigs/agent-sandbox) on OpenShift
(Red Hat build of Agent Sandbox 0.9.0, Technology Preview), using the Gemini
API key in headless mode.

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

`deploy.sh` deploys `agy` itself. Kata and OpenShell are cluster-wide
prerequisites that an admin installs once:
- Kata: [deploy/kata/README.md](deploy/kata/README.md)
- OpenShell: [deploy/openshell/README.md](deploy/openshell/README.md)

`--kata` checks that the `openshell-kata` RuntimeClass exists, and
`--openshell --kata` checks that the gateway's default RuntimeClass is
`openshell-kata`.

## Image

The `Containerfile` builds on UBI 9 minimal. The `agy` release is pinned and
checked against its SHA512, and the image runs under OpenShift's `restricted-v2`
SCC with an arbitrary UID: `HOME=/home/agy` and `/workspace` are writable by
group 0. On first run, `agy-wrapper.sh` copies `/etc/agy/settings.json`
(a ConfigMap in the cluster) into `~/.gemini/antigravity-cli/`.
See [Upgrading agy](docs/upgrading-agy.md) to update the pinned release.

```bash
./build.sh [sandbox|workbench|all] [test|push|run]   # default: sandbox test
```

## CI

GitHub Actions runs shell, YAML, JSON, manifest-rendering, and container
build/smoke-test checks for pushes and pull requests. A daily workflow checks
for new `agy` releases and opens an `agy-bump/<version>` pull request after
updating the pin and smoke-testing both images. Because pull requests created
with `GITHUB_TOKEN` do not start the regular CI workflow, the bump workflow
performs that image test itself. CI sets `TEST_UID=12345` so Podman's rootless
user namespace can still exercise an arbitrary, non-root container UID within
the runner's subordinate UID range; local tests retain the OpenShift-like
default UID.

Publishing remains manual: run `./build.sh all push`, update the image digest
in `deploy/workbench/notebook.yaml`, and rerun the cluster tests in
`docs/test-plan.md`. Automated bump PRs also require the repository setting
**Allow GitHub Actions to create and approve pull requests**.

## Deploy

Four deployment modes share the same agy image. The RHOAI workbench remains a
separate path under `workbench/` and `deploy/workbench/`.

| Mode | Command |
|---|---|
| Sandbox only | `./deploy.sh apply` |
| Sandbox + OpenShell | `./deploy.sh --openshell apply` |
| Sandbox + Kata | `./deploy.sh --kata apply` |
| OpenShell + Kata | `./deploy.sh --openshell --kata apply` |

For the direct Sandbox modes, create the namespace and API-key Secret first:

```bash
oc new-project agy-sandbox
oc -n agy-sandbox create secret generic gemini-api-key \
  --from-literal=GEMINI_API_KEY="$GEMINI_API_KEY"
./deploy.sh apply
oc -n agy-sandbox exec -it agy -- agy
```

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
| `deploy/kata/` | Admin-installed, cluster-scoped Kata infrastructure and ordered install/teardown guide |
| `deploy/openshell/` | OpenShell policy, gateway Kata values, environment template, and install guide |
| `deploy/workbench/` | Separate RHOAI workbench deployment; not used by `deploy.sh` |

### Notes

- It's a bare `Sandbox` on purpose. In Agent Sandbox 0.9.0, the NetworkPolicies
  that `SandboxTemplate` generates select a label that never reaches the pod.
  The default template also rewrites pod DNS.
- `agy` updates itself in the background. Here the binary is read-only, so the
  pinned version is what runs. To upgrade, change the `ARG`s in the Containerfile.
- The Gemini key is visible inside the sandbox, so treat it as exposed to the agent.

## Possible next steps

- Run a real Gemini call (every test used a placeholder key).
- Try OpenShell policy protocol `rest` (L7) for `agy`; only `tcp` has been tested.
- Kata peer pods (`kata-remote`) instead of nested virtualization.

## Test results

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
