# Test results: OpenShell, Kata and RHOAI workbench modes

Measured 2026-12-16 on OpenShift 4.22 (FIPS, OVN-Kubernetes, AWS). Versions:
Agent Sandbox 0.9.0, OpenShift sandboxed containers 1.14.0 (Kata with nested
virtualization on one m8i.2xlarge node), OpenShell gateway chart 0.1.7
(`0.1.7-rhaiv.0`) with CLI 0.1.7, and RHOAI 3.5. Every run used a placeholder
Gemini key. Google's `API_KEY_INVALID` reply shows the request got through,
but no run tested a real model answer. Mode 1 (plain sandbox on runc) is in
[test-results.md](test-results.md).

| Mode | Command | Result |
|---|---|---|
| 2. Sandbox + OpenShell (runc) | `./deploy.sh --openshell apply` | Works, after the EgressFirewall fix below |
| 3. Sandbox + Kata | `./deploy.sh --kata apply` | 32/32 |
| 4. OpenShell + Kata | `./deploy.sh --openshell --kata apply` | Works |
| RHOAI workbench | `oc apply -k deploy/workbench/` | 6/6 |

## Mode 2: OpenShell on runc

- Each sandbox runs as two pods: the workload pod (the `agent` container plus
  bootstrap and workspace init containers) and a separate supervisor pod. Both
  run under `restricted-v2`.
- Network policy is enforced per binary by the supervisor, which intercepts
  traffic transparently (no proxy environment variables). Only
  `/opt/agy/antigravity` may reach `generativelanguage.googleapis.com:443`.
  `curl` to the same host gets
  `DENIED /usr/bin/curl -> generativelanguage.googleapis.com:443 [transparent_tcp_policy_denied]`.
  `github.com` gets `NET:REFUSE [policy_dns_ineligible]`.
- Protocol `tcp` works. OpenShell 0.1.7 rejects `tls`. The policy is attached at
  `sandbox create`, so changing it means recreating the sandbox.
- The default filesystem policy blocked running `/opt/agy/antigravity`, so the
  policy adds `/opt` as read-only.
- **EgressFirewall:** the OpenShell installer adds a namespace EgressFirewall
  that ends with `Deny 0.0.0.0/0`. Even after the sandbox policy allowed `agy`,
  OVN dropped its packets, so `agy` timed out with no denial in the supervisor
  log. Adding an Allow rule for `generativelanguage.googleapis.com` above the
  Deny fixed it (`deploy/openshell/egressfirewall-allow-gemini.json`). Rerunning
  the installer drops the rule, so apply it again after every install.
- `agy` also tries to reach `play.googleapis.com`, probably for telemetry, but
  works without it, so that host stays blocked.

## Mode 3: plain Agent Sandbox on Kata

- The pod is scheduled only on the Kata node, using RuntimeClass `openshell-kata`
  (handler `kata`, overhead 250m CPU and 350Mi memory, nodeSelector
  `agy.kata/pool=true`, toleration for the `kata` taint), under `restricted-v2`.
- **Proof it runs in a VM:**
  - The container can read a boot log starting at `0.000000` with the Kata
    guest kernel command line, which a `restricted-v2` container could never do
    for the host.
  - `MemTotal` is about 4 GiB, while the node has 32 GiB.
  - The guest runs the same RHEL kernel build as the host. That's normal for
    OpenShift sandboxed containers on RHCOS.
- **Speed:** the pod was Ready in 20 s, against 21 s on runc. After the pod was
  deleted, the controller recreated it and it was Ready in 28 s, with the PVC
  data intact.
- **Same as runc:** the NetworkPolicy results were identical, and the
  placeholder key got `API_KEY_INVALID`.

## Mode 4: OpenShell on Kata

- OpenShell 0.1.7 can't set a RuntimeClass per sandbox, so Kata has to be the
  gateway-wide default:
  `helm upgrade openshell ... --reuse-values --set server.defaultRuntimeClassName=openshell-kata`
  (`deploy/openshell/values-kata.yaml`). After that, every sandbox from that
  gateway runs on Kata.
