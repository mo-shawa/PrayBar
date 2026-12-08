# PrayBar

Prayer times in your Mac's menu bar.

<p align="center">
  <img src="docs/images/panel.png" width="350" alt="PrayBar open under the Mac menu bar: Fajr in 4 hours 32 minutes, and the day's times for Fajr, Sunrise, Dhuhr, Asr, Maghrib and Isha">
</p>

PrayBar keeps your next prayer and the time left in the menu bar, where you'll see it, and otherwise stays out of your way. Click it for the day's timetable.

**Download coming soon** at [praybar.com](https://praybar.com).

## What it does

- Shows the next prayer and the time left, like `Asr · 43m`, or the prayer's clock time if you prefer.
- Opens a panel with the five prayers and sunrise for today, and the place they're for.
- Reminds you at prayer time, a few minutes before, or both. Reminders are optional and start off.
- Finds where you are on its own, or uses a place you type in, and keeps up when you travel to another time zone.
- Lines up with your mosque: nudge any start time by a few minutes, or type in today's printed times.
- Offers 12 calculation methods and Standard or Hanafi Asr. It starts on Muslim World League with Standard Asr.

## Private, and it works offline

Times are worked out on your Mac with [Adhan](https://github.com/batoulapps/adhan-swift), so PrayBar works without an internet connection. It has no account and no analytics, and the app isn't allowed to use the network at all. macOS's own Location Services may go online to find you if you let it.

It's light, too. Measured over ten minutes on an M1 Pro, version 1.0 averaged about 0.01% CPU and 11.5 MiB of memory. [How that was measured](https://praybar.com/performance/).

PrayBar needs macOS 13 or later on an Apple Silicon Mac.

## More detail

- [How PrayBar works](docs/how-it-works.md): installing, location and travel, reminders, matching a mosque, and the edge cases near the poles.
- [Building, measuring and releasing](docs/maintaining.md): build it yourself in Xcode 27 or later (no paid developer account needed), run the tests, and see how releases are made. The panel's shared parts come from BarKit, a closed-source package included prebuilt in `Frameworks/`, so a clone builds on its own.

## License

PrayBar's source is [MIT](LICENSE), copyright © 2026 Mahmoud Shawa. The prebuilt BarKit binaries in `Frameworks/` are not: they are closed source, by the same author, and may be redistributed unmodified as part of PrayBar or software built from it ([LICENSE](LICENSE) has the terms). Adhan Swift's MIT notice is in [Resources/Adhan-LICENSE.txt](Resources/Adhan-LICENSE.txt). Both licence files ship inside the app.
