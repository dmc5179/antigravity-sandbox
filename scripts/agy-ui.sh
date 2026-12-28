#!/usr/bin/env bash
# Open agy's web UI (agy --hub) running inside a sandbox, through a tunnel
# from this workstation. Nothing is exposed on the cluster: the hub listens on
# 127.0.0.1 inside the sandbox, and only someone who can open the tunnel and
# read the sign-in URL can use it.
#
#   OpenShell modes:   tunnel = `openshell forward` (gateway SSH, OIDC login)
#   Modes 1 and 3:     tunnel = `oc port-forward` (needs pods/portforward)
#
# The sign-in URL (http://localhost:<port>/#t=<token>) is written to
# ~/.agy-hub-url (mode 600) inside the sandbox, not to pod logs, and printed
# only on this terminal by the `url` and `start` commands.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: scripts/agy-ui.sh {start|url|stop|status} --mode {openshell|sandbox}
                         [--port PORT] [--namespace NS] [--kubeconfig FILE]
                         [--gateway NAME] [--sandbox NAME]

  start   start agy --hub in the sandbox (if not running), open the tunnel,
          print the sign-in URL
  url     print the sign-in URL again
  stop    stop the tunnel and the hub
  status  show whether the hub and the tunnel are running

  --mode openshell  OpenShell sandbox (default name agy, gateway from
                    $OPENSHELL_GATEWAY or openshell-agy)
  --mode sandbox    Agent Sandbox pod in modes 1/3 (pod agy, namespace
                    agy-sandbox; --kubeconfig or $KUBECONFIG required)
  --port            hub port, used on both ends (default 4400). The hub
                    rejects requests whose Host header names another port,
                    so the local and remote ports must match.
EOF
}

action=${1:-}
[[ $action =~ ^(start|url|stop|status)$ ]] || { usage >&2; exit 2; }
shift

mode=""
port=4400
namespace=agy-sandbox
kubeconfig=${KUBECONFIG:-}
gateway=${OPENSHELL_GATEWAY:-openshell-agy}
sandbox=agy
while (($#)); do
    case $1 in
        --mode) mode=${2:-}; shift 2 ;;
        --port) port=${2:-}; shift 2 ;;
        --namespace) namespace=${2:-}; shift 2 ;;
        --kubeconfig) kubeconfig=${2:-}; shift 2 ;;
        --gateway) gateway=${2:-}; shift 2 ;;
        --sandbox) sandbox=${2:-}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
[[ $mode == openshell || $mode == sandbox ]] || { usage >&2; exit 2; }
if ! [[ $port =~ ^[0-9]+$ ]] || ((port < 1 || port > 65535)); then
    echo "Invalid port: $port" >&2
    exit 2
