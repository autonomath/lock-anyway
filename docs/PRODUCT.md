# Product And Naming

## Product Name

Recommended public name: **Lock Anyway**

Tagline: **Apps can keep your Mac awake. Not unlocked.**

One-line description:

> Lock Anyway locks your Mac after real keyboard and mouse inactivity, even when media, remote desktop, or a single misbehaving process keeps the display awake.

## Why This Name

The research found nearby categories, but no exact consumer-friendly match:

- Keep-awake tools such as Amphetamine, Caffeine, Lungo, and KeepingYouAwake solve the opposite problem.
- Break reminder apps have the warning/snooze overlay pattern, but they do not lock the Mac after true idle time.
- Proximity lock apps use Bluetooth, iPhone, Apple Watch, or camera signals rather than real HID idle time.
- Admin scripts can enforce idle lock, but they are not approachable for normal Mac users.

The first naming pass over-emphasized the countdown grace period. The real missing piece is stricter:

> Another process can keep the Mac awake, but it should not keep the user session unlocked.

**Lock Anyway** captures that promise directly. YouTube, RustDesk, a download helper, or a buggy process can block display sleep; the Mac locks anyway.

## Bundle Identity

The public app ships as:

- Display app: `Lock Anyway.app`
- Bundle id: `com.user.IdleLock`
- Executable: `IdleLock`
- LaunchAgent: `com.user.idle-lock`
- Log file: `~/Library/Logs/LockAnyway.log`, which moves to `LockAnyway.log.1` at 5 MB

Keep the installed app at `/Applications/Lock Anyway.app`. macOS Accessibility permission is sensitive to bundle identity, signing, and app path.

## Product Promise

Lock Anyway should be understandable to a normal Mac user:

- Set how long the Mac may be idle.
- See a clear countdown before lock.
- Press a button or number key to add time.
- Disable locking from the popup when the Mac should stay unlocked until resumed.
- Move the mouse, press a key, or click the dimmed background to cancel.
- Let media, downloads, and remote desktop keep running while the local session locks.
- Stop one awake-keeping process from leaving the Mac unlocked all day.
- Lock sooner when trusted devices or networks are gone, without ever locking while someone types.

Extra feature: low-battery alerts at 10%, 5%, and 2%. The 10% alert is a corner card; 5% and 2% dim the screen like the countdown and play the macOS alert sound. Each alert closes when the Mac is plugged in, and Preferences has one switch to turn them off.

Away mode: off by default. The user trusts paired accessories such as AirPods, nearby devices such as an iPhone or Apple Watch, item trackers such as an AirTag or SmartTag, or networks recognized by their router. When every trusted device is gone (or any one of them, if the user chooses that), or the Mac leaves every trusted network, the idle delay drops to 30 seconds with a 10-second countdown. Keyboard and mouse idle time still decides when to lock. A corner card names what went missing, the away countdown leads with the same reason, and both offer Pause Away Mode. Unlocking the Mac while the device still reads as missing pauses away mode until it is back, but only while the Mac is in use. After 1 minute without keyboard or mouse use, away mode applies again, so walking away still locks the Mac.

Item trackers: tags broadcast nothing that names their owner and change their Bluetooth identity every 15 minutes, so Lock Anyway follows the tag the user picks from one identity to the next, and after the user comes back accepts the tag that arrives with them. With several tags of one kind nearby, that matching drifts to the wrong tag, so whenever the followed identity is not clearly inside the range edge (5 dB stronger than it), any tag of that kind that is counts as the trusted one. A wrong pick can only keep the normal delay; a missed one would lock a user who is at the desk. It never connects to a tag. Each tag's range editor sets how long it may go without a report, from 1:30 to 10 minutes. By default, a Find My item counts as gone 90 seconds after its last report; a SmartTag, which reports far less often, after 260 seconds.

Range: each trusted Bluetooth device or tag has an edge in dBm. It counts as nearby at that signal strength or stronger, and once out of range must read 5 dB stronger to count as nearby again. Devices transmit at different strengths, so the same distance reads differently for each; the user sets the exact edge from -100 to -30 dBm with a slider or 1 dB steps, or holds the device where nearby should end and clicks Set Edge Here, which uses its live signal. Presets remain as shortcuts: Desk (-55 dBm, about 90 cm for a typical device), Near (-60, 1.4 m), Normal (-70, 3.6 m), and Far (-80, 9 m). The editor shows the device's current signal against the edge, and selecting a trusted item in the signal radar draws its own edge as a dashed ring.

