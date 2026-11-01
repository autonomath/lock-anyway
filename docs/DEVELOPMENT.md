# Development Guide

## Requirements

- macOS
- Swift 6.2.3 or newer
- Developer ID Application certificate for stable Accessibility trust across rebuilds
- Developer ID Installer certificate for signed packages

The project is a Swift Package and does not require `xcodebuild`.

The direct-download build dynamically uses macOS's local login-session lock function when `CGSession` is absent. This keeps the lock action on the host instead of routing a keyboard shortcut through a focused remote-control window. It is a private system API, so a future Mac App Store build would need a separate public-API implementation and App Review validation.

## Build

```sh
scripts/build-app.sh
```

Output:

```text
.build/release/Lock Anyway.app
```

The script signs with `Developer ID Application` when available. Without a Developer ID identity, it falls back to ad-hoc signing.

Both paths sign with `Resources/LockAnyway.entitlements`, which lets the hardened-runtime app ask for Location. Away mode uses Location only to read a trusted Wi-Fi network's name.

## Test

```sh
swift run IdleLockSelfTest
```

This project uses the included `IdleLockSelfTest` executable instead of `swift test`.

The Bluetooth smoke checks read paired devices and scan nearby devices for a few seconds, so they run only on request:

```sh
IDLELOCK_SELFTEST_BLUETOOTH=1 swift run IdleLockSelfTest
```

## Reload After App Changes

```sh
scripts/reload-app.sh
```

The reload script:

- Builds the release app.
- Stops the running LaunchAgent/app.
- Installs to `/Applications/Lock Anyway.app`.
- Rewrites `~/Library/LaunchAgents/com.user.idle-lock.plist`.
- Starts the LaunchAgent again.

Verify the active path:

```sh
for pid in $(pgrep -x IdleLock); do ps -p "$pid" -o pid=,command=; done
```

Expected path:

```text
/Applications/Lock Anyway.app/Contents/MacOS/IdleLock
```

## Package

```sh
scripts/package-app.sh
```

Output:

```text
dist/LockAnyway-1.4.0.pkg
```

Check package signing:

```sh
pkgutil --check-signature dist/LockAnyway-1.4.0.pkg
```

## DMG

```sh
scripts/package-dmg.sh
```

Output:

```text
dist/LockAnyway.dmg
```

The DMG flow is drag-to-Applications. The app refuses to run from `/Volumes/...` so users do not accidentally bind Accessibility permission or Start at Login to the mounted image.

For a notarized release DMG, reuse any `notarytool` profile for the same Apple Developer team:

```sh
scripts/package-dmg.sh \
  --notarize \
  --notary-profile TilePilot \
  --notary-keychain "$HOME/Library/Keychains/login.keychain-db"
```

The release DMG script follows the same flow as TilePilot:

- build the release `.app`
- sign the app with `Developer ID Application`, hardened runtime, and timestamp
- create a drag-to-Applications staging folder
- build a read/write DMG with `hdiutil`
- apply Finder icon layout
- convert to compressed `UDZO`
- sign the final DMG
- optionally submit the DMG to Apple notarization, staple the ticket, and run Gatekeeper validation

## Manual Verification

1. Run `swift run IdleLockSelfTest`.
2. Run `scripts/reload-app.sh`.
3. Set custom delay `30s` and countdown warning `10 sec`.
4. Click Preview next to Countdown popup in Preferences → General to check the popup without waiting for idle time.
5. Verify overlay visibility over fullscreen video and all Spaces.
6. Verify mouse/key activity and clicking the dimmed background cancel the countdown.
7. Verify moving the cursor to a screen edge hides the popup immediately instead of leaving the postponed message visible.
8. Verify buttons and number keys add time:
   - `1`: 15 minutes
   - `2`: 30 minutes
   - `3`: 1 hour
   - `4`: 2 hours
