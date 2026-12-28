#!/usr/bin/env bash
set -euo pipefail

# pinned: agy 1.6.4 (scripts/pin-images.sh)
readonly DEFAULT_IMAGE="quay.io/danclark/agy-sandbox@sha256:835597f40b436f3997803f6f588ca509fc6f574236a17c0b5c3067d3e96f21dd"
readonly OPEN_SHELL_NAMESPACE="openshell-agy"
readonly OPEN_SHELL_RELEASE="openshell"

usage() {
  cat <<'EOF'
Usage: ./deploy.sh [--kata] [--openshell] [--egress-firewall] [--avoid-gpu]
                   [--provider-name NAME] [--key-in-sandbox]
                   [--namespace NS] [--image IMG] [--dry-run]
                   {apply|delete|render}
EOF
}

kata=false
open_shell=false
egress_firewall=false
avoid_gpu=false
dry_run=false
key_in_sandbox=false
namespace=""
image="$DEFAULT_IMAGE"
provider_name="${OPENSHELL_PROVIDER:-gemini}"

while (($# > 0)); do
  case "$1" in
    --kata) kata=true ;;
    --openshell) open_shell=true ;;
    --egress-firewall) egress_firewall=true ;;
    --avoid-gpu) avoid_gpu=true ;;
    --dry-run) dry_run=true ;;
    --key-in-sandbox) key_in_sandbox=true ;;
    --provider-name)
      (($# >= 2)) || { usage >&2; exit 2; }
      provider_name=$2
      shift
      ;;
    --namespace)
      (($# >= 2)) || { usage >&2; exit 2; }
      namespace=$2
      shift
      ;;
    --image)
      (($# >= 2)) || { usage >&2; exit 2; }
      image=$2
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    apply|delete|render)
      [[ -z ${action:-} ]] || { usage >&2; exit 2; }
      action=$1
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

[[ -n ${action:-} ]] || { usage >&2; exit 2; }
if [[ -z $namespace ]]; then
  if $open_shell; then
    namespace=$OPEN_SHELL_NAMESPACE
  else
    namespace=agy-sandbox
  fi
fi
[[ $namespace =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || {
  printf 'Invalid namespace: %s\n' "$namespace" >&2
  exit 2
}
[[ $provider_name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || {
  printf 'Invalid OpenShell provider name: %s\n' "$provider_name" >&2
  exit 2
}
[[ $image =~ ^[A-Za-z0-9._/@:+-]+$ ]] || {
  printf 'Image contains unsupported characters: %s\n' "$image" >&2
  exit 2
}
if [[ $image != *@sha256:* && ${image##*/} != *:* ]]; then
  printf 'Image must include a tag or sha256 digest: %s\n' "$image" >&2
  exit 2
fi

print_command() {
  printf '%q ' "$@"
  printf '\n'
}

check_runtime_class() {
  if ! oc get runtimeclass openshell-kata >/dev/null 2>&1; then
    printf 'RuntimeClass openshell-kata is missing; see deploy/kata/README.md.\n' >&2
    exit 1
  fi
}

check_gateway_kata() {
  local values
  if ! values=$(helm get values -n "$namespace" "$OPEN_SHELL_RELEASE" -o json 2>/dev/null) ||
    ! jq -e '.server.defaultRuntimeClassName == "openshell-kata"' <<<"$values" >/dev/null; then
    printf 'OpenShell must be installed with the Kata gateway overlay (config/values/kata.yaml in openshell-openshift); see deploy/openshell/README.md.\n' >&2
    exit 1
  fi
}

ensure_gateway_egress() {
  # The installer's EgressFirewall ends with Deny 0.0.0.0/0. Without the Google
  # rules, agy times out with no supervisor denial. Patch, never replace or
  # delete: the same object also allows Keycloak, MaaS and the control plane.
  if oc -n "$namespace" get egressfirewall default -o json 2>/dev/null |
    jq -e '.spec.egress[] | select(.to.dnsName == "generativelanguage.googleapis.com")' >/dev/null; then
    return
  fi
  if $egress_firewall; then
    oc -n "$namespace" patch egressfirewall default --type json \
      --patch-file deploy/openshell/egressfirewall-allow-gemini.json
  else
    printf 'WARNING: EgressFirewall default in %s does not allow generativelanguage.googleapis.com;\n' "$namespace" >&2
    printf '         agy will time out. Rerun with --egress-firewall or see deploy/openshell/README.md.\n' >&2
  fi
}

run_openshell() {
  local policy=deploy/openshell/policy-agy.yaml
  $key_in_sandbox && policy=deploy/openshell/policy-agy-key-in-sandbox.yaml
  # HOME must expand in the sandbox, not in this deployment shell.
  # shellcheck disable=SC2016
  local sandbox_command='mkdir -p "$HOME/.gemini/antigravity-cli" && printf '\''%s\n'\'' '\''{"modelProvider":"gemini","consumerOnboardingComplete":true}'\'' > "$HOME/.gemini/antigravity-cli/settings.json" && exec sleep infinity'

  if $key_in_sandbox; then
    printf 'WARNING: --key-in-sandbox exposes the real Gemini API key inside the sandbox; use only for legacy compatibility.\n' >&2
  fi

  if $dry_run || [[ $action == render ]]; then
    if $kata; then
      print_command oc get runtimeclass openshell-kata
      print_command helm get values -n "$namespace" "$OPEN_SHELL_RELEASE" -o json
    fi
    case "$action" in
      apply|render)
        if $key_in_sandbox; then
          print_command openshell sandbox create --name agy --from "$image" \
            --policy "$policy" --env 'GEMINI_API_KEY=<redacted>' \
            --detach -- bash -c "$sandbox_command"
        else
          print_command openshell sandbox create --name agy --from "$image" \
            --policy "$policy" --provider "$provider_name" \
            --detach -- bash -c "$sandbox_command"
        fi
        if $egress_firewall; then
          print_command oc -n "$namespace" patch egressfirewall default --type json \
            --patch-file deploy/openshell/egressfirewall-allow-gemini.json
        fi
        ;;
      delete)
        print_command openshell sandbox delete agy
        ;;
    esac
    return
  fi

  command -v openshell >/dev/null 2>&1 || {
    printf 'The openshell CLI is required; see deploy/openshell/README.md.\n' >&2
    exit 1
  }
  if $kata; then
    check_runtime_class
    check_gateway_kata
  fi
  case "$action" in
    apply)
      if $key_in_sandbox; then
        [[ -n ${GEMINI_API_KEY:-} ]] || {
          printf 'GEMINI_API_KEY must be set with --key-in-sandbox.\n' >&2
          exit 1
        }
      elif ! openshell provider get "$provider_name" >/dev/null 2>&1; then
        printf 'OpenShell provider %s was not found.\n' "$provider_name" >&2
        printf 'Run GEMINI_API_KEY=<key> scripts/seed-gemini-provider.sh --provider-name %q first.\n' \
          "$provider_name" >&2
        exit 1
      fi
      ensure_gateway_egress
      if $key_in_sandbox; then
        openshell sandbox create --name agy --from "$image" --policy "$policy" \
          --env "GEMINI_API_KEY=$GEMINI_API_KEY" --detach -- bash -c "$sandbox_command"
      else
        openshell sandbox create --name agy --from "$image" --policy "$policy" \
          --provider "$provider_name" --detach -- bash -c "$sandbox_command"
      fi
      ;;
    delete)
      # Leave the gateway's EgressFirewall alone; other sandboxes share it.
      openshell sandbox delete agy
      ;;
  esac
}

write_overlay() {
  local overlay=deploy/.overlay/kustomization.yaml
  local image_name image_value image_field
  if [[ $image == *@sha256:* ]]; then
    image_name=${image%@*}
    image_value=${image#*@}
    image_field=digest
  else
    image_name=${image%:*}
    image_value=${image##*:}
    image_field=newTag
  fi
  mkdir -p deploy/.overlay
  {
    printf '%s\n' '---' 'apiVersion: kustomize.config.k8s.io/v1beta1' \
      'kind: Kustomization' "namespace: $namespace" 'resources:' '  - ../base'
    if $kata || $egress_firewall || $avoid_gpu; then
      printf '%s\n' 'components:'
      $kata && printf '%s\n' '  - ../components/kata'
      $egress_firewall && printf '%s\n' '  - ../components/egress-firewall'
      $avoid_gpu && printf '%s\n' '  - ../components/avoid-gpu'
    fi
    printf '%s\n' 'images:' "  - name: \"${DEFAULT_IMAGE%%[@:]*}\"" \
      "    newName: \"$image_name\"" "    $image_field: \"$image_value\""
  } >"$overlay"
}

render_overlay() {
  if command -v oc >/dev/null 2>&1; then
    oc kustomize deploy/.overlay
  elif command -v kustomize >/dev/null 2>&1; then
    kustomize build deploy/.overlay
  elif command -v kubectl >/dev/null 2>&1; then
    kubectl kustomize deploy/.overlay
  else
    printf 'Rendering requires oc, kustomize, or kubectl.\n' >&2
    exit 1
  fi
}

run_direct() {
  write_overlay
  if $kata && [[ $action != render ]]; then
    if $dry_run; then
      print_command oc get runtimeclass openshell-kata
    else
      check_runtime_class
    fi
  fi
  if $dry_run; then
    case "$action" in
      render) print_command oc kustomize deploy/.overlay ;;
      apply) print_command oc apply -k deploy/.overlay ;;
      delete) print_command oc delete -k deploy/.overlay --ignore-not-found ;;
    esac
    return
  fi
  case "$action" in
    render) render_overlay ;;
    apply) oc apply -k deploy/.overlay ;;
    delete) oc delete -k deploy/.overlay --ignore-not-found ;;
  esac
}

if $open_shell; then
  run_openshell
else
  run_direct
fi
