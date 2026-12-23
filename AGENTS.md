## Product stage

```yaml
production_use_confirmed: false
```

Commit new product work directly on `main` while production use is unconfirmed.

## No GitHub checks, on purpose

There's no Checks workflow on GitHub; it was removed on 7 Dec 2026, so don't add it back. The app needs the macOS 27 SDK (Xcode 27) to build, because the panel (BarKit, below) uses `NSStatusItemExpandedInterfaceDelegate` and its interface was written by Xcode 27's Swift. GitHub's standard Mac machines only have Xcode 26, and its `xcode-27` machine never picked up a job: two runs in a row waited 15 minutes and failed with "The job was not acquired by Runner". Don't make it build on Xcode 26 by compiling the macOS 27 code out either, because a release built that way would ship without it.

- Run `swift test -c release` on this Mac before committing. That's the only test gate.
- Release from this Mac with `scripts/release.sh` (see `docs/maintaining.md`). The Release workflow still points at `xcode-27` and only runs on a version tag. If GitHub doesn't pick up its job within 15 minutes, use the script.
- To bring checks back, first confirm a run on `xcode-27` actually starts.

## Shared parts come from BarKit

The dropdown panel (its glass, placement under the menu bar item, open and close motion, dismissal, keyboard, the macOS 27 status item session and the `--barkit-automation` hook), the header, rows, the switch row, dividers, the grouped card background, the status item and open at login come from BarKit, a closed-source package by the same author (December 2026). It is in this repo only as prebuilt binaries:

- `Frameworks/BarKit.xcframework`: linked into the app. The Xcode project links the file directly (not through the package product) so Xcode doesn't embed an empty copy of the static framework.
- `Frameworks/BarKitTesting.xcframework`: the family checks (`BarFamilyChecks`), offscreen renders (`BarSnapshot`) and `BarOffscreen`, for the test target only. Never link it into the app.

Never rebuild one of these parts here or copy its behaviour, even to change a detail; a change happens in BarKit and arrives as new binaries. Replace both xcframeworks together, in a commit that names the BarKit revision (`CFBundleVersion` in each framework's `Info.plist`). They are static, built with library evolution: Xcode 27 or any later Xcode can build against them, and switches over BarKit enums need `@unknown default`.

PrayBar keeps what is its own: the vertical timetable, inline countdown, sunrise boundary and day marks (`App/Panel/PrayerCard.swift`); the page's rows and wording (`App/Panel/PrayerPanel.swift`); all prayer-time logic, notifications, location, and the SwiftUI Settings window.

Deliberate choices that look like things to "fix":
- **No music, in the app or in anything made for it (films, ads, the site).** The majority view in Islam is that music isn't permissible, so a prayer app shouldn't come with any. Use real-world sounds or an unaccompanied voice instead.
- **No updater, no networking.** The app has no network entitlement, and its BarKit binary is built without BarKit's updater, so there is no networking code to call. **Settings → Check for Updates…** opens praybar.com. Don't add a network entitlement or an update check.
- **One row, one action.** The place row names its action at its trailing edge (`valueIsAction`, so a long place name gives way to it); a second action is its own row (**Try Again** while location is blocked, **Notification Settings…** while notifications are blocked). No link-coloured inline buttons.
- **The family's glass, with no tint of PrayBar's own.** The neutral tint PrayBar once drew for contrast on vivid wallpapers is gone with the rest of its panel.
- **The status item has no autosave name.** PrayBar never named it, so macOS keeps its place under its default name, "Item-0"; naming it without BarKit's `carryingPlaceFrom: ["Item-0"]` would lose the place a person gave it (DarkBar's icon went to the hidden overflow that way, December 2026).
- **Tests never write real preferences.** They use `BarMemoryDefaults` from BarKitTesting; a test fails if any test makes a real `UserDefaults` suite, since each one left a plist in ~/Library/Preferences.
- **Tests never put a window on screen.** Panels open on a simulated display (`BarOffscreen`), and `AppController.offscreen()` builds the Settings window without showing it or activating the test runner. Keep new tests that way.
- **`barmeasure-budget.json`** holds the family's default budgets. The published figures (about 0.01% CPU and 11.5 MiB) came from another method and the app before BarKit; re-measure the installed build before tightening them.
