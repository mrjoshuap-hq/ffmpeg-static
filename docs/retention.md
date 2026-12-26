# Paired retention and pruning

`<tag>` and `<tag>-source` are one published unit. A production GitHub Release `ffmpeg-<version>-build<N>` and its tarball assets belong to the same build unit as the matching Linux GHCR pairs.

## Rules

- A binary tag and its `-source` pair are retained together. Neither image is deleted, pruned, or garbage-collected without the other.
- The GitHub Release for that build, including the six cross-OS tarballs and `SHA256SUMS`, is retained with those GHCR pairs.
- Do not delete a pair or its GitHub Release while either image or any release asset is still referenced, or while the build is among the last 3 published builds.
- This repository has no automated pruning job. Any deletion is a manual maintainer action on an exact list of pairs and releases, never while referenced.
- [`scripts/check_pairs.sh`](../scripts/check_pairs.sh) is a dry-run report only. It lists binary tags whose `-source` pair is missing and `-source` tags whose binary is missing. It never deletes, retags, or otherwise mutates GHCR.
- Production workflow runs create a **draft** GitHub Release only. Publishing that draft, and deleting a published release, stay manual maintainer actions.

## Manual deletion

If a pair must be removed:

1. Run `scripts/check_pairs.sh` and confirm the current pair set.
2. Confirm neither tag is referenced and the pair is outside the last 3 builds.
3. Confirm the matching GitHub Release and its tarball assets are not referenced.
4. Delete both tags of that pair, and only those tags, from an exact written list. Delete the matching GitHub Release only from that same exact list.

Do not delete a binary tag while leaving its `-source` tag, or the reverse. Do not delete a GitHub Release while leaving its GHCR pairs, or the reverse, unless a maintainer has written that exact exception.
