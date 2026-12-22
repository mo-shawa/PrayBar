# Building, measuring and releasing PrayBar

Notes for working on PrayBar itself. For what the app does, see the [README](../README.md).

## Building

Use Xcode 27 or later. The app and both bundled BarKit frameworks require macOS 27 or later on Apple silicon. The panel relies on expanded menu bar sessions introduced in macOS 27. Open `PrayBar.xcodeproj` and run the **PrayBar** scheme on **My Mac**, or from the command line:

```sh
swift test -c release --force-resolved-versions
xcodebuild -project PrayBar.xcodeproj -scheme PrayBar \
  -configuration Release -derivedDataPath build \
  -clonedSourcePackagesDirPath .build/xcode-packages \
  -onlyUsePackageVersionsFromResolvedFile build
open build/Build/Products/Release/PrayBar.app
```

Local builds are ad-hoc signed, so you don't need a paid developer account. macOS may ask for location permission again after a rebuild. Quit any installed copy before running your own.

The menu bar panel's shared parts come from BarKit, which is closed source and included prebuilt in `Frameworks/` (see `LICENSE`). You don't need anything else to build: Xcode links `Frameworks/BarKit.xcframework`, and the Swift package's tests also use `Frameworks/BarKitTesting.xcframework` for the family checks. The binaries contain no networking code. The maintainer replaces them from BarKit; don't edit or rebuild them here.

Adhan is pinned to 1.5.0 in both package lockfiles. The tests never put a window on screen: the panel opens on a simulated display. To look at every panel state in light and dark, run `PRAYBAR_RENDER_DIR=/some/folder swift test -c release --filter testReviewRenders`. The XCTest suite covers prayer transitions, both sides of the date line, DST, high latitudes, mosque edits across all selectable methods, location recovery and the notification requests the app submits. Integration tests use isolated preferences and an in-memory notification center.

BarKit supplies the AppKit status item and panel. PrayBar draws its six timetable rows inside the group. Timetable details opens as a sheet inside the SwiftUI Settings window. It reads the saved schedule while the form keeps any unsaved edits. A one-shot timer updates the countdown at minute boundaries or the clock display at prayer changes and midnight. A location expiry can bring the next update forward. Location checks time out after 30 seconds. One-shot timers handle retries. The display timer sleeps with the screen and still wakes for a day rollover or a location refresh while the Mac is awake.

## Measuring CPU and memory

The published numbers and method are at [praybar.com/performance](https://praybar.com/performance/). To measure it yourself, leave PrayBar running with its menu closed, then:

```sh
mkdir -p build
xcrun clang -O2 scripts/profile-idle.c -o build/profile-idle
build/profile-idle $(pgrep -x PrayBar) 300 > run.csv
python3 scripts/summarize-idle.py run.csv
```

The sampler isn't part of the app. The maintainer also measures each release with BarKit's measuring tool against `barmeasure-budget.json`; it opens the panel through the app's `--barkit-automation` hook, which does nothing unless the app is launched with that argument. It reads PrayBar's process counters every five seconds and reports CPU, memory, wakeups and disk I/O.

## Check timetables before release

After the release tests, use their compiled library and the historical timetables from the pinned Adhan checkout. These commands assume the default SwiftPM scratch directory. For a custom scratch path, replace `.build` in both commands that reference it.

```sh
out=.build/release
xcrun swiftc -I "$out" scripts/check-timetables.swift "$out/libPrayBarCore.a" -o "$out/check-timetables"
"$out/check-timetables" .build/checkouts/adhan-swift/Tests/Resources/Times
```

The check uses each city's method, Asr convention, time zone and reference tolerance (zero to two minutes). It checks the five prayers, sunrise, the alerts at each prayer and the ten-minute reminders. The references include historical adjustments. Match local expectations with a current timetable from the intended mosque and verify actual macOS delivery separately. The check never requests permission or schedules a live notification.

## Releasing

There are no GitHub checks: run `swift test -c release` before committing (AGENTS.md explains why). To publish a release, push the next unused version tag from a tested commit on `main`:

```sh
git tag v1.0.2
git push origin v1.0.2
```

The tag sets the app's version. The release workflow signs and notarizes the app, checks it with Gatekeeper, builds the DMG and its checksum, and publishes both files on the GitHub release. Running the **Release** workflow by hand on `main` does a dry run without publishing, and published releases are never overwritten. A retry can replace assets on an unpublished draft.

The workflow uses a `release` environment, limited to `main` and `v*` tags, with these secrets: `SIGNING_CERTIFICATE_P12` (the password-protected Developer ID certificate, base64-encoded), `SIGNING_CERTIFICATE_PASSWORD`, `APPLE_ID` and `NOTARIZATION_PASSWORD`. Its variables are `APPLE_TEAM_ID` and `SIGNING_IDENTITY`. Pull request checks never get the signing secrets.

The Release workflow needs GitHub's `xcode-27` machine, which wasn't picking up jobs in December 2026. If a tagged run isn't picked up within 15 minutes, release from your own Mac instead. To release from your own Mac, store notarization credentials with `xcrun notarytool store-credentials PrayBarNotary`, run the tests, then run `scripts/release.sh VERSION BUILD_NUMBER` with `SIGNING_IDENTITY` and `APPLE_TEAM_ID` set. The verified DMG goes to `build/distribution/`, and the script won't overwrite an existing one. If notarization takes longer than the script's 45-minute wait, check the saved submission ID before running it again.

`bar-release.json` describes the app to the maintainer's shared build script (part of BarKit, not public), which builds, signs and checks the app the same way for every app that uses BarKit. `scripts/release.sh`, `scripts/ci-signing.sh`, `scripts/package-dmg.sh` and `scripts/verify-release.sh` stay: the GitHub Release workflow and releases from your own Mac use them.
