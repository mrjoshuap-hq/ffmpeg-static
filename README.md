# ffmpeg-static

Custom static builds of FFmpeg (GPLv3) for `linux/amd64` and `linux/arm64`, published as immutable binary-only and paired corresponding-source container images to GHCR.

## What this repository builds

This repository currently mirrors one pinned, dated BtbN FFmpeg 8.1.4 GPL build and is set up to publish, for each architecture:

- a binary-only image tagged `<tag>`
- a paired corresponding-source image tagged `<tag>-source`

Images are published to `ghcr.io/mrjoshuap-hq/ffmpeg-static`.

The current pin is BtbN release `autobuild-2026-12-15-12-47`, FFmpeg build `n8.1.4-24-ge1b5b997de`. See [`pins/btbn-mirror.pin`](pins/btbn-mirror.pin). Floating names such as `latest` are never used as source pins or as published image tags.

| Architecture | Binary tag | Corresponding-source tag |
| --- | --- | --- |
| `linux/amd64` | `ffmpeg-8.1.4-btbn.n8.1.4-24-ge1b5b997de-linux-amd64` | `ffmpeg-8.1.4-btbn.n8.1.4-24-ge1b5b997de-linux-amd64-source` |
| `linux/arm64` | `ffmpeg-8.1.4-btbn.n8.1.4-24-ge1b5b997de-linux-arm64` | `ffmpeg-8.1.4-btbn.n8.1.4-24-ge1b5b997de-linux-arm64-source` |

Each binary image is a `FROM scratch` payload containing `ffmpeg`, `ffprobe`, `ffplay` when present, `SHA256SUMS`, `BUILDINFO.json`, `LICENSE`, and `NOTICE`.

Publishing is manual (`workflow_dispatch` on [`.github/workflows/mirror-btbn.yml`](.github/workflows/mirror-btbn.yml)). Pull requests run lint and pin validation only.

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

GPL corresponding source for a published binary is offered as the paired `<tag>-source` image on the same GHCR package. [`NOTICE`](NOTICE) records the pinned FFmpeg identity, BtbN tarball URLs and SHA-256 checksums, bundled libraries, and that paired source offer.

The BtbN release `autobuild-2026-12-15-12-47` publishes binaries and checksums only. Complete corresponding source for every library linked into those binaries cannot currently be assembled deterministically, so [`scripts/make_source_bundle.sh`](scripts/make_source_bundle.sh) fails closed and the mirror workflow does not publish an unpaired binary image.

## License

The mirrored FFmpeg binaries are licensed under the GNU General Public License, version 3 or (at your option) any later version (`GPL-3.0-or-later`).

This repository's scripts and configuration are licensed under the GNU General Public License v3.0 (see [LICENSE](LICENSE)).

_AI disclosure: drafted by an AI agent (Grok Bot) for @mrjoshuap._
