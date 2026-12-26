# Rebuild policy

Self-build images are produced from [`pins/ffmpeg.pin`](../pins/ffmpeg.pin) and [`pins/libs.lock`](../pins/libs.lock). Published tags are immutable.

## Automatic rebuilds

Automatic production rebuilds happen only when a pin-bump pull request lands on `main` and changes `pins/ffmpeg.pin` or `pins/libs.lock`.

- An upstream FFmpeg release is adopted by updating `pins/ffmpeg.pin` (tarball URL, SHA-256, detached signature, and `BUILD_NUMBER=1` for a new FFmpeg version).
- A bundled-library CVE exception is adopted by updating the affected `pins/libs.lock` record and bumping `BUILD_NUMBER` to `N+1` in the same pin-bump pull request. The production tag then becomes `ffmpeg-<version>-build<N+1>-linux-<arch>`.

The [`.github/workflows/build.yml`](../.github/workflows/build.yml) workflow publishes those production tags after the pin change is on `main`.

## Manual forced rebuilds

A maintainer can force a rebuild with `workflow_dispatch` on `build.yml`.

- `reason` is required and is written to `BUILDINFO.json`.
- `ffmpeg_ref` defaults to the version in `pins/ffmpeg.pin`. A dispatch cannot build an unpinned FFmpeg version; change the pin first.
- `dev: false` (the default) publishes production Linux tags `ffmpeg-<version>-build<N>-linux-<arch>` and the paired `-source` tags. Non-dev publishing uses the GitHub environment named `release`.
- `dev: true` publishes `ffmpeg-<version>-dev.<run_id>-linux-<arch>` and the paired `-source` tags to the separate `ghcr.io/mrjoshuap-hq/ffmpeg-static-dev` package. Consumers must never pin dev tags.
- Every platform job, including native `darwin/arm64` on `macos-15`, also packages deterministic `<tag>.tar.gz` and `<tag>-source.tar.gz` workflow artifacts. macOS builds are tarball-only and are not pushed to GHCR.

## Release environment

The repository owner configures the `release` environment with a required reviewer and sets the published GHCR packages to public visibility. This repository does not change those settings itself.

## Future work

Automated detection of new upstream FFmpeg releases and bundled-library CVEs is a future follow-up. Until then, pin bumps are manual pull requests.
