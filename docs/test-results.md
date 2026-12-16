# OpenShift Agent Sandbox test results

Method: measured on an OpenShift 4.22 cluster (FIPS, OVN-Kubernetes, AWS, Agent Sandbox 0.9.0) on 2026-12-16, using a placeholder Gemini API key. All created objects were confined to `agy-sandbox`, and the namespace was deleted after testing.

| Step | Check | Expected | Actual | Result |
|---:|---|---|---|:---:|
| 1 | Create namespace | `agy-sandbox` created | Namespace created | PASS |
| 2 | Create API-key Secret | Placeholder Secret created | `gemini-api-key` created | PASS |
| 3a | Apply deployment | ConfigMap, Sandbox, and NetworkPolicy created | All three resources created | PASS |
| 3b | Pod readiness | `agy` Running and Ready | Ready after 21 seconds total | PASS |
| 3c | Sandbox status | Ready condition true | `Ready=True`, reason `DependenciesReady` | PASS |
| 3d | PVC binding | Home and workspace PVCs Bound | `home-agy` (1 GiB) and `workspace-agy` (10 GiB) Bound | PASS |
| 3e | GPU avoidance | Pod not on GPU node | Node had no `nvidia.com/gpu.present=true` label | PASS |
| 4a | SCC | `restricted-v2` | `openshift.io/scc=restricted-v2` | PASS |
| 4b | Runtime identity | Arbitrary UID, GID 0 | Arbitrary UID from the namespace range, GID 0 | PASS |
| 4c | Service-account token | Not mounted | Service-account path absent | PASS |
| 4d | Container restrictions | No privilege escalation; all capabilities dropped | Both settings present; RuntimeDefault seccomp also present | PASS |
| 5a | CLI version | 1.5.32 | 1.5.32 | PASS |
| 5b | Wrapper/settings seed | `modelProvider` is `gemini` | Settings file contained `"modelProvider": "gemini"` | PASS |
| 5c | Workspace write | Write and remove succeeds | Succeeded | PASS |
| 5d | Home write | Write and remove succeeds | Succeeded | PASS |
| 5e | PVC mounts | Separate mounts at `/workspace` and `/home/agy` | 9.8 GiB and 974 MiB filesystems shown | PASS |
| 6a | Google DNS | Resolves | Resolved successfully | PASS |
| 6b | Google HTTPS | Returns an HTTP code | HTTP 404 | PASS |
| 6c | API service | Blocked | Timed out, curl exit 28 | PASS |
| 6d | Cloud metadata | Blocked | Connection refused, curl exit 7 | PASS |
| 6e | Cross-namespace service | Blocked | Timed out, curl exit 28 | PASS |
| 6f | Public HTTP/80 | Blocked | Timed out, curl exit 28 | PASS |
| 6g | GitHub HTTPS before EgressFirewall | Allowed by NetworkPolicy | HTTP 200 | PASS |
| 7a | Placeholder-key model call | Google API authentication error, not connectivity error | HTTP 400 `API_KEY_INVALID`, CLI exit 3 | PASS |
| 7b | Contacted-host extraction | Hostnames recorded | `generativelanguage.googleapis.com`, plus `googleapis.com` and `type.googleapis.com` strings from the error payload | PASS |
| 8a | Pod recreation | Controller recreates `agy` Ready within 5 minutes | New pod UID became Ready without fallback patch | PASS |
| 8b | Workspace persistence | Marker survives pod deletion | `/workspace/persist.txt` contained `persist` | PASS |
| 8c | Home persistence | Settings survive pod deletion | Settings file still contained `modelProvider: gemini` | PASS |
| 9a | EgressFirewall status | Rules applied | `EgressFirewall Rules applied` reported | PASS |
| 9b | Google after EgressFirewall | Still allowed | HTTP 404 | PASS |
| 9c | GitHub after EgressFirewall | Blocked | Timed out, curl exit 28 | PASS |
| 9d | Model call after EgressFirewall | Authentication error, not connection error | HTTP 400 `API_KEY_INVALID`, CLI exit 3 | PASS |
| 10a | Namespace cleanup | Namespace absent | `NotFound` after deletion | PASS |
| 10b | PV cleanup | No PV references `agy-sandbox` | Both PV references disappeared within the retry window | PASS |

## Findings

- The controller chose PVC names `home-agy` and `workspace-agy`.
- The 522,466,882-byte image pull took 9.883 seconds. End-to-end deployment to Ready took 21 seconds.
- The confirmed API endpoint was `generativelanguage.googleapis.com`. The broader `googleapis.com` and `type.googleapis.com` names appeared as fields in Google's error payload and are not evidence of separate connections.
- Metadata access failed immediately with `Connection refused` rather than timing out. It still met the security expectation: no HTTP response or metadata was obtained.
- The CLI logged `Terminal sandbox unavailable` with `EPERM` when attempting to create its own user namespace. The API request still completed. The outer OpenShift controls remained active (`restricted-v2`, dropped capabilities, no token, NetworkPolicy/EgressFirewall); relaxing those controls solely to remove this warning is not recommended.
- No change is required for the tested functionality. If Google-only egress is the production goal, enable the currently optional EgressFirewall resource: the base NetworkPolicy deliberately permits all public IPv4 HTTPS destinations ([deploy/networkpolicy.yaml](../deploy/networkpolicy.yaml#L30-L40)), while the tested EgressFirewall narrows that to the Google API names and denies other IPv4 egress ([deploy/egressfirewall.yaml](../deploy/egressfirewall.yaml#L16-L28)). The Google call succeeded with this stricter policy.
- The arbitrary-UID design worked as intended with the pod's security settings and PVC mounts ([deploy/sandbox.yaml](../deploy/sandbox.yaml#L35-L68)); the image's group-0 writable directory setup also matched the observed UID/GID behavior ([Containerfile](../Containerfile#L50-L61)).
