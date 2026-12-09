<p align="center">
  <img src="docs/assets/app-icon.png" width="112" alt="Lock Anyway app icon">
</p>

<h1 align="center">Lock Anyway</h1>

<p align="center"><strong>Apps can keep your Mac awake. Not unlocked.</strong></p>

<p align="center">
  Lock Anyway is a native macOS menu-bar utility that locks your Mac after real keyboard and mouse inactivity—even when media, remote access, or another process keeps the display awake.
</p>

<p align="center">
  <a href="https://autonomath.github.io/lock-anyway/"><strong>Website</strong></a>
  ·
  <a href="https://github.com/autonomath/lock-anyway/releases/latest/download/LockAnyway.dmg"><strong>Download for Mac</strong></a>
  ·
  <a href="https://autonomath.github.io/lock-anyway/support/"><strong>Support</strong></a>
</p>

![Lock Anyway countdown warning](docs/screenshots/countdown.png)

## Install

Lock Anyway is free, Apple-notarized, and currently supports Apple-silicon Macs running macOS 13 or later.

1. [Download LockAnyway.dmg](https://github.com/autonomath/lock-anyway/releases/latest/download/LockAnyway.dmg).
2. Open the DMG and drag **Lock Anyway.app** to Applications.
3. Eject the DMG and open Lock Anyway from Applications.
4. On older or unsupported systems, macOS may ask for Accessibility permission for the last-resort Lock Screen shortcut.

No Terminal, account, or installer package is required.

### Updating from Idle Lock

Quit the old **Idle Lock** menu-bar app and remove `Idle Lock.app` from Applications before installing Lock Anyway. Because the application path changed, macOS may ask for Accessibility permission again.

## What It Does

- Reads the macOS HID idle-time counter without recording keys or clicks.
- Shows a clear countdown before locking.
- Cancels immediately when local keyboard or mouse activity resumes.
- Lets you add 15 minutes, 30 minutes, one hour, or two hours.
- Lets you pause briefly or until manually resumed.
- Opens the native macOS Lock Screen when the timer expires.
- Locks sooner when you step away: trust your headphones, iPhone, Apple Watch, AirTag, SmartTag, or home network, and the delay drops to 30 seconds while they're gone.
- Shows from the menu bar whether you count as here or away, the delay in effect right now, and whether each trusted device is nearby, with a switch for away mode.
- Colors the menu bar icon by status: green while on or while you're here, orange while you're away, yellow when something needs a look, gray while paused, and red during a countdown.
- Shows a signal radar of nearby devices, tags, and Wi-Fi networks. Each kind has its own color and slice, distance from the Mac is estimated from signal strength, and each trusted tag shows how long ago it last reported. Add or remove trusted devices right from it, and drag a device's ring to set its range. It opens from the menu bar menu and from the top of the Away tab.
- Lets you set each trusted device's range as an exact signal strength, from the device's live reading or presets, when you add it or later.
- Warns you before the battery runs out with alerts at 10%, 5%, and 2% that close when you plug in.
- Starts at login when enabled.

## Why It Exists

You set macOS to lock after a few minutes, then leave the desk expecting it to protect itself. A browser tab, meeting, remote-access session, download, or misbehaving process keeps the display awake longer than expected.

Lock Anyway does not care whether the display is awake. It asks one question: **has anyone touched the local keyboard or mouse recently?** If not, it warns you and locks the Mac on your schedule.

It is not a keep-awake app, break timer, or MDM policy tool. Trusted devices and networks only change how fast an idle Mac locks; they never lock a Mac that is in use.

## Privacy

Lock Anyway has no account, analytics, advertising, cloud service, or network feature. It stores only your preferences and local diagnostic logs. Read the [privacy policy](https://autonomath.github.io/lock-anyway/privacy/) or inspect the source.

Away mode is off by default. When you turn it on, Lock Anyway reads the connection state and signal strength of the Bluetooth devices you choose and your router's hardware address. For AirTags, other Find My items, and SmartTags, it reads the anonymous broadcasts tags send to everything nearby; it can't tell whose tag it is or where it has been. While the signal radar is open, it also shows the names and signal strength of other Bluetooth devices nearby, and the signal strength and channel of nearby Wi-Fi networks from the list macOS already keeps. macOS asks for Bluetooth access when you add a device, and for Location only to show a Wi-Fi network's name.

Lock requests target the Mac's local login session. The app confirms the host lock before completing an idle cycle and suppresses automatic retries if macOS does not confirm it, so a focused remote-desktop window cannot receive a repeated lock shortcut.

## Development

Build the app:

```sh
scripts/build-app.sh
```

Run the self-test suite:

```sh
swift run IdleLockSelfTest
```

Add the Bluetooth smoke checks, which use this Mac's Bluetooth:

```sh
IDLELOCK_SELFTEST_BLUETOOTH=1 swift run IdleLockSelfTest
```

Reload the canonical development installation:

```sh
scripts/reload-app.sh
```

Create a signed DMG:

```sh
scripts/package-dmg.sh
```

See the [development guide](docs/DEVELOPMENT.md), [install guide](docs/INSTALL.md), and [troubleshooting guide](docs/TROUBLESHOOTING.md) for details.

## License

Lock Anyway is available under the [MIT License](LICENSE).
