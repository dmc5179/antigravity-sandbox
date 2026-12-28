# Handling the Gemini API key

Use a dedicated Gemini API key for `agy`. Put it in a separate Google Cloud project
from other workloads. Set a quota on that project. This limits the cost and impact
if the agent or key is compromised. The repo also recommends a dedicated, quota-limited key because several modes expose it to the agent
([security posture](security-posture.md#residual-risks)).

Create and revoke keys in [Google AI Studio](https://aistudio.google.com/apikey)
or the API keys page in the Google Cloud console.

## Choose the project and quota

A free-tier key is useful for checking that Google accepts the credential. It may
not be enough for an `agy` turn. In the recorded test, a free-tier key got HTTP 429
`RESOURCE_EXHAUSTED` because its request and token quota for the selected model was
zero. A placeholder key got HTTP 400 `API_KEY_INVALID`. A successful model reply with a billed key has not been tested in this repo
([network capture](agy-network-behaviour.md#rerun-on-164-and-a-real-key),
[test result](test-results-modes.md#agy-164-web-ui-tunnels-and-a-real-key-through-the-provider-2026-12-28)).

Billing enables usable quota; it does not make the key safe. Keep the quota as
low as practical for the deployment.

## Know where the key lives

| Mode | Where the real key lives | What `agy` sees |
|---|---|---|
| OpenShell, with or without Kata | OpenShell gateway credential store | An `openshell:resolve:env:` placeholder |
| Direct Sandbox, with or without Kata | Secret `gemini-api-key` in `agy-sandbox` | Real key in the container environment |
| RHOAI workbench | Optional Secret `gemini-api-key` in `agy-workbench` | Real key in the container environment |
| OpenShell `--key-in-sandbox` | Gateway sandbox spec and deployment process arguments | Real key in the sandbox environment |

The detailed credential table is in [security-posture.md](security-posture.md#credential-posture).
The deploy guide marks provider-backed OpenShell as recommended and `--key-in-sandbox` as a
legacy option to avoid ([deploy.md](deploy.md#other-options)).

The OpenShell provider is narrower than a normal environment variable. Only agy's
installed binary may use it. The provider permits only `POST` requests to
`generativelanguage.googleapis.com` paths ending in `:streamGenerateContent`.
The real key is inserted into the `x-goog-api-key` header by the supervisor
([provider profile](../deploy/openshell/gemini-provider-profile.yaml),
[measured behavior](agy-network-behaviour.md#openshell-implications)).

## Store the workstation copy

Keep the key outside this repository in a file readable only by you:

```bash
install -d -m 700 ~/.config/agy
install -m 600 /path/to/downloaded-key ~/.config/agy/gemini-key
```

Read the file into an environment variable only for the command that needs it, or
stream it on standard input. Do not type the value on a command line. A command-line
value can appear in shell history and process listings. The repo's capture script also accepts `AGY_CAPTURE_API_KEY_FILE` and passes the value to containers through their environment, not their arguments
([capture script](../scripts/agy-capture.sh)).

Never pass a secret as an `openshell sandbox exec` argument. The gateway logs
a `command_preview` for exec commands
([security posture](security-posture.md#residual-risks)).

For direct Sandbox modes, create the Secret from standard input:

```bash
tr -d '\n' < ~/.config/agy/gemini-key |
  oc -n agy-sandbox create secret generic gemini-api-key \
    --from-file=GEMINI_API_KEY=/dev/stdin
```

Use the same pattern with namespace `agy-workbench` for the workbench. These flows
are documented in [deploy.md](deploy.md#modes-1-and-3-agent-sandbox) and
[deploy.md](deploy.md#rhoai-workbench).

## Seed or rotate an OpenShell provider

Seed the default `gemini` provider without putting the value in arguments:

```bash
GEMINI_API_KEY=$(tr -d '\n' < ~/.config/agy/gemini-key) \
  scripts/seed-gemini-provider.sh
```

The script imports or updates the profile and creates or updates the provider. It
gives the OpenShell CLI only the environment-variable name. It does not print or write the value ([seed script](../scripts/seed-gemini-provider.sh),
[OpenShell guide](../deploy/openshell/README.md#gemini-key-as-a-provider)).

Run the same command with the replacement key to rotate it. Then delete and recreate
the `agy` sandbox. Provider bindings are fixed when the sandbox is created, so an existing sandbox does not pick up the new binding
([deploy.md](deploy.md#modes-2-and-4-openshell)).

## Rotate a Secret-backed key

Replace the `gemini-api-key` Secret from standard input. Then restart the pod that
consumes it. Environment variables sourced from a Secret are set when the container
starts; an already running `agy` process does not receive the new value. The direct Sandbox and workbench manifests both source `GEMINI_API_KEY` from that Secret, as described in the
[credential posture](security-posture.md#credential-posture).

For a direct Sandbox, use `./deploy.sh delete`, update the Secret, and apply it again.
The deploy guide notes that deletion leaves the namespace and Secret in place ([deploy.md](deploy.md#modes-1-and-3-agent-sandbox)). For a workbench,
replace the Secret and restart its pod through the OpenShift AI dashboard.

## Check for leaks

Use fixed-string matching. Read patterns from the key file so the key itself
does not appear in the grep command or process list. Report only a count:

```bash
grep -RIlF -f ~/.config/agy/gemini-key /path/to/logs /path/to/outputs \
  2>/dev/null | wc -l
```

Zero means no matching file was found in the paths scanned. It is not proof that the
key never left the system. The recorded provider test used a fixed-string search and found no match in the inspected gateway, supervisor,
workload, or local logs ([test result](test-results-modes.md#agy-164-web-ui-tunnels-and-a-real-key-through-the-provider-2026-12-28)).

## Understand compromise limits

In direct Sandbox modes and the workbench, compromised `agy` can read the real key
and use allowed egress to disclose or spend it. Kata changes the isolation boundary,
not the credential posture. Legacy `--key-in-sandbox` also exposes the real key. In provider-backed OpenShell, compromised `agy` cannot read the stored key directly, but it can still make allowed Gemini model calls and upload data under your key. See the complete mode-by-mode limits in
[security-posture.md](security-posture.md#mode-by-mode).

Do not sign in with a Google account inside a sandbox. The hub web UI asks for Google
or SSO sign-in even when an API key is present. A completed sign-in would leave a long-lived account credential inside the sandbox, outside the
provider's protection ([README](../README.md#web-ui-agy---hub-needs-a-google-or-sso-sign-in)).

## Respond to a suspected leak

Revoke the key immediately in Google AI Studio or the Google Cloud console API keys page.
Create a replacement in the dedicated project, retain its quota, and update the provider or Secret using the rotation steps above. Recreate or restart every consumer. Finally, run the fixed-string checks over available
local and platform logs without printing the old or new key.
