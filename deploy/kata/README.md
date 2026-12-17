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
(see [docs/test-results-modes.md](../../docs/test-results-modes.md)). Changing
the label on a live install updates the KataConfig selector, which can trigger
a MachineConfig rollout, so switch it at reinstall time.
