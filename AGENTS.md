## Product stage

```yaml
production_use_confirmed: false
```

Commit new product work directly on `main` while production use is unconfirmed.

## No GitHub checks, on purpose

There's no Checks workflow on GitHub; it was removed on 7 Dec 2026, so don't add it back. The app needs the macOS 27 SDK (Xcode 27) to build, because the panel uses `NSStatusItemExpandedInterfaceDelegate`. GitHub's standard Mac machines only have Xcode 26, and its `xcode-27` machine never picked up a job: two runs in a row waited 15 minutes and failed with "The job was not acquired by Runner". Don't make it build on Xcode 26 by compiling the macOS 27 code out either, because a release built that way would ship without it.

- Run `swift test -c release` on this Mac before committing. That's the only test gate.
- Release from this Mac with `scripts/release.sh` (see `docs/maintaining.md`). The Release workflow still points at `xcode-27` and only runs on a version tag. If GitHub doesn't pick up its job within 15 minutes, use the script.
- To bring checks back, first confirm a run on `xcode-27` actually starts.
