# Dedicated Kata node infrastructure

These cluster-scoped resources are installed once by a cluster administrator.
`deploy.sh` never applies them. The MachineSet is cluster-specific, and Kata on
AWS nested virtualization is Technology Preview; review every placeholder and
the applicable support statement before use.

## Install

1. Generate the MachineSet from an existing worker MachineSet, review it, then
   apply it and wait for exactly one node labeled `agy.kata/pool=true`:
   `deploy/kata/make-machineset-kata.sh > deploy/kata/machineset-kata.yaml`.
   The generated file contains cluster-specific IDs and is gitignored.
2. An administrator must stop the EC2 instance, enable nested virtualization
   on that instance, and start it again. A MachineSet cannot configure this.
3. Apply `osc-namespace-operatorgroup-subscription.yaml`. Inspect the generated
   InstallPlan and approve it only if its CSV list contains only
   `sandboxed-containers-operator.v1.14.0`; never bulk-approve pending plans.
4. Confirm the CPU is eligible, then label the one Kata node:
   `oc label node <kata-node> feature.node.kubernetes.io/runtime.kata=true`.
5. Verify `oc get nodes -l agy.kata/pool=true` returns exactly one node.
6. Apply `kataconfig.yaml`, wait for its rollout and the `kata-oc` pool to
   become Updated, then apply `runtimeclass-openshell-kata.yaml`.

The eligibility label used by OpenShift sandboxed containers is
`feature.node.kubernetes.io/runtime.kata=true`; if the command in step 4 uses a
different key on your release, follow the operator documentation and verify the
result before creating the KataConfig.

## Teardown

Order matters:

1. Delete all workloads that use `openshell-kata`.
2. Patch `example-kataconfig` to set `spec.checkNodeEligibility: false`.
3. Delete the KataConfig while the selected node still exists, and wait for its
   finalizer and runtime payload cleanup to finish.
4. Scale `machineset-kata.yaml`'s MachineSet to zero, then delete it.
5. Confirm the `kata-oc` MachineConfigPool has zero machines. Only then delete
   leftover `97-kata-oc-generated-kubelet` and
   `98-kata-oc-generated-kubelet` MachineConfigs. Never delete any
   MachineConfigPool while it still has nodes.
6. Delete `openshell-kata`, then the Subscription, CSV, OperatorGroup, and
   operator namespace.
7. Delete the operator CRDs last, after confirming they contain no resources.
