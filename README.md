# antigravity-sandbox

Run Google's Antigravity CLI (`agy`) in an
[Agent Sandbox](https://github.com/kubernetes-sigs/agent-sandbox) on OpenShift
(Red Hat build of Agent Sandbox 0.9.0, Technology Preview), using the Gemini
API key in headless mode.

## Image

The `Containerfile` builds on UBI 9 minimal. The `agy` release is pinned and
checked against its SHA512, and the image runs under OpenShift's `restricted-v2`
SCC with an arbitrary UID: `HOME=/home/agy` and `/workspace` are writable by
group 0. On first run, `agy-wrapper.sh` copies `/etc/agy/settings.json`
(a ConfigMap in the cluster) into `~/.gemini/antigravity-cli/`.

```bash
./build.sh          # build, then smoke-test as a random UID
./build.sh run      # interactive local session (export GEMINI_API_KEY first)
./build.sh push     # build, test, push to quay.io/danclark/agy-sandbox
```

## Deploy

```bash
oc new-project agy-sandbox
oc -n agy-sandbox create secret generic gemini-api-key \
  --from-literal=GEMINI_API_KEY="$GEMINI_API_KEY"
oc apply -k deploy/
oc -n agy-sandbox exec -it agy -- agy
```

| File | Purpose |
|---|---|
| `deploy/sandbox.yaml` | Bare `Sandbox`, with PVCs for HOME and `/workspace`, the key from a Secret, and `sleep infinity` as the main process |
| `deploy/networkpolicy.yaml` | No ingress; egress to cluster DNS and to public HTTPS only (private and metadata ranges blocked) |
| `deploy/egressfirewall.yaml` | Optional, namespace-wide: allow only Google API hosts |
| `deploy/settings.json` | `agy` settings (`modelProvider: gemini`) |
| `deploy/patches/avoid-gpu-nodes.yaml` | Optional: keeps the pod off nodes labeled `nvidia.com/gpu.present` (turn it on in `kustomization.yaml`) |

### Notes

- It's a bare `Sandbox` on purpose. In Agent Sandbox 0.9.0, the NetworkPolicies
  that `SandboxTemplate` generates select a label that never reaches the pod.
  The default template also rewrites pod DNS.
- `agy` updates itself in the background. Here the binary is read-only, so the
  pinned version is what runs. To upgrade, change the `ARG`s in the Containerfile.
- The Gemini key is visible inside the sandbox, so treat it as exposed to the agent.

## Possible next steps

- Agent Sandbox with Kata (`runtimeClassName: kata` / `kata-remote`)
- OpenShell (RHOAI Developer Preview) for egress policy per sandbox
- An RHOAI workbench image with `agy` installed

## Test results

The plain Agent Sandbox deployment was tested on OpenShift 4.22 (FIPS,
OVN-Kubernetes, AWS) with Agent Sandbox 0.9.0 and passed 34 of 34 checks.
The test used a placeholder key, so a real model call wasn't covered. See
[docs/test-results.md](docs/test-results.md) and [docs/test-plan.md](docs/test-plan.md).
`agy`'s own `--sandbox` mode doesn't work under `restricted-v2`, because the
pod isn't allowed to create a user namespace. The OpenShift sandbox already
isolates the pod.