- The workload pod ran on the Kata node with `openshell-kata`, while the
  supervisor pod stayed on a regular worker. Inside the sandbox, `MemTotal` was
  1.9 GiB and the guest boot log was visible.
- `agy` reached Gemini (`API_KEY_INVALID` in under 3 s), `curl` to Google and
  GitHub was denied, and the supervisor log showed no nftables errors.

## RHOAI workbench

- The image is `workbench/Containerfile`: the public UBI 9 based ODH code-server
  image (`odh-workbench-codeserver-datascience-cpu-py312-ubi9:3.5-v1.46`, pinned
  by digest) with `agy` added. Using that base instead of the RHOAI
  `registry.redhat.io` image means the result can be pushed to a public
  registry.
- The `Notebook` CR is created directly in a project namespace, without
  registering an image in `redhat-ods-applications`. The workbench controller
  injects the `kube-rbac-proxy` auth sidecar, and the workbench shows up in the
  dashboard.
- `agy` 1.5.32 ran as an arbitrary UID with GID 0, the home PVC was writable,
  and the settings file was copied in. Google rejected the placeholder key with
  `API_KEY_INVALID`.

## Installing Kata: lessons

- The OpenShift sandboxed containers 1.14.0 controller was OOMKilled at its
  default 256Mi limit right after leader election. As a result, the KataConfig
  never reconciled and its status stayed empty. Raising the limit to 1Gi with
  `spec.config.resources` on the Subscription fixed it
  (`deploy/kata/osc-namespace-operatorgroup-subscription.yaml`). Memory use grows
  with the number of ClusterServiceVersions in the cluster: ~465Mi steady state
  with ~1,200 CSVs here, and clusters with ~6,000 CSVs have needed 4Gi. This is a
  known OSC 1.14.0 issue.
- The dedicated MachineSet, its taint and the `kataConfigPoolSelector`
  (`agy.kata/pool=true`) kept the rollout to one node. Only that node rebooted,
  and the existing workers, masters and GPU node never cordoned or rebooted.
- Use Manual InstallPlan approval, and approve only the sandboxed containers
  InstallPlan, by name.

## Known limitation: EgressFirewall `dnsName` for Google APIs

A later re-test showed the `generativelanguage.googleapis.com` dnsName rule
failing with no other change: connections to the IPs pods resolved
(`172.217.115-119.4`) timed out. A temporary `172.217.0.0/16` allow made them
connect right away. This cluster doesn't use DNSNameResolver, and OVN's
resolved set lags behind Google's rotating IPs. The rule is kept as it is and
documented. See the workarounds in `deploy/openshell/README.md`.

## Batch 1: provider, hardening, workbench policy and `verify.sh` (2026-12-17)

Same cluster after a power cycle: OpenShell 0.1.7 (`0.1.7-rhaiv.0`), OSC 1.14.0,
RHOAI 3.5. Image `quay.io/danclark/agy-sandbox@sha256:1fa6a9b5…` (agy 1.5.32 at
`/usr/local/lib/agy/antigravity`). Placeholder key only, so no real model
response.

- **Gemini provider (modes 2 and 4, runc and Kata):**
  - `openshell provider profile lint` passed `deploy/openshell/gemini-provider-profile.yaml`
    unchanged, and `scripts/seed-gemini-provider.sh` created provider `gemini`.
  - In the sandbox, `GEMINI_API_KEY` held only an `openshell:resolve:env:…`
    placeholder.
  - OpenShell added its own policy for the provider: the supervisor logged
    `HTTP:POST … ALLOWED … [policy:_provider_gemini engine:l7]`, and `curl` from
    the same sandbox got `transparent_tcp_policy_denied`.
  - Google returned `API_KEY_INVALID`. With a placeholder stored as the key,
    that response is the same whether or not the supervisor swapped the key in,
    and OpenShell doesn't log the swap. **The key swap itself isn't proven
    yet.**
