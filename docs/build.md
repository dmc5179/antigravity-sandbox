# Building the images

Two images are built from this repo and pushed to `quay.io/danclark/agy-sandbox`:

| Image | Containerfile | Tag | Used by |
|---|---|---|---|
| Sandbox | `Containerfile` | `<agy version>` (and `latest`) | `deploy.sh`, all four modes |
| Workbench | `workbench/Containerfile` | `workbench-<agy version>` | `deploy/workbench/` |

Images are built on a workstation with podman, never in the cluster.

## Requirements

- podman (rootless is fine) and skopeo
- an x86_64 host, or podman with emulation (`--platform linux/amd64`)
- for `push`: write access to the repository, in a podman auth file
  (default `~/quay-pull-secret.json`, override with `AUTHFILE`)

## Build and test

```bash
./build.sh                    # sandbox image: build + smoke test
./build.sh workbench          # workbench image
./build.sh all test           # both
./build.sh sandbox run        # build, then an interactive agy session (needs GEMINI_API_KEY)
```

The smoke test runs the image as an arbitrary UID with group 0, the way
OpenShift's `restricted-v2` SCC does. It checks that the root-owned binary is
in place, `agy --version` and `--help` work, the seeded `settings.json` lands
in the home directory, and the home is writable.

The `Containerfile` downloads the pinned agy release and checks it against its
SHA512, so a build fails if the download doesn't match.

| Variable | Default | Purpose |
|---|---|---|
| `IMAGE_REPO` | `quay.io/danclark/agy-sandbox` | Where to tag and push |
| `AGY_VERSION` | the pinned release | Build another version (the Containerfile's checksum must match) |
| `AUTHFILE` | `~/quay-pull-secret.json` | Registry credentials for `push` |
| `TEST_UID` | `1000870000` | UID for the smoke test (CI uses `12345`) |

## Release a new build

1. Build, test and push both images:

   ```bash
   ./build.sh all push
   ```

   `push` prints each pushed digest.
2. Pin the deployments to those digests (deployments never use tags):

   ```bash
   scripts/pin-images.sh
   ```

   This updates `deploy.sh`, `deploy/base/sandbox.yaml` and
   `deploy/workbench/notebook.yaml`.
3. Run the repo checks and commit:

   ```bash
   shellcheck $(git ls-files '*.sh')
   yamllint -d "{extends: default, rules: {line-length: disable}}" deploy .github
   ./deploy.sh --kata --egress-firewall --avoid-gpu render >/dev/null
   ```

4. Redeploy and run `scripts/verify.sh` (see [deploy.md](deploy.md)).

To move to a new agy release, follow [upgrading-agy.md](upgrading-agy.md): it
bumps the version and checksum first, then runs the steps above. The daily
`agy-bump` workflow does the bump on GitHub. Pushing and pinning stay manual.
