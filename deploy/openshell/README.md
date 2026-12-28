# OpenShell gateway for agy

Install the gateway from the separately maintained `openshell-openshift`
repository. Copy `cluster.env.example` there as `cluster.env`, replace its
placeholders, and have an administrator create the `openshell-agy` Keycloak
realm before gateway installation. Run its numbered workflow in order:

```text
scripts/00-check-prereqs.sh
scripts/20-render-config.sh
scripts/30-install.sh
scripts/35-cli-login.sh
scripts/50-validate.sh
```

Mode 2 uses the gateway's normal runtime. Mode 4 uses the same gateway but adds the Kata overlay from openshell-openshift
(`config/values/kata.yaml`) to the installer's gateway values files; install
Kata first (see `../kata/README.md`) and confirm the `openshell-kata` RuntimeClass exists.
The gateway Helm release is `openshell` in namespace `openshell-agy`.

Sandbox names are limited to 19 characters; this repo uses `agy`.
`policy-agy.yaml` is OpenShell's primary per-sandbox egress control. The
optional EgressFirewall is a namespace-wide second layer.

The image installs the agent at `/usr/local/lib/agy/antigravity`, inside the
policy's default read-only `/usr` tree, and the policy requires complete
Landlock enforcement (`hard_requirement`). Tested 2026-12-17 on OpenShell 0.1.7:
both runc and Kata accepted the policy, and a write under `/usr` was denied.

## Gemini key as a provider

**Status:** tested 2026-12-17 on OpenShell 0.1.7 with a placeholder key, on runc
and Kata.
- The profile passed `provider profile lint` unchanged.
- The sandbox saw only an `openshell:resolve:env:` placeholder.
- `agy` sends the key only in `x-goog-api-key`
  ([agy-network-behaviour.md](../../docs/agy-network-behaviour.md)).
- The supervisor allowed its POST under the provider's own policy
  (`_provider_gemini`), and `curl` was denied.
- The swap was proven with an echo test: a test provider with the same header
  style stored a fake marker, and an echo server in the cluster received the
  marker while the sandbox held only the placeholder.
- 2026-12-28, agy 1.6.4 on Kata: a real free-tier key in the provider got
  HTTP 429 (quota) from Google rather than 400 (invalid key), with only the
  placeholder in the sandbox. A successful reply needs a billed key and
  hasn't been run.

Seed the gateway once, or rerun the script to rotate the key. The script reads
the key from its environment, passes only the environment-variable name to the
OpenShell CLI, and never writes or prints the value:

```bash
export GEMINI_API_KEY='<gemini-api-key>'
scripts/seed-gemini-provider.sh
unset GEMINI_API_KEY
./deploy.sh --openshell apply
```

The default provider name is `gemini`. Set `OPENSHELL_PROVIDER` for both
commands, or pass `--provider-name NAME` to each command, to use another name.
The profile is imported or updated in place and pins the credential to
`generativelanguage.googleapis.com:443` for `/usr/local/lib/agy/antigravity`. Provider
bindings are fixed when a sandbox is created; delete and recreate an existing
`agy` sandbox after seeding or rotating the provider.

Once a cluster is available, verify all three behaviors:

```bash
# The sandbox must contain a revisioned placeholder, not the real key.
openshell sandbox exec agy -- sh -c 'echo "$GEMINI_API_KEY"'
# Expected prefix: openshell:resolve:env:

# Run a normal agy prompt and confirm that it still reaches Gemini.
openshell sandbox exec agy -- agy

# A different binary must not be able to use the placeholder.
openshell sandbox exec agy -- sh -c \
  'curl -sS https://generativelanguage.googleapis.com/v1beta/models \
  -H "x-goog-api-key: $GEMINI_API_KEY"'
# Expected: OpenShell denies curl (or Gemini rejects the unresolved placeholder).
```

For temporary compatibility, `--key-in-sandbox` restores the previous
`--env GEMINI_API_KEY=...` behavior and prints a warning. That mode requires
`GEMINI_API_KEY` in the deployment shell and exposes the real key to the agent.

