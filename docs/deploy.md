# Deploying agy

Pick a mode, do its one-time prerequisites, then apply, verify, connect and
delete. Pass the kubeconfig explicitly (`--kubeconfig` or `KUBECONFIG`), and
check `oc whoami --show-server` before any change.

| Mode | Command | Key handling | Use for |
|---|---|---|---|
| 2. OpenShell | `./deploy.sh --openshell apply` | Provider: the sandbox holds only a placeholder | **Recommended** |
| 4. OpenShell on Kata | `./deploy.sh --openshell --kata apply` | Provider | **Recommended**, adds a VM boundary |
| 1. Agent Sandbox | `./deploy.sh apply` | Real key in the pod | Development only |
| 3. Agent Sandbox on Kata | `./deploy.sh --kata apply` | Real key in the pod | Development only |
| RHOAI workbench | `oc apply -k deploy/workbench/` | Real key in the pod | Interactive development |

What each mode does and doesn't protect against:
[security-posture.md](security-posture.md).

## Cluster prerequisites (admin, once)

| Needed for | Install | Check |
|---|---|---|
| All modes | Agent Sandbox (`sandboxes.agents.x-k8s.io` CRD) | `oc get crd sandboxes.agents.x-k8s.io` |
| Modes 3 and 4 | Kata from openshell-openshift `kata/aws-nested/` ([deploy/kata/README.md](../deploy/kata/README.md)) | `oc get runtimeclass openshell-kata` |
| Modes 2 and 4 | OpenShell gateway in `openshell-agy` ([deploy/openshell/README.md](../deploy/openshell/README.md)), then the EgressFirewall patch described there | `openshell gateway info` after `openshell gateway login` |
| Workbench | Red Hat OpenShift AI | The dashboard route exists |

## Modes 2 and 4: OpenShell

```bash
# 1. Store the key in the gateway, once (rerun to rotate). Read it from a
#    file so it never appears in shell history or argv.
GEMINI_API_KEY=$(cat ~/path/to/gemini-key) scripts/seed-gemini-provider.sh

# 2. Create the sandbox (add --kata for mode 4).
./deploy.sh --openshell --egress-firewall apply

# 3. Verify.
scripts/verify.sh --mode openshell --kubeconfig "$KUBECONFIG"   # or openshell-kata

# 4. Use agy.
openshell sandbox exec agy -- agy

# 5. Remove.
./deploy.sh --openshell delete
```

- Provider bindings are fixed when a sandbox is created. After seeding or
  rotating the key, delete and recreate the sandbox.
- `--egress-firewall` adds the Gemini host to the gateway namespace's
  EgressFirewall if it's missing. Without it, agy times out with no denial.
- Never pass secrets on an `openshell sandbox exec` command line: the gateway
  logs exec command lines.

## Modes 1 and 3: Agent Sandbox

```bash
# 1. Namespace and key Secret, once.
oc create namespace agy-sandbox
tr -d "\n" < ~/path/to/gemini-key | oc -n agy-sandbox create secret generic gemini-api-key \
  --from-file=GEMINI_API_KEY=/dev/stdin

# 2. Create the sandbox (add --kata for mode 3, --egress-firewall to allow
#    only the Gemini host, --avoid-gpu to stay off GPU nodes).
./deploy.sh apply

# 3. Verify.
scripts/verify.sh --mode sandbox --kubeconfig "$KUBECONFIG"   # or kata

# 4. Use agy.
oc -n agy-sandbox exec -it agy -c agy -- agy

# 5. Remove (the namespace and Secret stay).
./deploy.sh delete
```

The key is visible to agy in these modes. Use a dedicated, quota-limited key.

## RHOAI workbench

```bash
oc create namespace agy-workbench
oc label namespace agy-workbench opendatahub.io/dashboard=true
tr -d "\n" < ~/path/to/gemini-key | oc -n agy-workbench create secret generic gemini-api-key \
  --from-file=GEMINI_API_KEY=/dev/stdin     # optional
oc apply -k deploy/workbench/
scripts/verify.sh --mode workbench --kubeconfig "$KUBECONFIG"
```

Open the `agy` workbench from the OpenShift AI dashboard. Details, the
optional Google-only EgressFirewall, and the token mask:
[deploy/workbench/README.md](../deploy/workbench/README.md).

## Preview without a cluster

```bash
./deploy.sh [--kata] [--openshell] [--egress-firewall] [--avoid-gpu] render
./deploy.sh --openshell --dry-run apply
```

`render` prints the manifests (or, for OpenShell, the commands) without
contacting the cluster.

## Other options

- `--namespace NS` overrides the mode's namespace (`agy-sandbox`, or
  `openshell-agy` for OpenShell).
- `--image IMG` overrides the pinned image digest.
- `--provider-name NAME` uses a provider other than `gemini`.
- `--key-in-sandbox` (OpenShell only) puts the real key in the sandbox
  instead of using the provider. Legacy; avoid.
- The web UI (`agy --hub`) needs a Google or SSO sign-in in agy 1.6.4 and isn't
  supported here; see the README.
