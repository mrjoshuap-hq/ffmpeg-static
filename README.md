# ffmpeg-static

Custom static builds of FFmpeg (GPLv3) for `linux/amd64` and `linux/arm64`, published as immutable binary-only and paired corresponding-source container images to GHCR.

## What this repository builds

This repository self-builds one pinned official FFmpeg 8.1.4 GPLv3 binary set and can still mirror the dated BtbN 8.1.4 GPL build. For each architecture it publishes:

- a binary-only image tagged `<tag>`
- a paired corresponding-source image tagged `<tag>-source`

Production self-build images are published to `ghcr.io/mrjoshuap-hq/ffmpeg-static`. Dev rebuilds use the separate `ghcr.io/mrjoshuap-hq/ffmpeg-static-dev` package and must never be pinned by consumers.

The current self-build pin is official FFmpeg 8.1.4, `BUILD_NUMBER=1`. See [`pins/ffmpeg.pin`](pins/ffmpeg.pin) and [`pins/libs.lock`](pins/libs.lock). Floating names such as `latest` are never used as source pins or as published image tags.

### Self-build tags

| Architecture | Production binary tag | Production corresponding-source tag |
| --- | --- | --- |
| `linux/amd64` | `ffmpeg-8.1.4-build1-linux-amd64` | `ffmpeg-8.1.4-build1-linux-amd64-source` |
| `linux/arm64` | `ffmpeg-8.1.4-build1-linux-arm64` | `ffmpeg-8.1.4-build1-linux-arm64-source` |

Dev tags use `ffmpeg-<version>-dev.<run_id>-linux-<arch>` and the matching `-source` tag.

The self-build includes libx264, libx265, libvpx, libdav1d, SVT-AV1, Opus, Vorbis, LAME, libwebp, zimg, libass (FreeType, FriBidi, HarfBuzz), libvmaf, VA-API with runtime `libva` loading, NVENC/NVDEC via nv-codec-headers, and upstream rkmpp on `linux/arm64`. The configure line never includes `--enable-nonfree` or `--enable-libfdk-aac`.

Each binary image is a `FROM scratch` payload containing `ffmpeg`, `ffprobe`, `SHA256SUMS`, `BUILDINFO.json`, `LICENSE`, and `NOTICE`.

### BtbN mirror tags

The interim BtbN pin remains [`pins/btbn-mirror.pin`](pins/btbn-mirror.pin) (`autobuild-2026-12-15-12-47`, `n8.1.4-24-ge1b5b997de`):

| Architecture | Binary tag | Corresponding-source tag |
| --- | --- | --- |
| `linux/amd64` | `ffmpeg-8.1.4-btbn.n8.1.4-24-ge1b5b997de-linux-amd64` | `ffmpeg-8.1.4-btbn.n8.1.4-24-ge1b5b997de-linux-amd64-source` |
| `linux/arm64` | `ffmpeg-8.1.4-btbn.n8.1.4-24-ge1b5b997de-linux-arm64` | `ffmpeg-8.1.4-btbn.n8.1.4-24-ge1b5b997de-linux-arm64-source` |

## Publishing

Self-build publishing is defined in [`.github/workflows/build.yml`](.github/workflows/build.yml):

- a push to `main` that changes `pins/ffmpeg.pin` or `pins/libs.lock` starts a production build
- `workflow_dispatch` can force a rebuild; `reason` is required and is written to `BUILDINFO.json`

Non-dev publishing uses the GitHub environment named `release`. The repository owner configures that environment with a required reviewer and sets the GHCR packages to public visibility.

The BtbN mirror remains a manual `workflow_dispatch` on [`.github/workflows/mirror-btbn.yml`](.github/workflows/mirror-btbn.yml). Pull requests run lint and pin validation only.

Rebuild rules are in [`docs/rebuild-policy.md`](docs/rebuild-policy.md).

## Immutable tags

Published tags are immutable. A workflow run fails if the target tag already exists in GHCR, and tags are never overwritten.

`<tag>` and `<tag>-source` are one retention unit. See [`docs/retention.md`](docs/retention.md).

## Pin by digest

Consumers should pin by digest, not by tag:

```bash
docker pull ghcr.io/mrjoshuap-hq/ffmpeg-static@sha256:<digest>
```

Record the digest of both the binary image and its `-source` pair.

## Corresponding source

GPL corresponding source for a published binary is offered as the paired `<tag>-source` image on the same GHCR package. [`NOTICE`](NOTICE) records the pinned FFmpeg identity, library sources, and that paired source offer.

For the self-build, [`scripts/make_source_bundle.sh --self-build`](scripts/make_source_bundle.sh) assembles the GPG- and SHA-256-verified FFmpeg tarball, every SHA-256-verified library archive from `pins/libs.lock`, repository scripts, licenses, and `BUILDINFO.json`. The script fails closed if any source or checksum is missing.

The BtbN release `autobuild-2026-12-15-12-47` publishes binaries and checksums only. Complete corresponding source for every library linked into those mirrored binaries cannot currently be assembled deterministically, so the default BtbN mode of `scripts/make_source_bundle.sh` fails closed and the mirror workflow does not publish an unpaired binary image.

## License

The FFmpeg binaries produced or mirrored here are licensed under the GNU General Public License, version 3 or (at your option) any later version (`GPL-3.0-or-later`).

This repository's scripts and configuration are licensed under the GNU General Public License v3.0 (see [LICENSE](LICENSE)).

_AI disclosure: drafted by an AI agent (Grok Bot) for @mrjoshuap._
