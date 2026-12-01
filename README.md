# PrayBar

Prayer times in your Mac's menu bar. PrayBar shows the next prayer and the time left, or its clock time, and shows the day's five prayers and Sunrise when you click it. Times are calculated on your Mac with [Adhan Swift](https://github.com/batoulapps/adhan-swift).

Requires macOS 13 or later on an Apple Silicon Mac.

[Download for Mac](https://github.com/mo-shawa/PrayBar/releases/latest/download/PrayBar.dmg) · [Website](https://praybar.com) · [Release notes](https://github.com/mo-shawa/PrayBar/releases/latest)

## Install

Open the DMG, drag **PrayBar** to **Applications**, and open it. Allow location access, or enter coordinates and a time zone in Settings. Downloads are signed with Developer ID and notarized by Apple.

To update, quit PrayBar and replace the app in Applications. Your settings are kept. **Check for Updates…** opens praybar.com in your browser, where you can download the latest version.

## Using it

- The menu bar shows the next prayer and the minutes left, like `Asr · 42m`. The countdown rounds up until the prayer starts. Settings can switch it to the prayer's time instead.
- Click it for the six-stop timetable. Between Fajr and Sunrise the panel and menu bar count down to the end of Fajr. After Isha the panel shows tomorrow’s timetable. Sunrise has no notification. Settings contains the full location and calculation details and **Check for Updates…**.
- The defaults are **Muslim World League** and **Standard Asr** (Shafi, Maliki, Hanbali). Pick the method and Asr you follow in Settings; Hanafi Asr is there too.
- With automatic location, PrayBar follows your Mac's time zone. With a manual location, choose a time zone such as `Asia/Amman` or `America/Toronto`.
- Notifications at prayer time and reminders before it (10 minutes by default) are both optional and start off. Choose banners or alerts, and the sound, in **System Settings → Notifications → PrayBar**. Focus and sleep can affect delivery.
- Launch at login is optional. PrayBar tops up scheduled notifications at midnight while the display is awake and on wake. Keep it open if you rely on reminders.

If PrayBar can't work out your prayer times, the menu bar says so. At high latitudes, check a local timetable. Umm al-Qura can put Isha after the following sunrise in Tromsø and Bodø, or after the next Fajr in Akureyri. The Tehran method can tie Maghrib and Isha in Helsinki and make the day unavailable. Across the date line, Apia and Kiritimati can show a neighbouring day's timetable.

## Privacy and offline use

PrayBar has no account, server, analytics or network entitlement. Calculations and reminders work offline with a manual location or a confirmed automatic location in the Mac's time zone. Settings and location stay on your Mac. **Check for Updates…** uses your browser's connection.

macOS Location Services finds your approximate position and may use the network. PrayBar checks at launch, when you save automatic Settings or choose **Refresh Location**, and after a time-zone change. At an ordinary wake it checks if the saved position is missing, at least a day old, dated more than a minute ahead of the Mac, or a time-zone check was deferred.

A failed check keeps a confirmed location while the Mac's zone matches. After a zone change, the former timetable disappears and PrayBar asks macOS to withdraw its reminders. Times return as soon as macOS supplies a location or the recorded zone returns. An old-place reminder already coming due can still sound during the change. Retries follow failed checks by about 1, 2, 5, then 15 minutes while the Mac is awake. If PrayBar can't use your location, turn on Location Services for PrayBar in **System Settings → Privacy & Security** and choose **Refresh Location**, or enter a location in Settings. Use **Refresh Location** after a same-zone trip. In manual mode, update your coordinates and time zone yourself when you travel.

On the first launch after upgrading from v1.0.1, PrayBar keeps using the saved coordinates and takes the Mac's time zone as their starting zone. The saved timetable and reminder settings stay active offline. If you travelled before upgrading and PrayBar still shows the old place, choose **Refresh Location** or enter your current coordinates in Settings.

## Performance

PrayBar v1.0 averaged about 0.01% CPU while idle and used about 11.5 MiB of memory until Settings was opened. See the measurements and raw data at [praybar.com/performance](https://praybar.com/performance/).

To measure it yourself, leave PrayBar running with its panel closed, then:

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

Adhan is pinned to 1.5.0 in both `Package.resolved` files. Tests cover prayer transitions, midnight and tomorrow's Fajr, DST, travel and time-zone changes, settings migration, unavailable calculations, location failures and cancellation, notification scheduling, and timers.

AppKit runs the menu bar item and timetable panel. The SwiftUI Settings window exists only while it's open. One timer drives the display or the retry after a zone change. In countdown mode, the display timer fires about once a minute. With the panel closed in clock mode, it fires at the next stop or midnight. macOS schedules and delivers alerts, including those already queued when you quit. The app is sandboxed with the location entitlement and uses the system notification sound.

## Releasing

Pushes and pull requests to `main` run the tests and build the app. To publish a release, push the next unused version tag from a tested commit on `main`:

```sh
git tag v1.0.2
git push origin v1.0.2
```

The tag sets the app's version. The release workflow signs and notarizes the app, checks it with Gatekeeper, builds the DMG and its checksum, and publishes the GitHub release. praybar.com links to the latest `PrayBar.dmg`. Running the **Release** workflow by hand on `main` does a dry run without publishing. Published releases are protected, and a retry can replace draft assets.

The workflow uses a `release` environment, limited to `main` and `v*` tags, with these secrets: `SIGNING_CERTIFICATE_P12` (the password-protected Developer ID certificate, base64-encoded), `SIGNING_CERTIFICATE_PASSWORD`, `APPLE_ID` and `NOTARIZATION_PASSWORD`. Its variables are `APPLE_TEAM_ID` and `SIGNING_IDENTITY`. Pull request checks never get the signing secrets.

To release from your own Mac instead, store notarization credentials with `xcrun notarytool store-credentials PrayBarNotary`, run the tests, then run `scripts/release.sh VERSION BUILD_NUMBER` with `SIGNING_IDENTITY` and `APPLE_TEAM_ID` set. The verified DMG goes to `build/distribution/`, and the script won't overwrite an existing one. If notarization takes longer than the script's 45-minute wait, check the saved submission ID before running it again.

## License

[MIT](LICENSE), copyright © 2026 Mahmoud Shawa. Adhan Swift's MIT notice is in [Resources/Adhan-LICENSE.txt](Resources/Adhan-LICENSE.txt). Both are included in the app.
