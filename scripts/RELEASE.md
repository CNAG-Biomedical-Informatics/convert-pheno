# Preparing a release

Use the same annotated tag for CPAN, Docker and Desktop. Keep the two-digit
minor in the tag, core and API (`1.00`). Desktop uses SemVer (`1.0.0`).
For example, the next tag `1.01` corresponds to Desktop `1.1.0`.

## Before tagging

1. Update VERSION, the core/API versions, Desktop manifests and lockfiles,
   and the documentation version. Keep Changes brief and set its release date.
2. Run `perl scripts/check-release.pl 1.00` from the repository root.
3. Run `prove -j6 -lr t api/perl/t` and the relevant extended validators in `xt`.
4. Run frontend tests/build, native tests, and the documentation build.
5. Build and test the CPAN distribution with `make disttest`. Check that its
   MANIFEST excludes app/, local build trees, internal notes, and ohdsi.db.
6. Test Desktop conversions on real machines, including Windows. CI checks
   package installation and startup, but does not replace this review.
7. Commit and push the reviewed changes. Run the Linux/macOS and Windows
   build tests and **Check CPAN distribution installation** for that commit.
   Do not move a published release tag.

## Tag and build

After approval, create and push the annotated tag:

```bash
git tag -a 1.00 -m "Tagging version 1.00"
git push origin 1.00
```

This starts only the five-platform Desktop build. It attaches installers and one
`SHA256SUMS` file to a **draft** GitHub release for the existing tag.
Desktop test tags do not trigger either stable-release workflow.

Inspect the installers and compare SHA256SUMS with GitHub's asset digests.
If the Desktop build
fails, rerun failed jobs after diagnosis; do not publish an incomplete set.
An existing draft can receive rebuilt assets, but the workflow refuses to
overwrite assets on a published release.

The Desktop packages are Linux x86_64/ARM64 AppImages, macOS Intel/Apple Silicon
DMGs, and a Windows x86_64 installer. macOS packages are not notarized and
Windows packages are unsigned. OHDSI remains an optional external download.

## Docker, CPAN and publication

Run **Docker build (native multi-arch)** manually with tag `1.00`.
Leave publication off to test, or enable it to publish `1.00` and `latest`.
The QEMU workflow is an independent fallback.

Manually run **Publish to CPAN**, supplying `tag: 1.00`. It checks out the tag,
checks version agreement, builds and tests the source distribution, then uploads
it using the existing CPAN credentials. This publishes to CPAN; it is not a dry run.

Once all deliverables are verified, replace the draft's placeholder notes with
the essential release notes and publish it. Deploy documentation from the
release commit and check its installer, Docker, CPAN, and API-reference links.

For compatibility tests before release, manually run **Build desktop installers**
with `all`, `macos-linux`, or `windows`. These runs create clearly marked test
pre-releases and do not publish Docker images or CPAN distributions.