Adding: devices and tags can be added from any distance. Add… opens the same edge controls before adding, starting at Normal, or 5 dB below the device's current signal when it already reads weaker, so a device added from across the room starts out nearby. A tag weaker than -55 dBm gets a note that other people's tags look the same. Add Device shows paired accessories, nearby devices, and item trackers one list at a time with a count on each and a name filter, and trusted entries offer Remove there.

Names: a device is shown by what it is, with the name it broadcasts underneath, because broadcast names are often codes or a person's name for the device. Apple model codes read as products from the list macOS keeps for Finder (iPhone16,2 is iPhone 15 Pro Max), with the product family for codes too new for that list. A few makers' codes read as products too (GVH5083 is Govee H5083, S39 B4BE LE is a Sonos speaker, TV tags and GoPro serials are dropped), and a code-only name from a known maker reads as that maker's device. The stored name stays as broadcast, because Lock Anyway uses it to find a phone again after its Bluetooth address changes. Away reasons use the product, such as "iPhone 15 Pro Max out of range".

Signal radar: a window that places trusted devices and networks, tags, other nearby Bluetooth devices, and nearby Wi-Fi networks around the Mac. Bluetooth gives no direction, so each kind gets its own color and slice of the circle, and distance from the center is estimated from signal strength, with rings at the Desk, Near, Normal, and Far ranges. With a filter on, the kinds shown share the whole circle. Untrusted items beyond the Far ring are drawn faded, so a tag across the street doesn't compete with devices on the desk. The list beside the radar is one list: trusted items first, then everything else nearest first, whatever its kind. It re-sorts at most every 10 seconds and never while the pointer is over it, so rows don't jump as readings wobble. Clicking a row selects it in place; clicking a dot, even an unnamed one, brings its row into view. Trusted items carry a status ring: green while nearby, red once away mode counts them as gone, gray while still checking. A trusted tag's ring empties between reports, and its label and row say how long ago it last reported, such as heard 12 s ago, turning red once it has been quiet past 1:30 (AirTag) or 4:20 (SmartTag). Each row's signal line leads with signal strength and distance and wraps instead of being cut off. Nearby devices and tags offer Add…, and trusted devices and networks offer Remove, in the list and on a right-click of a dot. Wi-Fi networks come from the list macOS already keeps; their names appear only when Location is allowed, and the radar never asks for it. Dragging a selected trusted device's dashed ring sets its range. The radar opens from Signal Radar in the menu bar menu (⌘R while the menu is open), from the Signal Radar card at the top of the Away tab, which shows a small live radar of the trusted devices, from the Radar button on the General tab, and from Add Device. It scans only while it is open; the small radar uses the readings away mode already takes.

## Non-Goals

- It is not a keep-awake app.
- It is not a break reminder app.
- A trusted device or network only changes how fast an idle Mac locks; it never locks a Mac that is in use.
- It is not an MDM/compliance dashboard.
- It does not auto-pause for fullscreen video by default.

## UI Copy

Countdown copy:

> Locking in 30 seconds. Move mouse or press any key to stay unlocked.

Away countdown copy:

> AirPods Pro disconnected. Move mouse or press any key to stay unlocked, or choose extra time.

Menu bar menu: the top says what Lock Anyway is doing and the delay that applies right now, next to a colored icon: On (away mode off), You're here, You're away, Looking for your devices, Away mode paused, Paused, Locking in 12 sec, or Needs Accessibility permission.

> You're away
> Locks after 30 sec of inactivity

Pause for (or Resume Locking), Lock after: 10 min, and Lock Now sit right under it. The Away Mode section has its own switch, the rule in one line, and a row for each trusted device and network. Each row's circle is green while it is nearby, yellow while it is out of range and counting down, orange once it is gone, and gray while still checking or while away mode is off. The row gives the signal and, for tags, how long ago they last reported. While away, a Pause Until This Mac Locks button sits under the rows. Away delay, Signal Radar, and Away Settings follow the section.

> Locks after 30 sec of inactivity once both are gone
>
> SmartTag: Nearby −58 dBm · heard 12 s ago
>
> AirPods Pro: Gone · Not connected

Menu line counting today's automatic locks unlocked within 5 seconds, a sign the user was still at the Mac:

> Locked while you were here today: 2 (no activity 1, AirPods Pro disconnected 1)

Add-time buttons:

- `1  15 minutes`
- `2  30 minutes`
- `3  1 hour`
- `4  2 hours`

Popup action:

- `Disable Locking`

Accessibility copy:

> Lock Anyway needs Accessibility permission only if both direct host-lock methods are unavailable and it must use the macOS Lock Screen shortcut as a last resort.
