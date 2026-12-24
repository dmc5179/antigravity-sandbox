#!/usr/bin/env bash
# Read-only verification for the five deployment modes. Dry-run is offline.
set -uo pipefail

# The pinned agy version. scripts/bump-agy.sh rewrites this line.
readonly AGY_VERSION="1.6.4"

usage() {
  cat <<'EOF'
Usage: scripts/verify.sh --mode {sandbox|kata|openshell|openshell-kata|workbench}
                         [--namespace NS] [--kubeconfig PATH] [--dry-run]
                         [--live-gemini]

Checks an existing deployment without changing cluster objects. An explicit
--kubeconfig or KUBECONFIG value is required. OpenShell commands use the
configured gateway; set OPENSHELL_GATEWAY to override it.
EOF
}

MODE=""
NAMESPACE=""
KUBECONFIG_PATH="${KUBECONFIG:-}"
DRY_RUN=false
LIVE_GEMINI=false
FAILURES=0
ACTUAL=""

while (($# > 0)); do
  case "$1" in
    --mode)
      (($# >= 2)) || { printf '%s\n' '--mode requires a value' >&2; exit 2; }
      MODE=$2
      shift
      ;;
    --namespace)
      (($# >= 2)) || { printf '%s\n' '--namespace requires a value' >&2; exit 2; }
      NAMESPACE=$2
      shift
      ;;
    --kubeconfig)
      (($# >= 2)) || { printf '%s\n' '--kubeconfig requires a value' >&2; exit 2; }
      KUBECONFIG_PATH=$2
      shift
      ;;
    --dry-run) DRY_RUN=true ;;
    --live-gemini) LIVE_GEMINI=true ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

case "$MODE" in
  sandbox|kata|openshell|openshell-kata|workbench) ;;
  "") printf '%s\n' 'A deployment mode is required; use --mode.' >&2; usage >&2; exit 2 ;;
  *) printf 'Unsupported mode: %s\n' "$MODE" >&2; usage >&2; exit 2 ;;
esac

if [[ -z $NAMESPACE ]]; then
  case "$MODE" in
    openshell|openshell-kata) NAMESPACE=openshell-agy ;;
    workbench) NAMESPACE=agy-workbench ;;
    *) NAMESPACE=agy-sandbox ;;
  esac
fi

[[ $NAMESPACE =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]] || {
  printf 'Invalid namespace: %s\n' "$NAMESPACE" >&2
  exit 2
}
[[ -n $KUBECONFIG_PATH ]] || {
  printf '%s\n' 'Refusing to run: set KUBECONFIG or pass --kubeconfig PATH explicitly.' >&2
  exit 2
}

pass() { printf 'PASS %s %s (actual: %s)\n' "$1" "$2" "${ACTUAL:-matched}"; }
fail() {
  printf 'FAIL %s %s (expected: %s; actual: %s)\n' "$1" "$2" "$3" "$4"
  FAILURES=$((FAILURES + 1))
}
skip() { printf 'SKIP %s %s (expected: %s; command: %s)\n' "$1" "$2" "$3" "$4"; }

check_case() {
  local id=$1 description=$2 expected=$3 command_text=$4 function_name=$5
  if $DRY_RUN; then
    skip "$id" "$description" "$expected" "$command_text"
  elif "$function_name"; then
    pass "$id" "$description"
  else
    fail "$id" "$description" "$expected" "${ACTUAL:-no result}"
  fi
}

oc_k() { oc --kubeconfig "$KUBECONFIG_PATH" "$@"; }
openshell_g() { openshell -g "${OPENSHELL_GATEWAY:-openshell-agy}" "$@"; }
in_direct() { oc_k -n "$NAMESPACE" exec agy -c agy -- "$@"; }
in_openshell() { openshell_g --color never sandbox exec agy --no-tty --no-login-shell -- "$@"; }

check_server() {
  local output
  if output=$(oc_k whoami --show-server 2>/dev/null) && [[ -n $output ]]; then
    ACTUAL=$output
    return 0
  fi
  ACTUAL="oc whoami --show-server failed"
  return 1
}

check_sandbox_ready() {
  local output
  output=$(oc_k -n "$NAMESPACE" get sandbox agy \
    -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) || output=""
  ACTUAL="Ready=${output:-missing}"
  [[ $output == True ]]
}

