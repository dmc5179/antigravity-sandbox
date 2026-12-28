# Kata (OpenShift sandboxed containers)

The Kata install moved to the platform repo,
[dmc5179/openshell-openshift](https://github.com/dmc5179/openshell-openshift),
so it can be shared with other workloads:

- Kata install files (AWS nested virtualization):
  [`kata/aws-nested/`](https://github.com/dmc5179/openshell-openshift/tree/main/kata/aws-nested).
  These are the OSC 1.14.0 Subscription with the 1Gi controller limit, the
  KataConfig, the `openshell-kata` RuntimeClass and the MachineSet generator,
  together with the install and teardown order.
- OpenShell gateway overlay for modes 3 and 4:
  [`config/values/kata.yaml`](https://github.com/dmc5179/openshell-openshift/blob/main/config/values/kata.yaml)
  (`server.defaultRuntimeClassName: openshell-kata`).

This repo depends only on the RuntimeClass name `openshell-kata`:
`deploy/components/kata/` sets `runtimeClassName: openshell-kata`, and the
RuntimeClass places the pod on the Kata node through its own `nodeSelector` and
toleration.

The platform repo's node pool label is `openshell.example/kata=true`. Clusters
installed from this repo before the move used `agy.kata/pool=true`
(see [docs/test-results-modes.md](../../docs/test-results-modes.md)). Moving
the KataConfig selector on a live install can trigger a MachineConfig rollout
and reboot the node, so do that at reinstall time.

A live install can move part of the way without a reboot (done on the test
cluster 2026-12-28; the MCP stayed on the same rendered config):

1. Add `openshell.example/kata=true` to the Kata node and to the Kata
   MachineSet's `spec.template.spec.metadata.labels` (merge patch, replicas
   unchanged).
2. Merge-patch RuntimeClass `openshell-kata` so `scheduling.nodeSelector` is
   `openshell.example/kata: "true"` (the handler is immutable; scheduling
   isn't).
3. Keep `agy.kata/pool=true` on the node and MachineSet while the KataConfig
   still selects on it.

Mode 3 and OpenShell-on-Kata sandboxes then ran on the Kata node with
`runtimeClassName: openshell-kata`.
