# How PrayBar works

The details behind the short version in the [README](../README.md): what PrayBar shows, how it finds where you are, and how it lines up with your mosque.

## Installing and updating

Open the DMG, drag **PrayBar** to **Applications**, and open it. Allow location access, or enter coordinates and a time zone in Settings. Downloads are signed with Developer ID and notarized by Apple.

Choose **Settings → Check for Updates…** to open praybar.com in your default browser. To install a newer download, quit PrayBar and replace the app in Applications. Your preferences carry over.

## The menu bar and the panel

- The menu bar shows the next prayer and rounds the remaining time up to a minute, like `Asr · 1m` in the final minute. Settings can switch it to the prayer’s 24-hour clock time.
- Open the panel for the next event and its timetable. Sunrise marks the end of Fajr. For the saved timetable, coordinates, time zone and diagnostic messages, choose **Settings → Timetable details…**. Choose **Done** to return to your edits without saving them. Near the poles, an evening prayer can fall after civil midnight, or the following Fajr can fall before it. The highlighted event and countdown follow the actual instant. The open panel updates when the day or location changes.
- The place row under the timetable does one thing, named at its right: **Refresh**, **Try Again**, **Edit**, **Confirm** or **Use Here**. When location access is blocked it opens Location Services in System Settings, and a **Try Again** row appears below it. When notifications are blocked, a **Notification Settings…** row appears under the switch.
- Choose from 12 calculation methods and two Asr conventions. The defaults are **Muslim World League** and **Standard Asr**. Hanafi gives a later Asr. PrayBar uses Adhan’s recommended high-latitude rule. Umm al-Qura adds 30 minutes to its usual 90-minute Isha interval in Ramadan, using the requested local day. Some polar dates have no timetable. If a calculated start already reaches its limit, such as Isha reaching the next Fajr, the menu explains the missing start. Other usable prayers keep their reminders.
- Start alerts and reminders 1–120 minutes beforehand (default 10) are optional and start off. The panel’s Notifications switch restores your last selection. Save in Settings to request notification permission. PrayBar requests the default notification sound. Set the style and sound in **System Settings → Notifications → PrayBar**.
- Open at Login is optional. Keep PrayBar running to replenish the plan through the following prayer day. macOS holds requests already scheduled when you quit. PrayBar skips elapsed requests when rebuilding. Sleep, Focus, notification permissions and macOS determine actual delivery.

## Location, travel and offline reminders

Automatic mode checks at launch, on system or display wake, when the Mac’s time zone changes, when switching to Automatic or opening automatic Settings, when a reading reaches 24 hours, and on **Refresh Location**. A first fresh reading uses the Mac’s configured time zone. PrayBar uses the last confirmed coordinates and time zone for **both the menu and reminders** during a check, after a timeout, with Wi-Fi off, or if location permission is denied. An old reading or failure adds a warning. After a temporary failure PrayBar retries after about 30 seconds, then every five minutes while the Mac is awake, including with the display asleep. Disabled services or denied permission are rechecked every five minutes.

A changed system time zone suspends the previous timetable and its pending reminders until a fresh location arrives. If PrayBar measures a move of more than 2 km from the confirmed place and macOS still reports the old zone, the panel shows the time zone and asks for confirmation. Choose **Confirm** if the zone is correct, change it in **System Settings → Date & Time**, or enter the place and zone manually. PrayBar keeps checking while it waits. Elapsed time alone cannot confirm a zone. Less precise readings with overlapping accuracy estimates can require another reading. For a same-zone move while continuously awake, choose **Refresh Location**.

Manual mode uses the location and zone you enter, such as `Asia/Amman`. Update them when you travel. Calculations and reminders work offline with a usable manual timetable or a confirmed automatic place. PrayBar has no account, analytics or network entitlement. macOS Location Services may use its own network connection. The website command opens your browser.

## Matching a mosque

Enter today’s **Begins** or **Adhan** times in 24-hour format. *Jama’ah* is the congregation time. You can also adjust an individual start by up to 30 minutes. These are fixed minute adjustments to the selected calculation and both kinds of alert. Check them when the printed timetable changes. If a clock change gives the same wall time two possible adjustments, use the minute stepper to choose one.

Each set belongs to its saved coordinates (within 2 km) and time zone. A different place starts with calculated times. Entering an adjustment there preserves the home set for your return. Automatic matching requires a reading received while Settings is open, at most 15 minutes old. When switching from Manual, save Automatic first and reopen Settings. If the place, calculation or day changes while typing, re-enter the affected field or choose **Discard** beside it. **Discard Mosque Edits** keeps saved offsets and lets you save unrelated settings.

Settings checks the reminder window before accepting offsets. Fajr must precede sunrise, and starts must stay in order, including Isha before the next Fajr. If seasonal changes later make a saved adjustment unsafe, the affected prayer uses its calculated start and the menu explains why. The other prayers continue on their own times.

## Upgrading from 1.0.1

Version 1.0.1 saved coordinates without their time zone. On upgrade, PrayBar keeps previously scheduled reminders while it gets its first fresh reading. Until then it cannot show or extend a confirmed automatic timetable. To use it immediately offline, enter manual coordinates and a time zone in Settings.
