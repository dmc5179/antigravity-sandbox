# Upgrading agy

The image pins the Google Antigravity CLI version and verifies its SHA512 during
the build. Although agy checks for updates in the background,
`/usr/local/lib/agy/antigravity` is root-owned and read-only to the runtime
user, so the pinned binary continues to run. Pinning makes image
builds reproducible and ensures that downloaded releases are checksum-verified.

1. Check the upstream manifest without changing files:

   ```bash
   scripts/bump-agy.sh --check
   ```

2. Update both Containerfiles, build and deployment defaults, and other explicit
   references to the old version:

   ```bash
   scripts/bump-agy.sh
   ```

3. Build and smoke-test both images, then push them:

   ```bash
   ./build.sh all test
   ./build.sh all push
   ```

4. Pin the pushed digests. Deployments reference images by digest only,
   because a tag on quay.io can be moved:

   ```bash
   scripts/pin-images.sh
   ```

   It updates `DEFAULT_IMAGE` in `deploy.sh`, the image in
   `deploy/base/sandbox.yaml`, and the three workbench references in
   `deploy/workbench/notebook.yaml`. Until you run it, those files keep
   pointing at the previous release, which stays deployable.

5. Redeploy sandboxes with the appropriate `./deploy.sh ... apply` command.
   Restart the Notebook from the RHOAI dashboard so the workbench uses the new
   digest.

To roll back, revert the bump commit with `git revert`, rebuild and push both
images, restore the resulting workbench digest, and redeploy or restart the
affected workloads.

## Automated checks

The scheduled `agy-bump` GitHub Actions workflow checks the upstream manifest
daily. When a newer version is available, it updates the pin, builds and
smoke-tests both images, and commits the bump directly to `main`. The
script's `--check` mode exits 0 when the pin is current and 10 when an update is
available, so the workflow can distinguish an update from an error.

The regular `CI` workflow lints scripts and manifests, renders every supported
direct deployment combination, and builds and smoke-tests both container
images. Commits pushed with `GITHUB_TOKEN` do not trigger that workflow, so
`agy-bump` runs the same image build and smoke test before committing.

After an automated bump lands on `main`, `git pull`, then do the remaining
manual steps (also listed in the run summary): run `./build.sh all push`,
replace the workbench image digest in `deploy/workbench/notebook.yaml`, and
rerun `docs/test-plan.md`.