check_direct_pod_ready() {
  local phase ready
  phase=$(oc_k -n "$NAMESPACE" get pod agy -o jsonpath='{.status.phase}' 2>/dev/null) || phase=""
  ready=$(oc_k -n "$NAMESPACE" get pod agy \
    -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) || ready=""
  ACTUAL="phase=${phase:-missing}, Ready=${ready:-missing}"
  [[ $phase == Running && $ready == True ]]
}

check_identity() {
  local uid gid
  uid=$(in_direct id -u 2>/dev/null) || uid=""
  gid=$(in_direct id -g 2>/dev/null) || gid=""
  ACTUAL="uid=${uid:-missing}, gid=${gid:-missing}"
  [[ $uid =~ ^[0-9]+$ && $uid -gt 0 && $gid == 0 ]]
}

check_no_token() {
  local automount rc
  automount=$(oc_k -n "$NAMESPACE" get pod agy \
    -o jsonpath='{.spec.automountServiceAccountToken}' 2>/dev/null) || automount=""
  in_direct sh -c 'test ! -e /var/run/secrets/kubernetes.io/serviceaccount/token' \
    >/dev/null 2>&1
  rc=$?
  ACTUAL="automount=${automount:-unset}, token-test-rc=$rc"
  [[ $automount == false && $rc -eq 0 ]]
}

check_network_policy() {
  if oc_k -n "$NAMESPACE" get networkpolicy agy-sandbox-egress >/dev/null 2>&1; then
    ACTUAL=present
    return 0
  fi
  ACTUAL=missing
  return 1
}

check_internal_block() {
  local rc
  in_direct curl -ksS --connect-timeout 3 --max-time 5 -o /dev/null \
    https://kubernetes.default.svc:443 >/dev/null 2>&1
  rc=$?
  ACTUAL="curl rc=$rc"
  [[ $rc -eq 7 || $rc -eq 28 ]]
}

