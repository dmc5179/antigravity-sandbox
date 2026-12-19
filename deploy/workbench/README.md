# Antigravity RHOAI workbench

Create the namespace and make it visible in the OpenShift AI dashboard:

```bash
oc create namespace agy-workbench
oc label namespace agy-workbench opendatahub.io/dashboard=true
```

Create the optional Gemini API key Secret (omit this step to start without a
key):

```bash
oc -n agy-workbench create secret generic gemini-api-key \
  --from-literal=GEMINI_API_KEY="$GEMINI_API_KEY"
```

Deploy the PVC, generated settings ConfigMap, NetworkPolicy, and Notebook:

```bash
oc apply -k deploy/workbench/
```

Open the OpenShift AI dashboard route and select the `agy` workbench, or append
the workbench path to the dashboard host:

```bash
DASHBOARD_HOST=$(oc -n redhat-ods-applications get route rhods-dashboard \
  -o jsonpath='{.spec.host}')
echo "https://${DASHBOARD_HOST}/notebook/agy-workbench/agy"
```

## Kubernetes API token

By default Kubernetes mounts the `agy` service account's API token into every
container in the pod, so agy could call the cluster API as that account.
`notebook.yaml` mounts an empty read-only volume (`agy-no-api-token`) over
`/var/run/secrets/kubernetes.io/serviceaccount` in the agy container only.
Kubernetes skips its token mount for that container and still gives the token
to the injected `kube-rbac-proxy`, which needs it to check logins. Don't set
`automountServiceAccountToken: false` instead: that also removes the proxy's
token and breaks workbench access.

Tested on RHOAI 3.5 (2026-12-18). Recheck it after RHOAI or OpenShift
upgrades, because it relies on Kubernetes' per-container mount rule rather
than an RHOAI setting:

```bash
oc -n agy-workbench exec agy-0 -c agy -- \
  sh -c 'test ! -e /var/run/secrets/kubernetes.io/serviceaccount/token && echo no-token'
```

## Network access

The default NetworkPolicy allows ingress only from the OpenShift router
namespace. It does not allow same-namespace pods because this deployment's
Service and Route send dashboard traffic through the router to the injected
`kube-rbac-proxy`; no peer workload is expected to connect directly. The rule
allows all pod ports from those trusted router pods so it does not depend on
the injected proxy's port number.

Egress is limited to:

- OpenShift DNS on UDP and TCP 5353;
- TCP 6443 to any IPv4 address for the injected `kube-rbac-proxy` to make
  SubjectAccessReview and TokenReview calls; and
- TCP 443 to public IPv4 addresses, excluding RFC 1918, link-local/cloud
  metadata, and carrier-grade NAT ranges.

The Kubernetes service normally forwards its port 443 to API server endpoints
on port 6443. Because those node or master addresses are cluster-specific, the
TCP 6443 rule uses `0.0.0.0/0`. After deployment, inspect the `default/kubernetes`
EndpointSlice addresses and replace that CIDR with exact API endpoint CIDRs
when they are stable. A public API endpoint on port 443 is already covered by
the public-HTTPS rule. These assumptions, the `notebook-name: agy` pod label,
router ingress, DNS, public HTTPS, API access, and blocking of private and
link-local addresses were tested on RHOAI 3.5 with OVN-Kubernetes on
2026-12-17.

### agy telemetry

agy 1.6.0 posts usage logs to `play.googleapis.com/log`, and no agy setting
stops it (turning telemetry off in `/config` doesn't). With only the
NetworkPolicy, the workbench sends those logs, because it allows public
HTTPS. The EgressFirewall layer below should stop them, since it allows only
the Gemini host's addresses. Google hosts can share front-end IP addresses,
though, so that isn't guaranteed, and it hasn't been tested.

### Optional Google-only layer

The component under `components/egress-firewall` adds the namespace's single
OVN-Kubernetes `EgressFirewall`. It allows the RFC 1918 ranges commonly used by
API endpoints, allows `generativelanguage.googleapis.com`, and then denies all
other IPv4 destinations. The NetworkPolicy remains in force, so its API, DNS,
and port restrictions still apply to the broad private CIDR allows.

Render and review it before applying:

```bash
oc kustomize deploy/workbench/components/egress-firewall/
oc apply -k deploy/workbench/components/egress-firewall/
```

Before enabling it, add an `Allow` before the final `Deny` for any API endpoint
outside RFC 1918. Add other required hosts, such as package indexes, Git hosts,
or editor extension registries, as `dnsName` allows before the deny. This layer
applies to every pod in `agy-workbench`, and only one `EgressFirewall` named
`default` can exist in the namespace.

OVN resolves `dnsName` rules on its own schedule. If a service rotates its IPs,
the stored addresses can become stale and valid connections can time out. See
the [known limitation](../openshell/README.md#known-limitation-dnsname-rules-can-go-stale)
for operational details. The optional layer has not yet been tested on a
cluster.
