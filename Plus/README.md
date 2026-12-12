# Plus Layer

This directory is the downstream patch stack that adds the Sharklatan
tweak runtime on top of LiveContainerPlus. The working branch
(`agent/upstream-and-own-feed`) remains the integration branch; upstream
syncs are applied to it, and this layer is re-applied on top.

## Contents

- `patches/` — one patch per functional commit, in order. Generated from
  the proven experimental commits (T1..T9). Temporary workflow-debug
  commits are excluded.
- `apply-plus.sh` — applies the patch stack to a target worktree.

## Apply

```bash
bash Plus/apply-plus.sh <target-worktree>
```

On upstream sync:
1. Merge/rebase upstream into the integration branch as before.
2. If a hunk conflicts, only that patch needs attention — each patch is a
   single feature (see filenames).
3. Rebuild. Never edit upstream files directly outside the patches in
   `patches/` without regenerating them.

## Functional patches

- T1/T2: rewrite rootful CydiaSubstrate load commands on tweak import.
- T3/T4: harden extract() and import .deb tweaks (preserve whole packages).
- T5/T7: dpkg dependency resolver + dependency status in UI.
- T6: recursively sign nested Mach-O inside tweak frameworks.
- UTI: declare .deb in Info.plist for the file picker.
- FAT guard: skip 32-bit slices when adding RPATH (errSecCSBadObjectFormat).
- T8/T9: preserve tweak packages; extract tweaks from an installed app
  (context menu), with folder-conflict handling, patching and signing.
- Substrate resolution: relative @loader_path reference + one shared
  CydiaSubstrate copy in the Tweaks root; first RPATH overwritten in place.
- dontInject fix: clear dontInjectTweakLoader/dontLoadTweakLoader when
  extracting tweaks to an app folder (pre-tweaked apps inherit YES).
- Bundle redirector: map /Library/... and /var/jb/Library/... lookups
  (NSBundle + NSFileManager) into the assigned Tweaks folder.

## Invariants

- Never copy CydiaSubstrate into each guest app.
- Never revoke signing certificates (signer runs with Error behaviour).
- The upstream source, SideStorePlus and the official feed stay untouched
  by this layer.

See `REFACTORIZATION.md` in this directory for the full
target architecture and migration sequence.