- **Hardening (runc and Kata):** both runtimes accepted
  `landlock.compatibility: hard_requirement`, the sandbox became Ready, and
  `touch /usr/x` failed. agy ran from `/usr/local/lib/agy`, and `/opt/agy` was
  absent.
- **Gateway runtime switch:** to get runc in mode 2, `helm upgrade --reuse-values
  --set-string server.defaultRuntimeClassName=""` dropped the field, and setting
  it back to `openshell-kata` restored mode 4.
- **Workbench NetworkPolicy:** 13 of 13 checks passed. The pod rolled to the new
  digest by itself.
  - `notebook-name=agy` selected it, alongside the controller's own
    `agy-ctrl-np` and `agy-kube-rbac-proxy-np`.
  - The dashboard sign-in redirect worked, and `kube-rbac-proxy` showed no API
    errors.
  - Gemini and the Kubernetes API were reachable. A cross-namespace service
    timed out, and cloud metadata was refused.
- **`scripts/verify.sh`:** 48 PASS, 0 FAIL across all five modes (sandbox 10,
  kata 14, openshell 9, openshell-kata 10, workbench 5). Three script fixes came
  out of the live run:
  - select the OpenShell workload pod by name (`default--agy`)
  - always pass `-g <gateway>`
  - poll for OCSF events, which can arrive a few seconds after the command
    returns
- In this run the EgressFirewall `dnsName` rule matched, so no temporary CIDR
  allows were needed.

## Batch 2: POST-only Gemini rule and NetworkPolicy inventory (2026-12-17)

- **POST-only:** OpenShell network rules are a union. A sandbox created with
  both the provider and the old `gemini_api` policy rule had two `read-write`
  rules for the host (`gemini_api` and `_provider_gemini`). The restriction
  only took effect when the profile endpoint carried an L7 rule (`POST
  /v1beta/models/*:streamGenerateContent`) and the policy's own Gemini rule was
  removed. With that, 0.1.7 accepted the profile, agy's call was allowed
  (`API_KEY_INVALID`), a `GET /v1beta/models` and a `POST …:generateContent`
  got HTTP 403 with `DENIED … engine:l7`. This is now the checked-in default.
- **NetworkPolicies in `openshell-agy`:** nothing was missing. The 0.1.7 chart
  and controller already restrict the gateway (router, supervisors, dashboard
  to 8080; monitoring to 9090), the supervisors (gateway to 2222), the workload
  pods (their supervisor to 5500, plus a per-sandbox `os-control-*` policy that
  pairs the two pods) and the dashboard (router to 4180). No policy was added.
- **Gemini EgressFirewall rule:** not tested live. The installer's namespace
  EgressFirewall ends in `Deny 0.0.0.0/0`, so the Gemini allow is needed for as
  long as that EgressFirewall exists. Dropping it is an installer decision in
  openshell-openshift.

## Provider key swap (echo test) and SPIFFE CSI check (2026-12-17)

OpenShell 0.1.7 gateway in `openshell-agy`, Kata runtime, fake credentials only.

- **Provider key swap: proven.** A temporary echo server (UBI Python, pinned
  by digest, restricted-v2) ran in the gateway namespace. A test provider
  profile stored a fake marker string with `auth_style: header`,
  `header_name: x-goog-api-key`. Inside the sandbox, `printenv` showed only
  `openshell:resolve:env:…_ECHO_TEST_TOKEN`. curl sent that placeholder in
  `x-goog-api-key`, and the echo server received the marker. The placeholder
  never reached it. The supervisor logged `HTTP:POST ALLOWED … [policy:_provider_echo_test
  engine:l7]`. Plain HTTP to a cluster Service worked with no `allowed_ips`
  and no NetworkPolicy change. Everything was deleted afterwards.