For teardown, delete the `agy` sandbox first, then run
`scripts/90-teardown.sh` in the OpenShell repository. Remove the Keycloak realm
separately if it is dedicated to this gateway. For mode 4, remove Kata only
after all Kata-backed sandboxes are gone, following `../kata/README.md`.

## Required: let Gemini through the gateway namespace's EgressFirewall

The OpenShell installer (`30-install.sh`) creates an EgressFirewall in the
gateway namespace. It allows the control plane, MaaS and Keycloak, then has
`Deny 0.0.0.0/0`. The sandbox policy (`policy-agy.yaml`) can allow `agy` to reach
Gemini, but OVN-Kubernetes still drops the packets afterwards. The only symptom
is `agy` timing out, with no denial in the supervisor log.

After every `30-install.sh` run, add the Gemini host. The rule goes at the top,
so it comes before the Deny. (`agy` also tries `play.googleapis.com`, probably for telemetry, but it works without it, so leave it blocked.)

```bash
oc -n openshell-agy patch egressfirewall default --type json \
  --patch-file deploy/openshell/egressfirewall-allow-gemini.json
```

Tested 2026-12-16 with chart 0.1.7: once the rules were in place, `agy` got
`API_KEY_INVALID` back from Gemini in under a second, and the supervisor still
denied `curl` to the same host.

### Known limitation: `dnsName` rules can go stale

Google serves `generativelanguage.googleapis.com` from many rotating IPs with
short DNS TTLs. Without the DNSNameResolver feature, OVN-Kubernetes resolves
`dnsName` rules on its own schedule, so the IP a pod resolves can be missing
from the firewall's allowed set. When that happens, `agy` (and `curl`, even from
the gateway pod) times out on connect, and the supervisor logs no denial. In
testing it worked once, then failed later with the same rule. Allowing
`172.217.0.0/16:443` made the connection succeed right away, which confirmed
the cause.

To check: `oc -n openshell-agy exec openshell-0 -- curl -sS -m 10 -o /dev/null https://generativelanguage.googleapis.com/`.
Exit code 28 (timeout) means the rule is stale. Exit code 60 (CA error) means
the connection got through. Workarounds, if it keeps failing: add Google's
published API ranges as `cidrSelector` rules, or remove the namespace
EgressFirewall and rely on the OpenShell per-binary policy alone.

## Protocol `rest`

Measured 2026-12-16 with OpenShell 0.1.7: `agy` reached Gemini through the
TLS-terminating `rest` protocol twice in a row and received the expected
`API_KEY_INVALID` response for the placeholder key. The sandbox had the
OpenShell supervisor CA in `SSL_CERT_FILE` and the other common CA variables.
The supervisor logged the request as an L7-allowed `POST` to
`/v1beta/models/gemini-3.1-pro-preview:streamGenerateContent`; no HTTP/2 or
certificate workaround was needed.

A recreated sandbox also worked with a rule allowing only `POST` on that exact
path.

### POST-only, any model (current default)

Since 2026-12-17 the provider profile allows only
`POST /v1beta/models/*:streamGenerateContent`, with a wildcard for the model,
and `policy-agy.yaml` no longer has its own Gemini rule. OpenShell network rules
are a union, so the restriction only holds when the provider's rule
(`_provider_gemini`) is the only rule for the host. Tested on OpenShell 0.1.7:
- agy's model call was allowed (`API_KEY_INVALID` with a placeholder key).
- `GET /v1beta/models` got an L7 403 (`HTTP:GET … DENIED … engine:l7`).
- `POST …:generateContent` got an L7 403.

This was tested with headless `agy -p` only. If an interactive feature needs
another endpoint (for example `countTokens`), it will be denied; add a rule to
the profile's `rules` list. `--key-in-sandbox` mode attaches no provider, so it
uses `policy-agy-key-in-sandbox.yaml`, which keeps the broader `read-write`
rule.