9. Verify `Disable Locking` pauses until resumed.
10. Verify countdown reaches lock.
11. Verify RustDesk remains connected while the local Mac locks.
12. With RustDesk focused, verify a lock attempt targets the host session and the log contains only one request for that idle cycle.
13. Use the three Preview buttons in Preferences → Battery to check each low-battery alert, and verify each one closes from its Dismiss control.
14. With away mode off, verify the log has no `Bluetooth monitoring started` line and macOS shows no Bluetooth or Location prompt.
15. Click Set Up… on the General tab; it opens the Away tab. Turn on Lock sooner when away, open Add Device…, and verify macOS asks for Bluetooth once. Paired accessories, Nearby devices, and Item trackers each fill the sheet, about a dozen rows, switched at the top with live counts; iPhones, Apple Watches, and Macs appear under Nearby devices with their model. Typing in the filter narrows every list and its count.
16. Trust AirPods and put them in the case. Within about 20 seconds a card in the top-right corner reads `AirPods Pro disconnected` and the menu shows `(away: AirPods Pro disconnected)`. After 20 seconds of idle the away countdown leads with the same reason and the AirPods icon, and the Mac locks at 30 seconds.
17. Take the AirPods out during an away countdown. The countdown closes, the card reads `AirPods Pro is back` for a few seconds, and the log says `Trusted device reconnected; countdown canceled`.
18. Trust an iPhone from Nearby devices and carry it to another room. Its row reads Out of range and away mode turns on.
19. Trust the current network, then join a phone hotspot. After 20 seconds the status reads `Not on a trusted Wi-Fi network`.
20. Cancel three away countdowns with the mouse within 10 minutes. The menu reports that away mode paused, and it resumes when a trusted device or network comes back.
21. Turn Bluetooth off. Trusted devices read Bluetooth off and the normal delay applies.
22. Open Away mode in the menu bar menu. It lists each trusted device and network with its current status, Away delay changes the away delay, and Away settings... opens the Away tab. Signal Radar... sits in the main menu right below Away mode, with a radar icon and ⌘R, while away mode is on.
23. Add an AirTag and a SmartTag from Item trackers in Add Device. Add… opens the edge controls, starting at Normal or 5 dB below the tag's signal, and a tag weaker than −55 dBm shows a note that tags look alike. After adding, the row offers Remove, and the log shows the chosen edge.
24. Leave both tags about 3 feet from the Mac for an hour. No away countdown appears, and the log shows `Following AirTag under a new Bluetooth identity` about every 15 minutes.
25. Walk away with the tags. Away mode starts about 90 seconds after the AirTag's last report and about 260 seconds after the SmartTag's.
26. Come back after more than 15 minutes. The log shows `Found AirTag nearby` within 90 seconds of using the Mac, and `Found SmartTag nearby` within 5 minutes.
27. With an AirTag trusted, Lock Anyway's average CPU over 10 minutes stays at or below 1.5%; with only SmartTags trusted, at or below 0.3%. The log never shows a connection to a tag.
28. Click Open Radar, or the small radar beside it, at the top of the Away tab. Each kind sits in its own labeled slice and color: AirTags pink, SmartTags purple, Wi-Fi cyan, phones blue, and untrusted dots beyond the Far ring are faded. Trusted items carry a green, red, or gray ring, and a trusted tag's label and row read heard 12 s ago and reset with each report, turning red after 1:30 (AirTag) or 4:20 (SmartTag) of silence. With the Mac on Wi-Fi, the trusted home network sits in the Wi-Fi slice, and no Location prompt appears. The list shows trusted items, then everything else nearest first, with no section headers. Rows stay put while the pointer is over the list and otherwise re-sort at most every 10 seconds. A Galaxy phone named T24 reads Samsung T24. Click a row: it highlights without the list moving, and the sidebar and filter keep their width. Every row's signal line shows its full dBm and distance, wrapping to a second line when needed. Click a dot, including a small unnamed one: its row appears, highlighted, and comes into view in one step. Hold a tag against the Mac: within a few seconds its dot moves inside the Desk ring and its row tops the Desk band. Add… on any device or tag opens the edge controls and trusts it; Remove on a trusted row, or a right-click on its dot, removes it. Choose Tags: AirTags fill the right half and SmartTags the left. Close the radar and verify CPU drops back.
29. Set a trusted iPhone's range to Desk and carry it 2 meters away. Its row reads Out of range, and away mode turns on within about 20 seconds.
30. Click a trusted tag's range button. The editor shows Signal now against the edge with a shaded 5 dB band. Drag the slider to -58 dBm and release, step it with the arrows, then click Set Edge Here; the button and the log (`Range for AirTag set to -58 dBm`) follow each change, and reopening Preferences keeps the exact value. In the signal radar, selecting the tag draws its dashed edge ring with the same value.
31. In Add Device → Nearby devices and in the signal radar, an iPhone reads as its model, such as iPhone 15 Pro Max, with its own name underneath, and Sonos, Govee, and TV codes read as products with the code underneath. Trust the iPhone: its Away row, the menu, and the away reason use the model.
32. With a trusted device missing, let the away countdown lock the Mac and unlock it. The card says away mode is paused until the device is back, the log says `Unlocked while away`, and no away countdown follows.
33. Click Pause Away Mode on the card or the away countdown. The card closes, the countdown closes, and the Away tab reads Paused.
34. Click Preview next to Alert and countdown on the Away tab. The card appears with a PREVIEW badge, then the away countdown, and the Mac does not lock.
35. Open the signal radar and click a trusted tag. Its dashed ring appears with an `AirTag edge` label. Drag the label or the ring outward and release: the label shows the edge and distance while dragging, snaps to Desk, Near, Normal, or Far within 2 dB, and the log says `Range for AirTag set to …`. Click the `Nearby at` button in the tag's row: the device stays selected, the same editor as the Away tab opens, and each change moves the ring.
36. Trust two tags and carry one away. The Trusted devices heading reads `Away when all 2 are gone`, the line under the rows names the tag that is gone and the one keeping away mode off, and the radar and the Away mode submenu read `Not away: <tag> is nearby`. Carry the second tag away: the line counts down to gone, then away mode starts. Choose Any one is gone under Start away mode when: the heading reads `Away when any one is gone`, and carrying one tag away starts away mode by itself.

## Do Not Create Duplicate App Copies

Use one canonical installed app:

```text
/Applications/Lock Anyway.app
```

Do not run a second copy from:

- `.build/release/Lock Anyway.app`
- `~/Applications/Lock Anyway.app`
- another downloaded copy

Duplicate app paths can make macOS Accessibility permission appear broken because permission may have been granted to a different signed app instance.