- **SPIFFE CSI: not mounted; needs a gateway setting.** ZTWIM's fallback
  ClusterSPIFFEID covers the gateway namespace, so a sandbox pod would get
  `spiffe://<trust-domain>/ns/openshell-agy/sa/openshell-sandbox`. All
  sandboxes run as the `openshell-sandbox` service account, so they would
  share that one ID. The `csi.spiffe.io` driver runs on the Kata node. The
  only way to add the volume is `openshell sandbox create --driver-config-json`,
  which needs `server.drivers.kubernetes.allowDriverConfig=true` in the
  gateway's Helm values. That is off, and it was not changed. The mount and
  SVID fetch are untested.

## agy 1.6.0 on the cluster (2026-12-18)

Images `agy-sandbox:1.6.0` (`sha256:3367679b…`) and `workbench-1.6.0`
(`sha256:7f6db767…`). Placeholder Gemini key only: no real key was available,
so a real-key call is still untested.

- **Workbench:** the Notebook rolled to the new digest, the pod came back 2/2
  with agy 1.6.0, and `scripts/verify.sh --mode workbench` passed 5/5.
- **OpenShell on Kata, POST-only provider:** headless `agy -p` reached Google
  (`API_KEY_INVALID`). The model call was `POST
  /v1beta/models/gemini-3.1-pro-preview:streamGenerateContent`, allowed by
  `_provider_gemini` at L7. `scripts/verify.sh --mode openshell-kata` passed
  10/10.
- **Denied, as intended:** agy's keyless telemetry to `play.googleapis.com`
  (about 100 connection attempts in the run) and, during interactive first-run
  onboarding, `www.gstatic.com`. curl to the Gemini host was denied too. agy's
  headless call worked despite these denies.
- **Interactive agy: not verified.** In three tries through a pseudo-terminal,
  agy stopped at its first-run onboarding (terms and data-use screens) and
  never sent a prompt. Whether interactive mode needs more endpoints is still
  unknown.
- **Kubernetes API tokens (read-only check):** the OpenShell workload pod
  sets `automountServiceAccountToken: false` and has no token. Its supervisor
  pod has a projected token for audience `openshell-gateway` only (1 h). The
  workbench pod has the usual service-account token for the cluster API, in
  both containers.

## Workbench: API token kept out of the agy container (2026-12-18)

RHOAI 3.5. `notebook.yaml` mounts an empty read-only volume over the
service-account token path in the agy container only.

- The agy container's token directory was empty. A SelfSubjectReview from
  inside it, sent without a token, got 403.
- The `kube-rbac-proxy` sidecar still had its projected token, stayed ready
  with no restarts, and logged no TokenReview or SubjectAccessReview errors.
- After more than 5 minutes Ready, the pod was unchanged and the mount was
  still there, so the notebook controller's reconcile keeps it.
- A request through the workbench URL with a fresh OIDC token from the
  `agents` realm was passed through to the code-server container. The same
  request without a token was redirected to Keycloak.
- `scripts/verify.sh --mode workbench` passed 5/5.

## agy 1.6.1: interactive mode and the workbench (2026-12-19)

Images `agy-sandbox:1.6.1` (`sha256:3d86abe8…`) and `workbench-1.6.1`
(`sha256:c18f44be…`). Placeholder Gemini key only.

- **OpenShell on Kata, interactive:** with `consumerOnboardingComplete`
  seeded by `deploy.sh`, a fresh sandbox home skipped agy's first-run screens.
  agy asked once whether to trust the workspace folder, then sent the prompt
  and showed `API_KEY_INVALID`. The supervisor allowed only `POST`s to
  `/v1beta/models/gemini-3.1-pro-preview:streamGenerateContent` and
  `/v1beta/models/gemini-3.1-flash-lite:streamGenerateContent`, under
  `_provider_gemini` at L7. It denied agy's connections to
  `play.googleapis.com` (telemetry) and `www.gstatic.com` (fetched by the
  interactive UI), and curl's connection to the Gemini host. agy worked
  despite those denies. Headless `agy -p` worked too, and
  `scripts/verify.sh --mode openshell-kata` passed 10/10.
