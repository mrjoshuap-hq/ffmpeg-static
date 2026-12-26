# Paired retention and pruning

`<tag>` and `<tag>-source` are one published unit.

## Rules

- A binary tag and its `-source` pair are retained together. Neither image is deleted, pruned, or garbage-collected without the other.
- Do not delete a pair while either image is still referenced, or while the pair is among the last 3 published builds.
- This repository has no automated pruning job. Any deletion is a manual action on an exact list of pairs.
- [`scripts/check_pairs.sh`](../scripts/check_pairs.sh) is a dry-run report only. It lists binary tags whose `-source` pair is missing and `-source` tags whose binary is missing. It never deletes, retags, or otherwise mutates GHCR.

## Manual deletion

If a pair must be removed:

1. Run `scripts/check_pairs.sh` and confirm the current pair set.
2. Confirm neither tag is referenced and the pair is outside the last 3 builds.
3. Delete both tags of that pair, and only those tags, from an exact written list.

Do not delete a binary tag while leaving its `-source` tag, or the reverse.