fi
for v in "$namespace" "$gateway" "$sandbox"; do
    [[ $v =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || { echo "Invalid name: $v" >&2; exit 2; }
done

if [[ $mode == sandbox ]]; then
    [[ -n $kubeconfig ]] || { echo "--kubeconfig or KUBECONFIG is required for --mode sandbox" >&2; exit 2; }
    command -v oc >/dev/null || { echo "oc not found" >&2; exit 1; }
else
    command -v openshell >/dev/null || { echo "openshell CLI not found" >&2; exit 1; }
fi

state_dir="${XDG_RUNTIME_DIR:-/tmp}/agy-ui"
mkdir -p "$state_dir"
chmod 700 "$state_dir"
pf_pid_file="$state_dir/port-forward-${namespace}-${port}.pid"

# Run a shell snippet inside the sandbox.
in_sandbox() {
    if [[ $mode == openshell ]]; then
        openshell -g "$gateway" --color never sandbox exec "$sandbox" \
            --no-tty --no-login-shell -- sh -c "$1"
    else
        oc --kubeconfig "$kubeconfig" -n "$namespace" exec "$sandbox" -c agy -- sh -c "$1"
    fi
}

# Shell snippets for the sandbox side. The port is validated above.
remote_start="
umask 077
url_file=\$HOME/.agy-hub-url log=\$HOME/.agy-hub.log pid_file=\$HOME/.agy-hub.pid
if [ -f \"\$pid_file\" ] && kill -0 \"\$(cat \"\$pid_file\")\" 2>/dev/null; then
    exit 0
fi
rm -f \"\$url_file\"
setsid agy --hub --hub-port $port >\"\$log\" 2>&1 </dev/null &
echo \$! >\"\$pid_file\"
i=0
while [ \$i -lt 60 ]; do
    url=\$(sed 's/\x1b\[[0-9;]*m//g' \"\$log\" | grep -o 'http://localhost:[0-9]*/#t=[A-Za-z0-9._~-]*' | tail -n 1)
    if [ -n \"\$url\" ]; then printf '%s\n' \"\$url\" >\"\$url_file\"; exit 0; fi
    kill -0 \"\$(cat \"\$pid_file\")\" 2>/dev/null || { echo 'agy --hub exited:' >&2; tail -n 5 \"\$log\" >&2; exit 1; }
    sleep 1; i=\$((i + 1))
done
echo 'agy --hub did not print a sign-in URL within 60 s' >&2
exit 1
"
# These run in the sandbox's shell, so $HOME must not expand here.
# shellcheck disable=SC2016
remote_url='cat "$HOME/.agy-hub-url"'
# shellcheck disable=SC2016
remote_stop='
pid_file=$HOME/.agy-hub.pid
if [ -f "$pid_file" ]; then kill "$(cat "$pid_file")" 2>/dev/null || true; fi
rm -f "$pid_file" "$HOME/.agy-hub-url" "$HOME/.agy-hub.log"
'
# shellcheck disable=SC2016
remote_status='
pid_file=$HOME/.agy-hub.pid
if [ -f "$pid_file" ] && kill -0 "$(cat "$pid_file")" 2>/dev/null; then echo "hub: running"; else echo "hub: not running"; fi
'

tunnel_start() {
    if [[ $mode == openshell ]]; then
        # The backgrounded ssh inherits stdout/stderr; point them at a log so
        # a caller's pipe (agy-ui.sh start | tee) still sees EOF.
        local log="$state_dir/openshell-forward-${sandbox}-${port}.log"
        if ! openshell -g "$gateway" forward start --background "$port" "$sandbox" \
            </dev/null >"$log" 2>&1; then
            cat "$log" >&2
            return 1
        fi
        cat "$log"
    else
        if [[ -f $pf_pid_file ]] && kill -0 "$(cat "$pf_pid_file")" 2>/dev/null; then
            return 0
        fi
        oc --kubeconfig "$kubeconfig" -n "$namespace" port-forward --address 127.0.0.1 \
            "pod/$sandbox" "$port:$port" >"$state_dir/port-forward-${namespace}-${port}.log" 2>&1 &
        echo $! >"$pf_pid_file"
        sleep 2
        kill -0 "$(cat "$pf_pid_file")" 2>/dev/null || {
            cat "$state_dir/port-forward-${namespace}-${port}.log" >&2
            exit 1
        }
    fi
}

tunnel_stop() {
    if [[ $mode == openshell ]]; then
        openshell -g "$gateway" forward stop "$port" "$sandbox" || true
    elif [[ -f $pf_pid_file ]]; then
        kill "$(cat "$pf_pid_file")" 2>/dev/null || true
        rm -f "$pf_pid_file"
    fi
}

tunnel_status() {
    if [[ $mode == openshell ]]; then
        openshell -g "$gateway" forward list
    elif [[ -f $pf_pid_file ]] && kill -0 "$(cat "$pf_pid_file")" 2>/dev/null; then
        echo "tunnel: oc port-forward running (pid $(cat "$pf_pid_file"))"
    else
        echo "tunnel: not running"
    fi
}

case $action in
    start)
        in_sandbox "$remote_start"
        tunnel_start
        echo "Open this URL in a browser on this machine. It contains a sign-in token; don't share it:"
        in_sandbox "$remote_url"
        ;;
    url) in_sandbox "$remote_url" ;;
    stop)
        tunnel_stop
        in_sandbox "$remote_stop"
        echo "Stopped."
        ;;
    status)
        in_sandbox "$remote_status"
        tunnel_status
        ;;
esac
