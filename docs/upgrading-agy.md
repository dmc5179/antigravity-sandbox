# Upgrading agy

The image pins the Google Antigravity CLI version and verifies its SHA512 during
the build. Although agy checks for updates in the background, `/opt/agy` is
read-only at runtime, so the pinned binary continues to run. Pinning makes image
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

4. Get the pushed workbench digest and replace all three workbench image digest
   references in `deploy/workbench/notebook.yaml`:

   ```bash
   skopeo inspect --no-creds --format '{{.Digest}}' \
     docker://quay.io/danclark/agy-sandbox:workbench-<version>
   ```

5. Redeploy sandboxes with the appropriate `./deploy.sh ... apply` command.
   Restart the Notebook from the RHOAI dashboard so the workbench uses the new
   digest.

To roll back, revert the bump commit with `git revert`, rebuild and push both
images, restore the resulting workbench digest, and redeploy or restart the
affected workloads.