- **Workbench:** rolled to the 1.6.1 image with the token mask kept, and
  `scripts/verify.sh --mode workbench` passed 5/5. The agy container still had
  no token (a tokenless API call got 403). Interactive agy still showed the
  first-run screens, even after `consumerOnboardingComplete` was added to the
  existing `settings.json`. The home volume also had
  `~/.gemini/antigravity-cli/cache/onboarding.json` from an earlier first
  run, with its completion flags false, and agy 1.6.1 follows that file.
- **Workbench fix:** after `cache/onboarding.json` was moved to
  `onboarding.json.bak`, interactive agy skipped the first-run screens and
  went straight to the folder-trust question. That question was left
  unanswered. agy then rewrote `onboarding.json` with
  `consumerOnboardingComplete: true`.

## agy 1.6.4: web UI tunnels and a real key through the provider (2026-12-28)

Image `agy-sandbox:1.6.4` (`sha256:835597f4…`), OpenShell 0.1.7.

- **Web UI, mode 1 (`oc port-forward`):** `scripts/agy-ui.sh start --mode
  sandbox` started `agy --hub` in the pod and tunneled 127.0.0.1:4400. The
  page returned 200, a wrong `Host` header got 401, the URL file was mode
  600, and the token wasn't in the pod logs. In a browser the UI showed
  "Sign in with Google" (the pod held a placeholder key). The OAuth redirect
  went to an untunneled `localhost` port and failed, and nothing was stored
  under `~/.gemini`.
- **Web UI, OpenShell on Kata (`openshell forward`):** the same checks
  passed. The gateway log (`openshell-0`) records a preview of every
  `sandbox exec` command line; the hub token isn't in any of them.
- **Real key through the provider, OpenShell on Kata:** a personal
  free-tier key was seeded into provider `gemini` from an environment
  variable, used for one `agy -p` call and replaced with the placeholder
  about 40 seconds later. Google answered HTTP 429 `RESOURCE_EXHAUSTED`
  (free-tier limit 0 for `gemini-4-neon`) rather than the 400
  `API_KEY_INVALID` a placeholder gets, so the key the proxy substituted was
  accepted. The supervisor allowed only `POST
  /v1beta/models/gemini-4-neon:streamGenerateContent` under
  `_provider_gemini` at L7 and denied `play.googleapis.com`. The sandbox's
  `GEMINI_API_KEY` still started with `openshell:resolve:env:`. A
  fixed-string search for the key found it in none of the gateway,
  supervisor or workload pod logs, or in the local outputs. A successful
  model reply still needs billing on the key's project.
- **Web UI with a real key, locally (podman, host network):** `agy --hub`
  ran with a working free-tier key in `GEMINI_API_KEY` and
  `consumerOnboardingComplete` set. The browser page showed "Welcome to
  Antigravity CLI" with only "Continue with Google" and "Sign in with SSO".
  In the served `main.js`, the `geminiApiKeys` feature is disabled except when
  the host is Electron, and the chat needs auth state `signedIn`. So the hub
  can't run on an API key alone in 1.6.4, and the web UI isn't usable with
  provider-style key handling.
- **Workbench on 1.6.4:** `oc apply -k deploy/workbench/` moved the
  workbench from `workbench-1.6.1` to `workbench-1.6.4` (`sha256:3400457d…`)
  and added `consumerOnboardingComplete` to the settings ConfigMap. The home
  PVC and the NetworkPolicies were unchanged. `scripts/verify.sh --mode
  workbench` passed 5/5 and `agy --version` reported 1.6.4. The token mask
  still held: the agy container's service-account directory was empty and a
  tokenless SelfSubjectReview got 403, while `kube-rbac-proxy` kept its
  token. Placeholder key only.
