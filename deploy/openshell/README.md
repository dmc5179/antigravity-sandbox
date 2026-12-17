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

Mode 2 uses the gateway's normal runtime. Mode 4 uses the same gateway but adds
this directory's `values-kata.yaml` to the installer's gateway values files;
install `../kata/` first and confirm the `openshell-kata` RuntimeClass exists.
The gateway Helm release is `openshell` in namespace `openshell-agy`.

Then export `GEMINI_API_KEY` and use `../../deploy.sh --openshell apply` (or add
`--kata` for mode 4). Sandbox names are limited to 19 characters; this repo uses
`agy`. `policy-agy.yaml` is OpenShell's primary per-sandbox egress control. The
optional EgressFirewall is a namespace-wide second layer.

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
path. That rule is model-version-specific, so the checked-in policy uses
`access: read-write` to avoid breaking when `agy` changes its default Gemini
model. See `test-results/REST-SUMMARY.md` and the `rest-*.txt` artifacts for the
measured results.
