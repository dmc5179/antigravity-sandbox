# Local conversation and session history

## Scope and method

This is a measured result for Google Antigravity CLI (`agy`) 1.6.4 on 2026-12-28.
It used the already-local `quay.io/danclark/agy-sandbox:1.6.4` image, a fresh
Podman home volume, the default user, and normal network. No cluster was touched.

Settings selected Gemini and completed consumer onboarding. Five prompt-mode
attempts used `GEMINI_API_KEY=placeholder-not-a-real-key`. Calls failed with
`API_KEY_INVALID`, so no model response or tool execution was produced.

Two prompts had unique markers. The home was inventoried after each, fixed-text
markers were searched, JSON used `jq`, and SQLite used `sqlite3`.

## What is stored

Paths below are relative to `~/.gemini/antigravity-cli/`.

| Path | Observed contents | Prompt text? |
| --- | --- | --- |
| `conversations/<conversation-id>.db` | One SQLite database per conversation; step payloads, generation metadata, executor metadata, and trajectory metadata | Yes |
| `conversation_summaries.db` | Conversation ID, prompt-derived preview, step count, status, timestamps, workspace information, and a raw summary blob | Yes |
| `brain/<conversation-id>/.system_generated/logs/transcript.jsonl` | JSONL transcript; the failed run contained the user request and settings-change context | Yes |
| `brain/<id>/.system_generated/logs/transcript_full.jsonl` | Full transcript copy | Yes |
| `brain/<id>/.system_generated/logs/chunks/{transcript,transcript_full}/` | Chunked copies of both transcripts | Yes |
| `cache/last_conversations.json` | Workspace path to most recent conversation ID | No |
| `cache/onboarding.json` | Onboarding booleans | No |
| `cache/default_project_id.txt` | Default local project ID | No |
| `log/cli-<timestamp>.log` | Startup/runtime events and the full API error | No, in these runs |
| `presence/<conversation-id>.lock` | Empty presence lock files | No |
| `jetski_state.pbtxt`, `implicit/`, and `../config/` | Local CLI, implicit-project, and project configuration state | No marker found |
| `media_cas/cas/` | Empty in this test; intended content was not observed | Not observed |
| `crashes/` | Empty in this test | Not observed |
| `daemon/` | Not created | Not observed |
| `conversation_metadata.json` | Not created | Not observed |

Each failed conversation database was 480 KiB with two `steps` rows. The marker
was in a step payload and generation metadata. Summaries held it in `preview`
and `raw_summary`; four transcript files held plain-text copies. Successful
model responses and tool output were not verified. Step payloads and transcripts
are the expected locations, but that remains unverified.

The CLI log recorded the API error but neither prompt marker; this only
establishes behavior for these failed calls.

## Resume and deletion behavior

`agy --continue` resumes the most recent conversation. `--conversation ID`,
`--resume ID`, and `-r ID` select one by ID. `agy conversations` has `list`,
`clean`, and `compact` subcommands.
`clean` requires IDs or a filter such as `--older-than`, `--keep-recent`, or
`--min-size`; it has no unfiltered "delete all" mode. `compact` keeps backups
unless `--delete-backups` is requested.

Removing `conversations/` and starting another prompt recreated it with a new
database. Old conversations disappeared from `list`; an explicit resume of an
old ID failed with `conversation ... not found`.

Removing only `conversation_summaries.db` did not erase conversation databases.
The next run recreated it, and `list` found the old and new conversations.

Cleaning a specific ID with `agy conversations clean --yes <id>` removed its
conversation database and list entry, but its `brain/<id>/` transcript tree
remained. Do not rely on `clean` alone for a privacy wipe.

## Retention

No automatic age limit, startup cleanup, or retention setting was observed.
Conversations survived separate containers sharing one home. Long-term
retention is not observed; cleanup is explicit through `agy conversations
clean` or filesystem removal.

## Complete wipe

Stop agy first. This removes Antigravity CLI-local conversations, transcript
copies, logs, settings, onboarding state, installation ID, and any sign-in
state under this directory:

```bash
rm -rf -- "$HOME/.gemini/antigravity-cli"
```

For the direct Sandbox, this is **untested on a cluster**; verify the server first.

```bash
KUBECONFIG=/path/to/kubeconfig oc whoami --show-server
KUBECONFIG=/path/to/kubeconfig oc exec -n agy-sandbox agy -c agy -- \
  sh -c 'rm -rf -- "$HOME/.gemini/antigravity-cli"'
```

For the workbench PVC home, this is also **untested on a cluster**:

```bash
KUBECONFIG=/path/to/kubeconfig oc whoami --show-server
pod="$(KUBECONFIG=/path/to/kubeconfig oc -n agy-workbench get pod \
  -l notebook-name=agy -o jsonpath='{.items[0].metadata.name}')"
KUBECONFIG=/path/to/kubeconfig oc exec -n agy-workbench "$pod" -c agy -- \
  sh -c 'rm -rf -- "$HOME/.gemini/antigravity-cli"'
```

For OpenShell, this is **untested on a cluster**:

```bash
openshell sandbox exec agy -- sh -c \
  'rm -rf -- "$HOME/.gemini/antigravity-cli"'
```

The wipe also removes `settings.json`. In the direct Sandbox and workbench,
`agy-wrapper.sh` copies it back from `/etc/agy/settings.json` on the next run.
In OpenShell, `deploy.sh` writes it only when the sandbox is created, so
recreate the sandbox (or rewrite the file) after a wipe. Deleting
the home PVC is a stronger reset but destroys every other file in that home.

## Persistence by deployment mode

The direct Sandbox PVC at `/home/agy` preserves state across container and pod
recreation while it remains. The workbench home is the explicit
`agy-workbench-home` PVC at `/opt/app-root/src`, so it behaves likewise. Deleting
the applicable PVC resets that home.

OpenShell writes settings into `$HOME`, but configures no persistent home volume.
Persistence across its deletion and recreation is unknown and was not tested.
