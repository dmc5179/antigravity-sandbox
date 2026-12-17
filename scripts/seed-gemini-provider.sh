#!/usr/bin/env bash
# Store the Gemini API key in the OpenShell gateway's credential store.
#
# The 0.1.7 CLI's `--credential GEMINI_API_KEY` form reads the value from the
# environment. Only the variable name appears in argv; this script never
# echoes the value or writes it to disk. Provider bindings take effect when a
# sandbox is created, so recreate an existing agy sandbox after seeding.
set -euo pipefail
umask 077

readonly PROFILE_ID="gemini"
readonly GEMINI_HOST="generativelanguage.googleapis.com"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly PROFILE_FILE="${SCRIPT_DIR}/../deploy/openshell/gemini-provider-profile.yaml"
PROVIDER_NAME="${OPENSHELL_PROVIDER:-gemini}"
DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: scripts/seed-gemini-provider.sh [--dry-run] [--provider-name NAME]

Required environment:
  GEMINI_API_KEY       Gemini API key (read from the environment; never logged)

Optional environment:
  OPENSHELL_PROVIDER   provider name (default: gemini)

Options:
  --dry-run             print commands without contacting the gateway
  --provider-name NAME  override the provider name
EOF
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

# OpenShell may emit ANSI colour escapes even when its output is redirected.
plain() {
  sed $'s/\x1b\[[0-9;]*m//g'
}

while (($# > 0)); do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      ;;
    --provider-name)
      (($# >= 2)) || die "--provider-name requires a value"
      PROVIDER_NAME=$2
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      die "unknown argument: $1"
      ;;
  esac
  shift
done

[[ -n ${GEMINI_API_KEY:-} ]] || die "GEMINI_API_KEY must be set"
[[ $PROVIDER_NAME =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] ||
  die "invalid provider name: ${PROVIDER_NAME}"
[[ -r $PROFILE_FILE ]] || die "profile file is not readable: ${PROFILE_FILE}"

if $DRY_RUN; then
  printf '%s\n' 'DRY-RUN: no command is executed; no gateway is contacted.'
  printf 'DRY-RUN: openshell provider profile export %q --color never\n' "$PROFILE_ID"
  printf 'DRY-RUN: openshell provider profile import --file %q\n' "$PROFILE_FILE"
  printf 'DRY-RUN: openshell provider profile update --file <profile-with-resource_version> %q\n' "$PROFILE_ID"
  printf 'DRY-RUN: openshell provider profile export %q --color never  # assert host %s\n' \
    "$PROFILE_ID" "$GEMINI_HOST"
  printf 'DRY-RUN: openshell provider get %q --color never\n' "$PROVIDER_NAME"
  printf 'DRY-RUN: openshell provider create --name %q --type %q --credential GEMINI_API_KEY\n' \
    "$PROVIDER_NAME" "$PROFILE_ID"
  printf 'DRY-RUN: openshell provider update %q --credential GEMINI_API_KEY\n' "$PROVIDER_NAME"
  printf '%s\n' 'DRY-RUN: credential value: [REDACTED] (environment only; never in argv)'
  exit 0
fi

command -v openshell >/dev/null 2>&1 ||
  die "openshell CLI not found on PATH; see deploy/openshell/README.md"

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/gemini-provider.XXXXXX")"
trap 'rm -rf -- "$tmp_dir"' EXIT
update_profile="${tmp_dir}/${PROFILE_ID}.yaml"

if current_profile=$(openshell provider profile export "$PROFILE_ID" --color never 2>/dev/null); then
  current_profile=$(printf '%s\n' "$current_profile" | plain)
  resource_version=$(printf '%s\n' "$current_profile" |
    sed -n 's/^resource_version:[[:space:]]*//p' | head -n 1)
  [[ -n $resource_version ]] ||
    die "cannot read resource_version of profile ${PROFILE_ID}"
  cp -- "$PROFILE_FILE" "$update_profile"
  printf 'resource_version: %s\n' "$resource_version" >>"$update_profile"
  openshell provider profile update --file "$update_profile" "$PROFILE_ID" >/dev/null
  printf 'Profile %s updated in place.\n' "$PROFILE_ID"
else
  openshell provider profile lint --file "$PROFILE_FILE"
  openshell provider profile import --file "$PROFILE_FILE"
  printf 'Profile %s imported.\n' "$PROFILE_ID"
fi

stored_profile=$(openshell provider profile export "$PROFILE_ID" --color never 2>/dev/null | plain)
stored_host=$(printf '%s\n' "$stored_profile" |
  sed -n 's/^ *- *host:[[:space:]]*//p' | head -n 1)
[[ $stored_host == "$GEMINI_HOST" ]] ||
  die "profile ${PROFILE_ID} stores host '${stored_host:-<missing>}', expected ${GEMINI_HOST}"
printf 'Profile %s host verified as %s.\n' "$PROFILE_ID" "$GEMINI_HOST"

provider_type=""
if provider_output=$(openshell provider get "$PROVIDER_NAME" --color never 2>/dev/null); then
  provider_type=$(printf '%s\n' "$provider_output" | plain |
    sed -n 's/^ *Type:[[:space:]]*//p' | head -n 1)
fi

if [[ -n $provider_type && $provider_type != "$PROFILE_ID" ]]; then
  printf 'Provider %s has type %s; recreating it as %s.\n' \
    "$PROVIDER_NAME" "$provider_type" "$PROFILE_ID"
  openshell provider delete "$PROVIDER_NAME"
  provider_type=""
fi

if [[ -z $provider_type ]]; then
  openshell provider create --name "$PROVIDER_NAME" --type "$PROFILE_ID" \
    --credential GEMINI_API_KEY
  printf 'Provider %s created.\n' "$PROVIDER_NAME"
else
  # provider update merges credentials; GEMINI_API_KEY is intentionally the
  # same name as the env var declared by the profile.
  openshell provider update "$PROVIDER_NAME" --credential GEMINI_API_KEY
  printf 'Provider %s updated.\n' "$PROVIDER_NAME"
fi

GEMINI_API_KEY=""
unset GEMINI_API_KEY
printf 'Recreate the agy sandbox with --provider %s; provider bindings are fixed at sandbox creation.\n' \
  "$PROVIDER_NAME"
