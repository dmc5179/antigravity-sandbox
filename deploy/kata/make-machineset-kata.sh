#!/bin/bash
# Generate a dedicated Kata worker MachineSet from an existing worker
# MachineSet (AWS). Everything is copied exactly (AMI, subnet, security groups,
# IAM profile, tags, user data); only the name, replicas, instance type, taint
# and node labels change.
#
# Usage: deploy/kata/make-machineset-kata.sh [SOURCE_MACHINESET] [INSTANCE_TYPE] > deploy/kata/machineset-kata.yaml
#   SOURCE_MACHINESET defaults to the first MachineSet whose name contains "-worker-".
#   INSTANCE_TYPE defaults to m8i.2xlarge (this instance type supports nested virtualization on AWS).
# Review the output, then: oc apply -f deploy/kata/machineset-kata.yaml
set -euo pipefail

ns=openshift-machine-api
src="${1:-}"
itype="${2:-m8i.2xlarge}"

if [[ -z $src ]]; then
  src=$(oc get machinesets.machine.openshift.io -n "$ns" -o name |
    sed 's#.*/##' | grep -m1 -- '-worker-' || true)
  [[ -n $src ]] || { echo "no worker MachineSet found; pass one as \$1" >&2; exit 1; }
fi
new="${src/-worker-/-kata-}"
[[ $new != "$src" ]] || new="${src}-kata"

oc get machinesets.machine.openshift.io "$src" -n "$ns" -o yaml |
  NEW="$new" ITYPE="$itype" yq '
    del(.status) |
    del(.metadata.uid, .metadata.resourceVersion, .metadata.generation,
        .metadata.creationTimestamp, .metadata.managedFields, .metadata.annotations) |
    .metadata.name = strenv(NEW) |
    .spec.replicas = 1 |
    .spec.selector.matchLabels["machine.openshift.io/cluster-api-machineset"] = strenv(NEW) |
    .spec.template.metadata.labels["machine.openshift.io/cluster-api-machineset"] = strenv(NEW) |
    .spec.template.spec.providerSpec.value.instanceType = strenv(ITYPE) |
    .spec.template.spec.metadata.labels["agy.kata/pool"] = "true" |
    .spec.template.spec.metadata.labels["node-role.kubernetes.io/kata"] = "" |
    .spec.template.spec.taints = [{"key": "kata", "value": "true", "effect": "NoSchedule"}]
  '