check_public_egress() {
  local firewall=false firewall_name firewall_rc rc code
  firewall_name=$(oc_k -n "$NAMESPACE" get egressfirewall default \
    --ignore-not-found -o name 2>/dev/null)
  firewall_rc=$?
  if ((firewall_rc != 0)); then
    ACTUAL="could not determine EgressFirewall state (rc=$firewall_rc)"
    return 1
  fi
  if [[ -n $firewall_name ]]; then
    firewall=true
  fi
  code=$(in_direct curl -ksS --connect-timeout 3 --max-time 8 -o /dev/null \
    -w '%{http_code}' https://github.com/ 2>/dev/null)
  rc=$?
  if $firewall; then
    ACTUAL="EgressFirewall present, curl rc=$rc, HTTP ${code:-000}"
    [[ $rc -eq 7 || $rc -eq 28 ]]
  else
    ACTUAL="EgressFirewall absent, curl rc=$rc, HTTP ${code:-000}"
    [[ $rc -eq 0 && $code != 000 ]]
  fi
}

check_direct_version() {
  local output
  output=$(in_direct agy --version 2>/dev/null) || output=""
  ACTUAL="version=${output:-missing}"
  [[ $output == *"$AGY_VERSION"* ]]
}

check_model_output() {
  local runner=$1 output rc
  if [[ $runner == direct ]]; then
    output=$(in_direct agy -p 'Reply with the single word: pong' \
      --print-timeout 120s 2>&1)
  else
    output=$(in_openshell agy -p 'Reply with the single word: pong' \
      --print-timeout 120s 2>&1)
  fi
  rc=$?
  if $LIVE_GEMINI; then
    if grep -qi 'pong' <<<"$output"; then
      ACTUAL="model response contained pong (rc=$rc)"
      return 0
    fi
    ACTUAL="no pong in redacted model output (rc=$rc)"
    return 1
  fi
  if grep -q 'API_KEY_INVALID' <<<"$output"; then
    ACTUAL="API_KEY_INVALID observed (rc=$rc)"
    return 0
  fi
  ACTUAL="API_KEY_INVALID absent from redacted output (rc=$rc)"
  return 1
}

check_direct_model() { check_model_output direct; }
check_openshell_model() { check_model_output openshell; }

check_runtime_class_direct() {
  local output
  output=$(oc_k -n "$NAMESPACE" get pod agy \
    -o jsonpath='{.spec.runtimeClassName}' 2>/dev/null) || output=""
  ACTUAL="runtimeClassName=${output:-missing}"
  [[ $output == openshell-kata ]]
}

check_kata_node_marker() {
  local node output
  node=$(oc_k -n "$NAMESPACE" get pod agy -o jsonpath='{.spec.nodeName}' 2>/dev/null) || node=""
  [[ -n $node ]] || { ACTUAL="pod node missing"; return 1; }
  output=$(oc_k get node "$node" \
    -o jsonpath='{.metadata.labels.openshell\.example/kata}{" "}{.metadata.labels.agy\.kata/pool}' \
    2>/dev/null) || output=""
  ACTUAL="node=$node, kata markers=${output:-missing}"
  [[ $output =~ true ]]
}

check_kata_memory() {
  local node pod_kib node_kib
  node=$(oc_k -n "$NAMESPACE" get pod agy -o jsonpath='{.spec.nodeName}' 2>/dev/null) || node=""
  # awk expands $2 inside the container.
  # shellcheck disable=SC2016
  pod_kib=$(in_direct awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null) || pod_kib=""
  node_kib=$(oc_k get node "$node" -o jsonpath='{.status.capacity.memory}' 2>/dev/null) || node_kib=""
  node_kib=${node_kib%Ki}
  ACTUAL="pod=${pod_kib:-missing}Ki, node=${node_kib:-missing}Ki"
  [[ $pod_kib =~ ^[0-9]+$ && $node_kib =~ ^[0-9]+$ ]] && ((pod_kib * 2 < node_kib))
}

check_kata_dmesg() {
  local output rc
  output=$(in_direct sh -c 'dmesg | head -n 30' 2>/dev/null)
  rc=$?
  ACTUAL="dmesg rc=$rc, guest boot marker $([[ $output =~ \[\ +0\.000000\] ]] && printf present || printf missing)"
  [[ $rc -eq 0 && $output =~ \[\ +0\.000000\] && $output =~ (Linux|Kernel|kata|Kata) ]]
}

check_gateway_status() {
  local output rc
  output=$(openshell_g --color never status 2>/dev/null)
  rc=$?
  ACTUAL="status rc=$rc, connected marker $([[ $output =~ [Cc]onnected ]] && printf present || printf missing)"
  [[ $rc -eq 0 && $output =~ [Cc]onnected ]]
}

check_openshell_ready() {
  local listed details rc
  listed=$(openshell_g --color never sandbox list --names 2>/dev/null) || listed=""
  details=$(openshell_g --color never sandbox get agy -o json 2>/dev/null)
  rc=$?
  ACTUAL="agy listed=$([[ $listed =~ (^|[[:space:]])agy($|[[:space:]]) ]] && printf yes || printf no), Ready marker=$([[ $details =~ Ready ]] && printf yes || printf no), rc=$rc"
  [[ $rc -eq 0 && $listed =~ (^|[[:space:]])agy($|[[:space:]]) && $details =~ Ready ]]
}

check_provider() {
  local output rc
  output=$(openshell_g --color never sandbox provider list agy -o json 2>/dev/null)
  rc=$?
  ACTUAL="provider gemini $([[ $output =~ gemini ]] && printf present || printf missing), rc=$rc"
  [[ $rc -eq 0 && $output =~ gemini ]]
}

check_placeholder() {
  local output rc
  # The variable expands inside the sandbox.
  # shellcheck disable=SC2016
  output=$(in_openshell sh -c \
    'case "$GEMINI_API_KEY" in openshell:resolve:env:*) printf "%s\n" "openshell:resolve:env:";; *) exit 1;; esac' \
    2>/dev/null)
  rc=$?
  ACTUAL="prefix=${output:-missing}, rc=$rc"
  [[ $rc -eq 0 && $output == openshell:resolve:env: ]]
}

check_curl_denied() {
  local rc logs
  in_openshell curl -ksS --connect-timeout 3 --max-time 8 -o /dev/null \
    https://generativelanguage.googleapis.com/ >/dev/null 2>&1
  rc=$?
  # OCSF events can arrive after sandbox exec returns. Poll briefly so a real
  # supervisor denial is not reported as missing due only to log latency.
  logs=""
  for _ in {1..10}; do
    logs=$(openshell_g --color never logs agy --source sandbox -n 500 2>/dev/null) || logs=""
    [[ $logs =~ DENIED && $logs =~ transparent_tcp_policy_denied ]] && break
    sleep 1
  done
  ACTUAL="curl rc=$rc, DENIED=$([[ $logs =~ DENIED ]] && printf yes || printf no), transparent_tcp_policy_denied=$([[ $logs =~ transparent_tcp_policy_denied ]] && printf yes || printf no)"
  [[ $rc -ne 0 && $logs =~ DENIED && $logs =~ transparent_tcp_policy_denied ]]
}

check_l7_allowed() {
  local logs
  logs=""
  for _ in {1..10}; do
    logs=$(openshell_g --color never logs agy --source sandbox -n 500 2>/dev/null) || logs=""
    [[ $logs =~ HTTP:POST && $logs =~ ALLOWED && $logs =~ engine:l7 ]] && break
    sleep 1
  done
  ACTUAL="HTTP:POST=$([[ $logs =~ HTTP:POST ]] && printf yes || printf no), ALLOWED=$([[ $logs =~ ALLOWED ]] && printf yes || printf no), engine:l7=$([[ $logs =~ engine:l7 ]] && printf yes || printf no)"
  [[ $logs =~ HTTP:POST && $logs =~ ALLOWED && $logs =~ engine:l7 ]]
}

check_landlock() {
  local rc
  in_openshell sh -c 'touch /usr/agy-verify-denied' >/dev/null 2>&1
  rc=$?
  ACTUAL="touch rc=$rc"
  [[ $rc -ne 0 ]]
}

check_openshell_kata_runtime() {
  local output
  output=$(oc_k -n "$NAMESPACE" get pod default--agy \
    -o jsonpath='{.spec.runtimeClassName}' 2>/dev/null) || output=""
  ACTUAL="runtimeClassName=${output:-missing}"
  [[ $output == openshell-kata ]]
}

check_notebook_ready() {
  local output
  output=$(oc_k -n "$NAMESPACE" get notebook agy \
    -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null) || output=""
  ACTUAL="Ready=${output:-missing}"
  [[ $output == True ]]
}

check_notebook_pod() {
  local output
  output=$(oc_k -n "$NAMESPACE" get pod -l notebook-name=agy \
    -o jsonpath='{.items[0].status.phase}' 2>/dev/null) || output=""
  ACTUAL="selected pod phase=${output:-missing}"
  [[ $output == Running ]]
}

check_workbench_network_policy() {
  if oc_k -n "$NAMESPACE" get networkpolicy agy-workbench-network >/dev/null 2>&1; then
    ACTUAL=present
    return 0
  fi
  ACTUAL=missing
  return 1
}

check_workbench_version() {
  local pod output
  pod=$(oc_k -n "$NAMESPACE" get pod -l notebook-name=agy \
    -o jsonpath='{.items[0].metadata.name}' 2>/dev/null) || pod=""
  [[ -n $pod ]] || { ACTUAL="notebook pod missing"; return 1; }
  output=$(oc_k -n "$NAMESPACE" exec "$pod" -c agy -- agy --version 2>/dev/null) || output=""
  ACTUAL="version=${output:-missing}"
  [[ $output == *"$AGY_VERSION"* ]]
}

check_case server "API server selected by explicit kubeconfig" "server URL" \
  "oc --kubeconfig $KUBECONFIG_PATH whoami --show-server" check_server

case "$MODE" in
  sandbox|kata)
    check_case sandbox-ready "Sandbox/agy reports Ready" "Ready=True" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE get sandbox agy" check_sandbox_ready
    check_case pod-ready "agy pod is Running and Ready" "phase=Running, Ready=True" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE get pod agy" check_direct_pod_ready
    check_case identity "pod uses a non-root arbitrary UID with GID 0" "uid>0, gid=0" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE exec agy -c agy -- id -u; oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE exec agy -c agy -- id -g" check_identity
    check_case no-sa-token "service-account token is disabled and absent" "automount=false and token absent" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE get pod agy; oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE exec agy -c agy -- test ! -e <service-account-token>" check_no_token
    check_case network-policy "agy-sandbox-egress NetworkPolicy is present" "present" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE get networkpolicy agy-sandbox-egress" check_network_policy
    check_case internal-egress "Kubernetes service HTTPS is blocked" "curl rc 7 or 28" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE exec agy -c agy -- curl --max-time 5 https://kubernetes.default.svc:443" check_internal_block
    check_case public-egress "non-Google public HTTPS follows EgressFirewall mode" \
      "blocked with EgressFirewall; reachable without it" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE get egressfirewall default --ignore-not-found; oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE exec agy -c agy -- curl --max-time 8 https://github.com/" check_public_egress
    check_case agy-version "agy reports the pinned version" "$AGY_VERSION" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE exec agy -c agy -- agy --version" check_direct_version
    if $LIVE_GEMINI; then model_expected="response contains pong"; else model_expected="API_KEY_INVALID"; fi
    check_case gemini "agy reaches the Gemini API" "$model_expected" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE exec agy -c agy -- agy -p 'Reply with the single word: pong' --print-timeout 120s" check_direct_model
    if [[ $MODE == kata ]]; then
      check_case kata-runtime "pod uses the Kata RuntimeClass" "runtimeClassName=openshell-kata" \
        "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE get pod agy" check_runtime_class_direct
      check_case kata-node "pod node has an accepted Kata pool marker" \
        "openshell.example/kata=true or agy.kata/pool=true" \
        "oc --kubeconfig $KUBECONFIG_PATH get node <pod-node>" check_kata_node_marker
      check_case kata-memory "guest MemTotal is less than half the node memory" "pod*2 < node" \
        "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE exec agy -c agy -- awk '/^MemTotal:/ {print \$2}' /proc/meminfo; oc --kubeconfig $KUBECONFIG_PATH get node <pod-node>" check_kata_memory
      check_case kata-dmesg "dmesg starts with a guest kernel boot" "[ 0.000000] and kernel marker" \
        "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE exec agy -c agy -- sh -c 'dmesg | head -n 30'" check_kata_dmesg
    fi
    ;;
  openshell|openshell-kata)
    check_case gateway "OpenShell gateway is connected" "connected" \
      "openshell status" check_gateway_status
    check_case openshell-sandbox "OpenShell sandbox agy is listed and Ready" "agy, Ready" \
      "openshell sandbox list --names; openshell sandbox get agy -o json" check_openshell_ready
    check_case provider "sandbox has provider gemini attached" "gemini" \
      "openshell sandbox provider list agy -o json" check_provider
    check_case placeholder "sandbox receives only the provider placeholder prefix" \
      "openshell:resolve:env:" \
      "openshell sandbox exec agy -- sh -c <GEMINI_API_KEY-prefix-only-test>" check_placeholder
    check_case curl-denied "curl to Gemini is denied by the supervisor" \
      "DENIED and transparent_tcp_policy_denied" \
      "openshell sandbox exec agy -- curl --max-time 8 https://generativelanguage.googleapis.com/; openshell logs agy --source sandbox -n 500" check_curl_denied
    if $LIVE_GEMINI; then model_expected="response contains pong"; else model_expected="API_KEY_INVALID"; fi
    check_case gemini "agy reaches the Gemini API through the supervisor" "$model_expected" \
      "openshell sandbox exec agy -- agy -p 'Reply with the single word: pong' --print-timeout 120s" check_openshell_model
    check_case l7-allowed "supervisor records the agy request as L7 allowed" \
      "HTTP:POST, ALLOWED, engine:l7" \
      "openshell logs agy --source sandbox -n 500" check_l7_allowed
    check_case landlock "filesystem policy denies a file under /usr" "touch returns non-zero" \
      "openshell sandbox exec agy -- touch /usr/agy-verify-denied" check_landlock
    if [[ $MODE == openshell-kata ]]; then
      check_case kata-runtime "OpenShell workload pod uses the Kata RuntimeClass" \
        "runtimeClassName=openshell-kata" \
        "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE get pod default--agy" check_openshell_kata_runtime
    fi
    ;;
  workbench)
    check_case notebook-ready "Notebook/agy reports Ready" "Ready=True" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE get notebook agy" check_notebook_ready
    check_case notebook-pod "notebook-name=agy selects a Running pod" "Running" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE get pod -l notebook-name=agy" check_notebook_pod
    check_case network-policy "agy-workbench-network NetworkPolicy is present" "present" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE get networkpolicy agy-workbench-network" check_workbench_network_policy
    check_case agy-version "agy reports the pinned version in the notebook container" "$AGY_VERSION" \
      "oc --kubeconfig $KUBECONFIG_PATH -n $NAMESPACE exec <notebook-pod> -c agy -- agy --version" check_workbench_version
    ;;
esac

if ((FAILURES > 0)); then
  exit 1
fi
