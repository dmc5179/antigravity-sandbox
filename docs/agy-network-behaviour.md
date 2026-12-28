# Antigravity CLI network behavior (1.5.32 to 1.6.4)

Measured locally on 2026-12-17 with
`quay.io/danclark/agy-sandbox:1.5.32` (`agy --version` reported `1.5.32`) and
mitmproxy 12.2.1. The only credential used was the dummy value built into the
capture script. No cluster was involved.

## Result

For `agy -p "Reply with pong" --print-timeout 60s`, agy sends
`GEMINI_API_KEY` only in the `x-goog-api-key` request header. The dummy value
did not occur in the query string or request body. The model request had
`alt=sse` in its query string; it had no `key` query parameter.

Google returned HTTP 400 `API_KEY_INVALID`, establishing that the intercepted
request reached the Generative Language API. These are all HTTPS requests
observed in the run:

| # | Method | Host | Path and non-secret query | Key location | Status |
|---|---|---|---|---|---|
| 1 | POST | `generativelanguage.googleapis.com` | `/v1beta/models/gemini-3.1-pro-preview:streamGenerateContent?alt=sse` | `x-goog-api-key` header only | 400 |
| 2 | POST | `play.googleapis.com` | `/log` | None | 200 |
| 3 | POST | `play.googleapis.com` | `/log` | None | 200 |

The two Play requests were telemetry (`application/octet-stream`); neither
carried the dummy key in a header, query parameter, or body. The key-location
checks compare the complete header values, query values, and body in memory,
but the recorder persists only header/query names and booleans, never values.

### Rerun on 1.6.0

Rerun locally on 2026-12-18 with `quay.io/danclark/agy-sandbox:1.6.0`
(`sha256:3367679b…`), the same dummy key, and both capture modes. The results
matched 1.5.32. The model request was again `POST
/v1beta/models/gemini-3.1-pro-preview:streamGenerateContent` with only `alt`
in the query string. The dummy key appeared only in `x-goog-api-key`, and
Google returned 400 over both HTTP/2 and HTTP/1.1. The other requests were
keyless `POST play.googleapis.com/log` telemetry calls: two in the HTTP/2 run
and three in the HTTP/1.1 run.

### Rerun on 1.6.1

Rerun locally on 2026-12-19 with `quay.io/danclark/agy-sandbox:1.6.1`
(`sha256:3d86abe8…`), dummy key, both capture modes. The results matched 1.6.0:
one `POST /v1beta/models/gemini-3.1-pro-preview:streamGenerateContent` with the
key only in `x-goog-api-key` (Google returned 400), plus two keyless
`POST play.googleapis.com/log` calls, over HTTP/2 and over HTTP/1.1.

### Rerun on 1.6.4, and a real key

Rerun locally on 2026-12-28 with `quay.io/danclark/agy-sandbox@sha256:835597f4…`
(agy 1.6.4), dummy key, both capture modes. The default model is now
`gemini-4-neon`: one `POST /v1beta/models/gemini-4-neon:streamGenerateContent`
with the key only in `x-goog-api-key` (400), plus two keyless
`POST play.googleapis.com/log` calls. The path still matches the provider's
POST-only rule.

The same capture with a real key from a personal Google account (free tier)
returned HTTP 429: Google accepted the key, but the free tier's request and
token quota for `gemini-4-neon` is 0. agy offered no other model for that
account, so a successful turn needs a key from a project with billing. Tool
use and web-fetch prompts stopped at the same 429, so the endpoints of a
successful session are still unmeasured.

### Interactive mode and telemetry (1.6.0)

In a local interactive run on 2026-12-18 (dummy key, first-run screens
skipped through settings, telemetry hosts blocked at the proxy), agy made
three `POST /v1beta/models/gemini-3.1-flash-lite:streamGenerateContent`
calls and one `POST /v1beta/models/gemini-3.1-pro-preview:streamGenerateContent`
call. All match the provider's POST-only rule. The first-run screens also
fetch from `www.gstatic.com`.

No agy setting or environment variable stopped the
`play.googleapis.com/log` telemetry posts in the normal CLI. Turning
telemetry off in `/config` didn't stop them. Only the `agy acp` subcommand
has a `--disable-telemetry` flag. Block the host with egress rules instead.

## HTTP version

With normal ALPN negotiation, agy used HTTP/2 (`h2`) to mitmproxy and
mitmproxy used HTTP/2 upstream for all three requests. With mitmproxy HTTP/2
support disabled, the same three requests completed over HTTP/1.1; the model
request again reached Google and returned the expected 400. Therefore agy
does not require HTTP/2 and accepts an HTTP/1.1 REST proxy for this operation.

## OpenShell implications

The `auth_style: header` and `header_name: x-goog-api-key` settings in
`deploy/openshell/gemini-provider-profile.yaml` match agy 1.5.32 to 1.6.4's measured
behavior. OpenShell header substitution should therefore work; query-parameter
substitution is not needed.

For `deploy/openshell/policy-agy.yaml`, a POST-only Gemini rule is consistent
with this captured print-mode turn. If path restrictions are added, allow
`/v1beta/models/*:streamGenerateContent` rather than only the measured model
name, because model selection can change. This single operation does not prove
that every agy command is POST-only. The current policy does not allow
`play.googleapis.com`; the observed requests show it is keyless telemetry, so
it need not be allowed for Gemini credential substitution. Allowing telemetry
is a separate policy decision.

## Reproduction

Both required images must already be local. The script creates uniquely named
containers and a network, uses proxy environment variables and mitmproxy's CA,
then removes only those resources through an exit trap. Output is sanitized
JSONL.

```bash
shellcheck scripts/agy-capture.sh
timeout 130 scripts/agy-capture.sh --output /tmp/agy-h2.jsonl
timeout 130 scripts/agy-capture.sh --http1 --output /tmp/agy-h1.jsonl
jq -c '{method,host,path,query_names,dummy_header_names,dummy_query_names,
  dummy_in_body,status,request_http_version,response_http_version,
  client_alpn,server_alpn}' /tmp/agy-h2.jsonl /tmp/agy-h1.jsonl
```

The expected agy exit status is 3 because the intentionally invalid key gets a
400 response. To test the guard without making a network request:

```bash
AGY_CAPTURE_API_KEY=not-a-dummy scripts/agy-capture.sh
# refusing non-dummy key; pass --allow-real-key to override
```

The script defaults to the fixed dummy key. It refuses a key without the dummy
prefix unless the caller explicitly passes `--allow-real-key`.

With a real key, read it from a file readable only by you, so it never appears
in shell history or in any process's arguments. The script passes keys to the
containers through the environment (`podman run -e NAME`), not on the command
line, and saves only header and query names:

```bash
AGY_CAPTURE_API_KEY_FILE=~/.config/agy-test/gemini-key \
  scripts/agy-capture.sh --allow-real-key --output /tmp/agy-real.jsonl \
  --skip-permissions --prompt 'Run `uname -s` with your shell tool and reply with the output.'
```

`--prompt` replaces the default "Reply with pong", `--skip-permissions` lets
agy run tools without asking, and `--model` selects a model.
