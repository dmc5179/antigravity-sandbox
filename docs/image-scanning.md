# Image scanning and SBOMs

## Run a local scan

Build the images first, or use images already present in local Podman storage. Run:

```bash
scripts/scan-images.sh
```

The script reads `AGY_VERSION` from `Containerfile`, scans the matching sandbox
and workbench images, and fails when it finds a CRITICAL vulnerability. Use
`--ignore-unfixed` to report and gate only findings that have a fix. The
`--severity CRITICAL,HIGH` option changes the failure threshold; see `-h` for
all options.

## SBOM output

Each run writes CycloneDX JSON SBOMs to `sbom/` by default. This generated
directory is ignored by Git. Set `SBOM_DIR` or use `--output-dir` to choose a
different location.

## Continuous integration

The image job installs Trivy 0.77.0 after building and smoke-testing both
images. It runs the same script with `--ignore-unfixed --severity CRITICAL
--report-only workbench`, so only fixable CRITICAL findings in the sandbox
image fail the job. The workbench image is scanned and reported but doesn't
fail it: its CRITICAL findings come from the pinned ODH code-server base image,
which this repo doesn't build. The SBOMs are uploaded as the
`image-sboms` workflow artifact even when the scan fails.

## Read the results

The table for each image gives the affected package, vulnerability ID,
installed version, fixed version, and title. A blank fixed version means Trivy
does not know of a fix. Severity is based on the vulnerability data available
to Trivy at scan time, so counts can change when its database is updated.

## Local result on 2026-12-28

Measured with Trivy 0.77.0 against the existing local 1.6.4 images; the images
were not rebuilt. The sandbox image had 0 CRITICAL, 4 HIGH, 117 MEDIUM, and 134
LOW findings. Its HIGH findings were in `expat` (CVE-2026-76641) and
`krb5-libs` (CVE-2026-137717, CVE-2026-144713, and CVE-2026-144715); none had a
known fix.

The workbench image had 16 CRITICAL, 174 HIGH, 162 MEDIUM, and 48 LOW findings.
Its largest CRITICAL group was five findings in `pillow`, fixed in 13.0.0.
Other CRITICAL findings included `code-server` (two), plus one each in
`GitPython`, `PyJWT`, `certifi`, `cross-spawn`, `feast`, `mlflow`, `proxy-addr`,
`shell-quote`, and `uv`. All 16 had a fixed version in the scan data. Both the
default scan and the `--ignore-unfixed` scan exited 1 because of these fixable
CRITICAL findings. The generated SBOMs contained 134 sandbox components and
1,462 workbench components.

## Workbench base moved to ODH 3.6 (2026-12-28)

The workbench base was moved from the ODH code-server image on the RHOAI 3.5
line (built 2026-07-22) to tag `3.6-v1.50` (`sha256:6572648b…`, built
2026-10-30, the digest in the opendatahub-io/notebooks 3.6 manifest). Scanning
with `--ignore-unfixed`, fixable CRITICAL findings went from 16 to 13 and
fixable HIGH from 173 to 84. The rebuilt workbench image scanned the same as
its base, so the agy layer adds none. The early-access `3.7.ea1-v1.51` base
had 4 fixable CRITICAL findings but wasn't used, because it's two minor
releases ahead of the RHOAI 3.5 test cluster.

One CRITICAL finding is a false positive: Trivy reports `code-server` 1.122.1
with a fix in 4.10.1, but the image runs code-server 4.122.1 (with VS Code
1.122.1). Trivy is reading VS Code's version number.

The 3.6-based workbench (`workbench-1.6.4`, `sha256:322cfd53…`) passed the local smoke test and is pinned in `notebook.yaml`. It hasn't yet been
deployed to the cluster.
