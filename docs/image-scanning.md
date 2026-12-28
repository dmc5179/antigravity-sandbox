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
