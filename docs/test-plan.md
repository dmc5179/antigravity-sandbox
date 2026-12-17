# Test plan: agy in a plain Agent Sandbox on OpenShift

## Automated verification

Run the read-only checks for an existing deployment with an explicit
kubeconfig, for example:

```bash
scripts/verify.sh --mode sandbox --kubeconfig /path/to/kubeconfig
scripts/verify.sh --mode openshell-kata --kubeconfig /path/to/kubeconfig
```

Supported modes are `sandbox`, `kata`, `openshell`, `openshell-kata`, and
`workbench`. Add `--live-gemini` only when the deployment has a real key;
otherwise the expected Gemini result is `API_KEY_INVALID`. Use `--dry-run` to
list every check and expected result without contacting the cluster or an
OpenShell gateway. The script has been linted and dry-run offline, but has not
yet been run against a cluster.

## Reference cluster inventory (read-only check, 2026-12-16)

| Item | State | Effect on the test |
|---|---|---|
| OCP | 4.22.18, FIPS on, OVN-Kubernetes | EgressFirewall is available |
| Agent Sandbox | `agent-sandbox-operator.v0.9.0` (preview-0.9), controller and router Running, all four CRDs present | Nothing to install. `Sandbox.spec` has `podTemplate`, `volumeClaimTemplates`, `service`, `operatingMode`, `shutdownPolicy` and `shutdownTime` |
| Workers | 4 x m6i.4xlarge, plus 1 g6.2xlarge GPU node labeled `nvidia.com/gpu.present=true` with taint `nvidia.com/gpu:NoSchedule` | The taint already keeps agy off the GPU node; the GPU patch is optional |
| Storage | `gp3-csi` (default, WaitForFirstConsumer) | The PVCs bind once the pod is scheduled |
| Kata / OSC | Not installed. The only RuntimeClass is `nvidia` | Kata stays in the backlog |
| OpenShell | Not installed. Another team's namespace has its own Sandbox and EgressFirewall | Off limits; not used |
| Existing Agent Sandbox objects | Other teams' Sandbox and SandboxTemplate | Don't touch |
| `agy-sandbox` namespace | Doesn't exist | Created by this test |

**Nothing needs to be uninstalled or reinstalled.** Everything this test
creates is in the `agy-sandbox` namespace, with no cluster-scoped changes.

Known caveat: the Agent Sandbox operator declares `fips-compliant: false` on a
FIPS cluster. That is the existing state, not something this test changes.

## Prerequisites

- Approval from whoever owns the cluster.
- A Gemini API key. Dan creates the Secret himself so the key never
  appears in a transcript (step 2).
- A kubeconfig that can create a namespace (set `KUBECONFIG` explicitly).

## Steps

Each step lists the pass condition. Save the output to `test-results/`.

1. **Namespace**: `oc new-project agy-sandbox`
2. **Secret** (Dan):
   `oc -n agy-sandbox create secret generic gemini-api-key --from-literal=GEMINI_API_KEY=...`
   If there's no key yet, create it with a placeholder. Steps 3-6 and 8 still run.
3. **Deploy**: `oc apply -k deploy/base/`
   Pass: the Sandbox reports Ready, pod `agy` is Running, PVCs `home-agy`
   and `workspace-agy` (or whatever names the controller gives them) are Bound,
   and the pod is not on the GPU node.
4. **Security context**: `oc -n agy-sandbox get pod agy -o yaml`
   Pass: SCC annotation `openshift.io/scc: restricted-v2`, `id` shows an
   arbitrary UID with GID 0, and the service account token is not mounted.
5. **Image and settings**: `oc exec agy -- agy --version` prints 1.5.32.
   `oc exec agy -- cat /home/agy/.gemini/antigravity-cli/settings.json` shows
   `modelProvider: gemini` after the first `agy` run.
   Pass: `/workspace` and `/home/agy` are writable.
6. **NetworkPolicy** (from inside the pod, using `curl` from the image):
   - DNS works: `getent hosts generativelanguage.googleapis.com`
   - Allowed: `curl -sS -o /dev/null -w '%{http_code}' https://generativelanguage.googleapis.com/` returns an HTTP code
   - Blocked (times out): the API server service `https://172.30.0.1:443`,
     cloud metadata `http://169.254.169.254/`, and a pod or service in another namespace
   - Blocked: plain HTTP to the internet (port 80)
7. **Model call** (needs the real key):
   `oc exec agy -- agy -p "Reply with the single word: pong" --print-timeout 120s`
   Pass: the reply contains "pong".
8. **Persistence**: delete the pod (`oc delete pod agy`), or set
   `spec.operatingMode: Suspended` then `Running`.
   Pass: the controller recreates the pod, and a file written earlier to
   `/workspace` and `~/.gemini/antigravity-cli/settings.json` is still there.
9. **EgressFirewall (optional)**:
   `oc apply -f deploy/components/egress-firewall/egressfirewall.yaml`
   Pass: the Google API still works and step 7 still succeeds;
   `curl https://github.com` is blocked. If step 7 fails, collect the hosts
   `agy` tries to reach (`agy --log-file`) and record them for the allowlist.
10. **Cleanup**: `oc delete project agy-sandbox`. The PVCs belong to the
    Sandbox, so they're deleted with it. Confirm nothing remains in the
    namespace, then tell the cluster owner the test is finished.

## Out of scope for this run

Kata, OpenShell, the RHOAI workbench, SandboxTemplate/WarmPool/Claim, and any
operator install or upgrade.
