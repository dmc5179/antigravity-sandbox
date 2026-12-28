# Security posture

What a fully compromised `agy` can and can't do in each deployment mode, which
components you're trusting, and the risks that remain. The structure follows
Red Hat's
[CAI Field Manual for Agent Security](https://github.com/rh-aiservices-bu/CAI-Field-Manual-Agent-Security)
("Security posture" and "Credential posture" pages). This repo covers only that
manual's first section, sandboxing the agent. Tool gating and agent identity
aren't used here; see [What's out of scope](#whats-out-of-scope).

## The threat

`agy` is an agent: it decides which commands to run and which services to
call, based on text it reads, such as prompts, files in the workspace and model
output. Assume that at some point it will do exactly what an attacker's text
tells it to. For each mode, the question is: what's the worst a fully
compromised `agy` can do next?

Two things decide the answer:
- what the agent can **reach**: network egress, files, other pods
- what it **holds**: the Gemini API key and any service account token

## Mode by mode

| Mode | A compromised `agy` can | It can't | Because |
|---|---|---|---|
| 1. Agent Sandbox only (`./deploy.sh apply`) | Read the Gemini key from its environment. Send the key and the workspace to **any public host on port 443**. Write to `/home/agy` and `/workspace`. | Reach cluster services, node or cloud metadata, or private ranges. Get root or capabilities. Use the Kubernetes API. Accept inbound connections. | NetworkPolicy allows only DNS and 443 to public IPs; private, link-local and CGNAT ranges are excluded. The pod runs as non-root with all capabilities dropped, `RuntimeDefault` seccomp and `automountServiceAccountToken: false`. |
| 1 + `--egress-firewall` | Same as mode 1, except egress is limited to the IPs that `generativelanguage.googleapis.com` resolves to, which can still leak the key (see residual risks). | Reach other internet hosts, unless they're served from the same Google front-end IPs. | An OVN EgressFirewall allows one `dnsName`, then denies `0.0.0.0/0`. |
| 3. Agent Sandbox on Kata (`--kata`) | Same as mode 1 (or 1 + EgressFirewall). | Same as mode 1. In addition, a kernel or container-runtime exploit lands in a lightweight VM, not on the worker node. | The pod runs in its own VM with its own guest kernel (the `openshell-kata` RuntimeClass, on a dedicated tainted node). Kata changes the *isolation* boundary, not the network or credential posture. |
| 2. OpenShell (`--openshell`) | Read an OpenShell placeholder from its environment. Call the Gemini API with the real key, which the supervisor substitutes, including uploading data under your key. **Placeholder, swap and a real key (Google returned 429 quota, not invalid key) tested.** | Read the real key directly. Reach any host other than `generativelanguage.googleapis.com:443`. Let another binary (`curl`, `python`, a dropped script) reach even that host. Read or write outside the allowed paths. Change its own policy. | `deploy.sh` attaches the `gemini` provider. Its profile and the sandbox policy restrict the credential and traffic to the Gemini host and `/usr/local/lib/agy/antigravity`; the supervisor inspects traffic at L7 (`protocol: rest`). `agy` sends the key in the header the profile substitutes. |
| 4. OpenShell on Kata (`--openshell --kata`) | Same as mode 2. | Same as mode 2, plus the VM boundary from mode 3 around the workload pod. | Kata is the OpenShell gateway's default RuntimeClass. The supervisor pod stays on a regular worker. |
| RHOAI workbench (`deploy/workbench/`) | Read the Gemini key from its environment. Send it and workspace data to any public IPv4 host on TCP 443. Reach any IPv4 host on TCP 6443 for API reviews. Use whatever the workbench's service account can do. **Policy tested on RHOAI 3.5.** | Reach private, link-local, or CGNAT addresses on TCP 443. Accept connections except through the OpenShift router namespace. | A NetworkPolicy allows router ingress, cluster DNS, broad TCP 6443 for the injected `kube-rbac-proxy`, and public HTTPS. An optional namespace EgressFirewall narrows public egress to the Gemini API. The workbench remains a development environment, not an agent sandbox. |

### The key out of the box: placeholder, swap and real key tested

In modes 2 and 4, `deploy.sh` now attaches a Gemini *provider*. The intended
result is that the sandbox sees only a placeholder
(`openshell:resolve:env:…`) and the supervisor's proxy swaps in the real key on
requests to `generativelanguage.googleapis.com`, and nowhere else. A
compromised `agy` that prints its environment would then leak only a string
usable from inside that sandbox toward that host. This is the manual's central
credential pattern ("a credential the agent uses but never holds").

Status, tested 2026-12-17 on OpenShell 0.1.7 with a placeholder key, on runc
and Kata:
- The profile passed `provider profile lint` unchanged.
- The sandbox's `GEMINI_API_KEY` held only an `openshell:resolve:env:…`
  placeholder.
- `agy` sends the key only in `x-goog-api-key` (see
  [agy-network-behaviour.md](agy-network-behaviour.md)), and the supervisor
  logged its POST as `ALLOWED … [policy:_provider_gemini engine:l7]`.
- `curl` from the same sandbox was denied.
- The swap itself was proven with an echo test: a test provider with the same
  `x-goog-api-key` header style stored a fake marker string. The sandbox held
  only the placeholder, and an echo server in the cluster received the marker
  and never the placeholder
  ([test results](test-results-modes.md#provider-key-swap-echo-test-and-spiffe-csi-check-2026-12-17)).
- Real key, 2026-12-28 (agy 1.6.4 on Kata): a free-tier key stored in the
  provider got HTTP 429 (quota) from Google, not the 400 `API_KEY_INVALID`
  a placeholder gets. The sandbox still held only the placeholder, and the
  key appeared in no gateway, supervisor or workload pod log
  ([test results](test-results-modes.md#agy-164-web-ui-tunnels-and-a-real-key-through-the-provider-2026-12-28)).
  A successful model reply (billed key) hasn't been run.

The opt-in `--key-in-sandbox` flag retains the old behavior for compatibility
and exposes the real key.

The binary path inside the read-only `/usr` tree and
`landlock.compatibility: hard_requirement` were tested on the same runs. Both
runtimes accepted the policy, and a write under `/usr` was denied.

## Credential posture

| | Mode 1 / 3 | Mode 2 / 4 provider (placeholder and swap tested) | Mode 2 / 4 `--key-in-sandbox` (legacy) | Workbench |
|---|---|---|---|---|
| Inside the agent's environment | Real Gemini key, from Secret `gemini-api-key` | Placeholder only (tested) | Real Gemini key, from `openshell sandbox create --env` | Real Gemini key, from Secret `gemini-api-key` (optional) |
| Where else the key lives | The Secret in `agy-sandbox` | The gateway's encrypted credential store | The OpenShell gateway's sandbox spec; also briefly in `deploy.sh`'s process arguments on the workstation that runs it | The Secret in `agy-workbench` |
| Kubernetes API token in the pod | None (`automountServiceAccountToken: false`) | None in the workload pod (tested 2026-12-18). The separate supervisor pod has a projected token for the OpenShell gateway audience only, 1 h | Not checked (same pod settings as provider mode expected) | Not in the agy container: an empty volume masks the token path there (tested 2026-12-18). The `kube-rbac-proxy` sidecar keeps the `agy` service account's cluster API token (~1 h, renewed automatically). The SA has `system:auth-delegator` (TokenReview, SubjectAccessReview) and create/read/update/delete on `lmevaljobs` in `agy-workbench` (RBAC read by the cluster's lab controller, 2026-12-18) |
| Who else can read the key | Anyone who can read Secrets or `exec` into pods in the namespace | OpenShell gateway administrators | Anyone who can read the Sandbox or pods in the gateway namespace, or use the OpenShell CLI on that gateway | Anyone who can read Secrets or `exec` into pods in the namespace |

## What you're trusting

| Component | Trusted to | Notes |
|---|---|---|
| OVN-Kubernetes | Enforce NetworkPolicy and EgressFirewall | The default OpenShift CNI enforces both. |
| Agent Sandbox controller (0.9.0, Tech Preview) | Create the pod as specified | A bare `Sandbox` is used because template-generated NetworkPolicies in 0.9.0 select a label that never reaches the pod. |
| OpenShell gateway and supervisor (0.1.7) | Hold the policy and provider key; enforce egress per binary; terminate and inspect TLS for the Gemini host | The placeholder in the sandbox and the header swap were tested (echo test). On this install both the supervisor pod and the workload pod ran under `restricted-v2`. The privileged SCC that the field manual's 0.0.116 install needs (its first named residual risk) wasn't needed there. |
| OpenShift sandboxed containers (Kata, OSC 1.14.0) | Keep the workload inside its VM | The guest uses the same RHCOS kernel build as the node, but runs it as a separate kernel instance in the VM. |
| The kubelet and the API server | Gate `oc exec` and Secret reads with RBAC | `oc exec` is the only way in for modes 1 and 3; there's no ingress. |
| Google | Serve the Gemini API at `generativelanguage.googleapis.com` | The pinned `agy` release is checked against its SHA512 at build time. |

## Residual risks

- **Provider substitution is proven up to Google's quota check, not a full
  reply.** `agy` sends the key in `x-goog-api-key`. On the cluster the sandbox
  saw only a placeholder, an echo test showed the proxy swapping in the
  stored value, and a real free-tier key delivered that way got 429 (quota)
  rather than 400 (invalid key). A billed key's successful turn hasn't been
  run. Modes 1, 3, the
  workbench, and OpenShell's legacy `--key-in-sandbox` mode still put the real
  key inside the box. Use a dedicated, quota-limited key and rotate it if you
  suspect a leak.
- **Mode 1 and 3 egress is "any public host on 443".** A NetworkPolicy can't
  allow by hostname. Without `--egress-firewall`, data exfiltration is one
  HTTPS request away.
- **EgressFirewall `dnsName` rules go stale.** OVN resolves the name on its own
  schedule, and Google rotates IPs, so the allow rule can stop matching and
  `agy` times out. This is the opposite failure from a leak, but it pushes
  people toward wide CIDR allows. See the "Known limitation" section in
  [deploy/openshell/README.md](../deploy/openshell/README.md).
- **IP-based allows to Google are wider than one API.** Google's front-end IPs
  serve many Google-hosted names. An EgressFirewall rule (`dnsName` or CIDR)
  allows traffic by IP, so a client that sets a different TLS SNI and `Host`
  header may reach other services on the same front ends, possibly including
  ones an attacker hosts on Google Cloud. Not tested here. The OpenShell
  supervisor checks the host at L7, so modes 2 and 4 don't have this gap.
- **The workbench pod still holds a cluster API token, in the sidecar.** By
  default RHOAI mounts the `agy` service account's token into every
  container, including agy's. `deploy/workbench/notebook.yaml` now mounts an
  empty read-only volume over the token path in the agy container only, so
  Kubernetes gives the token to the `kube-rbac-proxy` sidecar alone. Tested
  2026-12-18 on RHOAI 3.5: the agy container has no token, an API call from
  it without one gets 403, the mount survives the controller's reconcile, and
  logged-in workbench access still works. The account keeps its rights
  (`system:auth-delegator`, `lmevaljobs` in the namespace), so a compromise
  that reaches the sidecar still gets them. This relies on Kubernetes'
  per-container mount rule, not a documented RHOAI setting, so recheck it
  after upgrades.
- **agy sends telemetry that can't be turned off in the CLI.** agy 1.6.0
  posts usage logs to `play.googleapis.com/log`, in headless and interactive
  mode. The capture saw no key in those requests. Turning telemetry off in
  agy's `/config` didn't stop them, and no settings key or environment
  variable did either (local test, 2026-12-18). Only egress rules stop it.
  The OpenShell modes deny the host. The workbench sends it, because it
  allows public HTTPS unless its optional EgressFirewall component is
  applied. Modes 1 and 3 send it unless `--egress-firewall` is used.
- **The web UI's sign-in URL is a bearer credential.** `scripts/agy-ui.sh`
  runs `agy --hub` on 127.0.0.1 inside the sandbox and tunnels to it with
  `openshell forward` or `oc port-forward`. No Service, Route or egress is
  added. Anyone who holds the `#t=` URL and can open a tunnel can drive the
  agent. The script keeps the URL in `~/.agy-hub-url` (mode 600) rather than
  in pod logs, so reading it takes the same `exec` access that already
  allows running agy directly. On a shared workstation, other local users
  can also reach the forwarded port.
  In 1.6.4 the hub UI requires "Continue with Google" or "Sign in with SSO"
  even with a working API key (the API-key mode is enabled only in the
  desktop app), so the web UI isn't a supported path here. A completed sign-in would leave a Google account
  credential inside the sandbox, outside the provider's protection, so don't
  sign in there. agy's OAuth callback listens on a random `localhost` port
  inside the sandbox, and the tunnel carries only the hub port, so sign-in
  can't complete through it. In the one test it failed with "connection
  refused" and nothing was stored.
- **The OpenShell gateway logs exec command lines.** The gateway (`openshell-0`)
  logs a `command_preview` of every `openshell sandbox exec` at INFO, so
  anything passed as an exec argument ends up in the gateway pod's logs,
  readable by anyone with `pods/log` in the gateway namespace. Seed
  credentials only through `provider create/update --credential NAME`, which
  reads the value from the environment (tested: a real key seeded that way
  appeared in no gateway, supervisor or workload pod log). Never type a
  secret into an exec command.
- **Allowed doesn't mean harmless.** In modes 2 and 4 the provider allows only
  `POST /v1beta/models/*:streamGenerateContent` (tested: other methods and
  paths get an L7 403). `agy` can still send any prompt or content to any
  Gemini model under your key. In `--key-in-sandbox` mode the broader
  `read-write` rule applies, which also reaches the Files and cached-content
  endpoints. See "Protocol `rest`" in
  [deploy/openshell/README.md](../deploy/openshell/README.md).
- **The workbench policy is version-sensitive.** It depends on the
  controller adding `notebook-name: agy`, the router namespace carrying the
  expected ingress-policy label, and API service traffic reaching endpoints on
  TCP 6443. All three held on RHOAI 3.5 with OVN-Kubernetes (tested
  2026-12-17); recheck after RHOAI upgrades. Its API exception allows TCP 6443 to any IPv4 address because the
  endpoint CIDRs are cluster-specific. The default still allows any public
  host on TCP 443, and the optional EgressFirewall's `dnsName` limitation and
  shared-front-end risk apply. It's meant for a person working with `agy`
  interactively, not for running it unattended.
- **Persistent volumes outlive the agent.** `/home/agy` and `/workspace` keep
  sign-in state, conversations and anything the agent wrote. A compromised
  session can plant files that a later session, or a person, reads. Delete the
  PVCs to reset.
- **Tech Preview components.** Agent Sandbox 0.9.0 is Tech Preview, and the
  OpenShell build is a Red Hat preview (`0.1.7-rhaiv.0`).

## What's out of scope

These sections of the field manual don't apply yet, because `agy` here has no
tools beyond its own built-in ones:
- MCP servers behind the MCP Gateway, with per-user tool gating (Keycloak
  roles, Authorino)
- attested agent identity (SPIFFE/SPIRE, Keycloak token exchange). A check on
  2026-12-17 found that OpenShell 0.1.7 sandboxes all run as one service
  account, so ZTWIM's default rule would give every sandbox the same SPIFFE
  ID. Mounting the SPIFFE CSI volume also needs the gateway's
  `allowDriverConfig` setting, which is off.
- verified provenance in MLflow traces

Also out of scope: model-side defenses (guardrails, prompt filtering) and rate
limiting.

## Recommendation

- For anything beyond a quick trial, use an **OpenShell mode**: 2, or 4 when
  you want the VM boundary too. It's the only mode where egress is limited by
  host *and* binary at L7.
- Treat modes 1 and 3 and the workbench as **development only**. If you use
  mode 1 or 3, add `--egress-firewall`, accepting its staleness limitation.
- Use a dedicated Gemini key with a quota until the provider change lands.
