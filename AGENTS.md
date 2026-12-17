# Repository guidance for AI assistants

Rules for Claude Code, Codex or any other assistant working in this repo. The
repo is public: github.com/dmc5179/antigravity-sandbox.

## Secrets and identifiers

- No secrets in the tree. The Gemini key, registry credentials, kubeconfigs
  and OIDC tokens come from the environment or files outside the repo at run
  time. `.gitignore` blocks the common patterns; don't rely on it alone.
- No cluster identifiers in committed files: cluster names and IDs, base
  domains, node and instance names, subnet and AMI IDs. Before each commit,
  run `rg` for the current test cluster's name and domain, and for `ip-10-`,
  `subnet-` and `ami-`. Keep generated files that carry them out of git. Raw test logs live in
  `test-results/`, which is gitignored; commit only sanitized summaries under
  `docs/`.
- Don't put restricted (Red Hat internal) Jira keys or their content in the
  repo.

## Clusters

- Set the kubeconfig explicitly on every `oc`/`helm`/`openshell` command, and
  check `oc whoami --show-server` before any write. The default kubeconfig may
  point at a different cluster.
- Shared clusters are coordinated: get the owner's approval before any change.
  Don't upgrade operators, approve InstallPlans you didn't create, or change
  cluster auth.
- Don't build images in the cluster (no BuildConfig). Images are built locally
  with `./build.sh` and pushed to quay.io.
- Don't use `oc new-project` or `oc project`; pass `-n` explicitly.
- Kata teardown has a required order; follow the platform repo's
  `kata/aws-nested/README.md` (see [deploy/kata/README.md](deploy/kata/README.md)).

## Honesty markers

- Every result in `docs/test-results*.md` must have been run. Keep "untested",
  "not verified" and "planned" markers until the thing has actually been run,
  and say what was run (cluster version, component versions, placeholder or
  real key).
- [docs/security-posture.md](docs/security-posture.md) states what each mode
  does and doesn't protect against. Update it in the same change as any change
  to egress, credentials, RuntimeClass or policy.

## Checks before committing

```bash
shellcheck $(git ls-files '*.sh')
yamllint -d "{extends: default, rules: {line-length: disable}}" deploy .github
./deploy.sh --kata --egress-firewall --avoid-gpu render >/dev/null
./build.sh all test        # when the Containerfiles, wrapper or build.sh change
```

CI (`.github/workflows/ci.yml`) runs the same checks on every push.

## Git

- The repo owner decides when to commit and push. An assistant commits or
  pushes only when asked.
- The `agy-bump` workflow commits version bumps directly to `main`; run
  `git pull` before starting work.
