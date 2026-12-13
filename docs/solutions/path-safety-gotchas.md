# Path-safety gotchas when deciding what to trash

**Date**: 2026-10-11

## The problem
appclean decides from raw paths whether an item may move to Trash. Three things went wrong or nearly did:
1. `URL.standardizedFileURL` turned `/private/var/...` into `/var/...`, so path checks and fixtures disagreed.
2. The app bundle counted as high-confidence evidence wherever it lived, so `~/Library/Caches/Foo.app` got approved.
3. Leftovers were matched against the app's self-declared `CFBundleIdentifier`. A second copy with the same ID would have lost its data too.

## The solution / decision
- Work on raw path strings. lstat every component; never resolve or standardize (`PathValidator.check`).
- Test fixtures call `realpath` on the temp dir so paths look the same as they do in production.
- App-bundle evidence only counts under an `.applications` root. Leftovers are blocked when the app isn't in an Applications folder, or when another bundle there has the same ID (`AppLocator.otherInstalls`).
- The duplicate check is limited to the Applications folders, not the whole disk. Spotify keeps an updater copy of itself in `~/Library/Application Support/Spotify/.../Update/temp/Spotify.app`, and a disk-wide check would block every Spotify cleanup.
- `SafetyPolicy.evaluate(duplicates:)` has no default value, so a caller can't forget it and fail open.
- Audit-log append failure is fatal and stops before the next target. `prepare()` opens the log for writing, which catches read-only files and directories.
- When testing that a changed file is detected (identity mismatch), move the original away instead of deleting it. Otherwise the inode can be reused and the test passes by luck.

## Why it wasn't obvious
- Every test passed while bugs 2 and 3 were present. The assertions only checked `blockReason != nil`, not *which* reason, so a target blocked for the wrong reason still passed.
- The symlink check was catching the "swap" test, so the dev/ino check was never actually exercised.

## Pointers
- Sources/AppCleanCore/PathValidator.swift, SafetyPolicy.swift, AppLocator.swift (`otherInstalls`), Remover.swift
- Tests/AppCleanCoreTests/SafetyTests.swift, RemoverTests.swift
