# PrayBar 1.0.2

Prayer times in your Mac's menu bar. PrayBar shows the next prayer and the time left, or its clock time, and opens a timetable with the five prayers and sunrise when you click it. Times are calculated on your Mac with [Adhan Swift](https://github.com/batoulapps/adhan-swift).

Requires macOS 13 or later on an Apple Silicon Mac.

[Download for Mac](https://github.com/mo-shawa/PrayBar/releases/latest/download/PrayBar.dmg) · [Website](https://praybar.com) · [Release notes](https://github.com/mo-shawa/PrayBar/releases/latest)

## Install

Open the DMG, drag **PrayBar** to **Applications**, and open it. Allow location access, or enter coordinates and a time zone in Settings. Downloads are signed with Developer ID and notarized by Apple.

Choose **Settings → Check for Updates…** to open praybar.com in your default browser. To install a newer download, quit PrayBar and replace the app in Applications. Your preferences carry over.

## Using it

- The menu bar shows the next prayer and rounds the remaining time up to a minute, like `Asr · 1m` in the final minute. Settings can switch it to the prayer’s 24-hour clock time.
- Open the panel for the next event and its timetable. Sunrise marks the end of Fajr. For coordinates, the time zone and diagnostic messages, choose **Settings → Timetable details…**. Near the poles, an evening prayer can fall after civil midnight, or the following Fajr can fall before it. The highlighted event and countdown follow the actual instant. The open panel updates when the day or location changes.
- Choose from 12 calculation methods and two Asr conventions. The defaults are **Muslim World League** and **Standard Asr**. Hanafi gives a later Asr. PrayBar uses Adhan’s recommended high-latitude rule. Umm al-Qura adds 30 minutes to its usual 90-minute Isha interval in Ramadan, using the requested local day. Some polar dates have no timetable. If a calculated start already reaches its limit, such as Isha reaching the next Fajr, the menu explains the missing start. Other usable prayers keep their reminders.
- Start alerts and reminders 1–120 minutes beforehand (default 10) are optional and start off. The panel’s Notifications switch restores your last selection. Save in Settings to request notification permission. PrayBar requests the default notification sound. Set the style and sound in **System Settings → Notifications → PrayBar**.
- Launch at login is optional. Keep PrayBar running to replenish the plan through the following prayer day. macOS holds requests already scheduled when you quit. PrayBar skips elapsed requests when rebuilding. Sleep, Focus, notification permissions and macOS determine actual delivery.

## Location and offline reminders

Automatic mode checks at launch, on system or display wake, when the Mac’s time zone changes, when switching to Automatic or opening automatic Settings, when a reading reaches 24 hours, and on **Refresh Location**. A first fresh reading uses the Mac’s configured time zone. PrayBar uses the last confirmed coordinates and time zone for **both the menu and reminders** during a check, after a timeout, with Wi-Fi off, or if location permission is denied. An old reading or failure adds a warning. After a temporary failure PrayBar retries after about 30 seconds, then every five minutes while the Mac is awake, including with the display asleep. Disabled services or denied permission are rechecked every five minutes.

A changed system time zone suspends the previous timetable and its pending reminders until a fresh location arrives. If PrayBar measures a move of more than 2 km from the confirmed place and macOS still reports the old zone, the panel shows the time zone and asks for confirmation. Choose **Confirm** if the zone is correct, change it in **System Settings → Date & Time**, or enter the place and zone manually. PrayBar keeps checking while it waits. Elapsed time alone cannot confirm a zone. Less precise readings with overlapping accuracy estimates can require another reading. For a same-zone move while continuously awake, choose **Refresh Location**.

Version 1.0.1 saved coordinates without their time zone. On upgrade, PrayBar keeps previously scheduled reminders while it gets its first fresh reading. Until then it cannot show or extend a confirmed automatic timetable. To use it immediately offline, enter manual coordinates and a time zone in Settings.

Manual mode uses the location and zone you enter, such as `Asia/Amman`. Update them when you travel. Calculations and reminders work offline with a usable manual timetable or a confirmed automatic place. PrayBar has no account, analytics or network entitlement. macOS Location Services may use its own network connection. The website command opens your browser.

## Matching a mosque

Enter today’s **Begins** or **Adhan** times in 24-hour format. *Jama’ah* is the congregation time. You can also adjust an individual start by up to 30 minutes. These are fixed minute adjustments to the selected calculation and both kinds of alert. Check them when the printed timetable changes. If a clock change gives the same wall time two possible adjustments, use the minute stepper to choose one.

Each set belongs to its saved coordinates (within 2 km) and time zone. A different place starts with calculated times. Entering an adjustment there preserves the home set for your return. Automatic matching requires a reading received while Settings is open, at most 15 minutes old. When switching from Manual, save Automatic first and reopen Settings. If the place, calculation or day changes while typing, re-enter the affected field or choose **Discard** beside it. **Discard Mosque Edits** keeps saved offsets and lets you save unrelated settings.

Settings checks the reminder window before accepting offsets. Fajr must precede sunrise, and starts must stay in order, including Isha before the next Fajr. If seasonal changes later make a saved adjustment unsafe, the affected prayer uses its calculated start and the menu explains why. The other prayers continue on their own times.

## Performance

In a ten-minute countdown run on an M1 Pro with macOS 15.6.1, **v1.0** averaged about 0.01% CPU and used about 11.5 MiB with Settings closed. Version 1.0.2 has not been profiled. [Measurements and raw data](https://praybar.com/performance/)

To measure it yourself, leave PrayBar running with its menu closed, then:

```sh
mkdir -p build
xcrun clang -O2 scripts/profile-idle.c -o build/profile-idle
build/profile-idle $(pgrep -x PrayBar) 300 > run.csv
python3 scripts/summarize-idle.py run.csv
```

The sampler isn't part of the app. It reads PrayBar's process counters every five seconds and reports CPU, memory, wakeups and disk I/O.

## Building

Use Xcode 16 or later (Swift 6). Open `PrayBar.xcodeproj` and run the **PrayBar** scheme on **My Mac**, or from the command line:

```sh
swift test -c release --force-resolved-versions
xcodebuild -project PrayBar.xcodeproj -scheme PrayBar \
  -configuration Release -derivedDataPath build \
  -clonedSourcePackagesDirPath .build/xcode-packages \
  -onlyUsePackageVersionsFromResolvedFile build
open build/Build/Products/Release/PrayBar.app
```

Local builds are ad-hoc signed, so you don't need a paid developer account. macOS may ask for location permission again after a rebuild. Quit any installed copy before running your own.

Adhan is pinned to 1.5.0 in both package lockfiles. The XCTest suite covers prayer transitions, both sides of the date line, DST, high latitudes, mosque edits across all selectable methods, location recovery and the notification requests the app submits. Integration tests use isolated preferences and an in-memory notification center.

AppKit owns the menu bar item, timetable panel and details menu. The SwiftUI Settings window exists while open. A one-shot timer updates the countdown at minute boundaries or the clock display at prayer changes and midnight. A location expiry can bring the next update forward. Location checks time out after 30 seconds. One-shot timers handle retries. The display timer sleeps with the screen and still wakes for a day rollover or a location refresh while the Mac is awake.

## Releasing

Pushes and pull requests to `main` run the tests and build the app. To publish a release, push the next unused version tag from a tested commit on `main`:

```sh
git tag v1.0.2
git push origin v1.0.2
```

The tag sets the app's version. The release workflow signs and notarizes the app, checks it with Gatekeeper, builds the DMG and its checksum, and publishes the GitHub release. praybar.com always links to the latest `PrayBar.dmg`. Running the **Release** workflow by hand on `main` does a dry run without publishing, and published releases are never overwritten. A retry can replace assets on an unpublished draft.

The workflow uses a `release` environment, limited to `main` and `v*` tags, with these secrets: `SIGNING_CERTIFICATE_P12` (the password-protected Developer ID certificate, base64-encoded), `SIGNING_CERTIFICATE_PASSWORD`, `APPLE_ID` and `NOTARIZATION_PASSWORD`. Its variables are `APPLE_TEAM_ID` and `SIGNING_IDENTITY`. Pull request checks never get the signing secrets.

To release from your own Mac instead, store notarization credentials with `xcrun notarytool store-credentials PrayBarNotary`, run the tests, then run `scripts/release.sh VERSION BUILD_NUMBER` with `SIGNING_IDENTITY` and `APPLE_TEAM_ID` set. The verified DMG goes to `build/distribution/`, and the script won't overwrite an existing one. If notarization takes longer than the script's 45-minute wait, check the saved submission ID before running it again.

## License

[MIT](LICENSE), copyright © 2026 Mahmoud Shawa. Adhan Swift's MIT notice is in [Resources/Adhan-LICENSE.txt](Resources/Adhan-LICENSE.txt). Both are included in the app.
