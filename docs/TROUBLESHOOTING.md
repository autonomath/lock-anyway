# Troubleshooting

## Accessibility Permission Keeps Appearing

Most likely cause: the wrong copy of the app is running.

Check the running path:

```sh
for pid in $(pgrep -x IdleLock); do ps -p "$pid" -o pid=,command=; done
```

Expected:

```text
/Applications/Lock Anyway.app/Contents/MacOS/IdleLock
```

If another path is running, quit it and reload:

```sh
scripts/reload-app.sh
```

Then grant Accessibility permission to the `/Applications` copy.

## The Warning Only Dims The Screen

The countdown panel should show a centered warning card with four add-time buttons and a Disable Locking button:

- 15 minutes
- 30 minutes
- 1 hour
- 2 hours

Clicking the dimmed background outside the card should dismiss the popup and cancel the countdown.

Moving the cursor to a screen edge during a countdown cancellation should hide the popup immediately instead of showing the temporary postponed message.

If only dimming appears, reload the current build:

```sh
scripts/reload-app.sh
```

Then test with a short custom delay such as `30s` and countdown `10 sec`.

## The Mac Does Not Lock

Open the log:

```sh
tail -n 80 ~/Library/Logs/LockAnyway.log
```

Expected lock strategy order:

1. Use `CGSession -suspend` if a working binary exists.
2. Otherwise call the local macOS session lock service directly.
3. Use `Control-Command-Q` through Core Graphics events only as a last resort after Accessibility permission is trusted.

The app intentionally does not use `pmset displaysleepnow` as an automatic fallback.

After requesting a lock, the app waits for macOS to confirm that this Mac's local session is locked. If confirmation fails, automatic retries stop until local keyboard or mouse activity is detected. This prevents a focused remote-desktop window from receiving the lock shortcut repeatedly.

## The Mac Does Not Lock While Codex Is Using It

Codex Computer Use can work on a locked Mac. It unlocks the session behind a full-screen cover, and while that cover is up it unlocks again within two seconds of any lock. Locking then only starts a loop, so Lock Anyway waits: the menu shows **Codex is using this Mac**, and the log says `Codex is using this Mac behind its lock screen cover`. Once the cover is gone, the log says `automatic locking resumed` and the normal delay applies.

An unlock made behind the cover is not counted as you coming back, so it doesn't add to the quick unlock count or pause away mode.

## Start At Login Is Not Working

Check the LaunchAgent:

```sh
launchctl print gui/$(id -u)/com.user.idle-lock
```

Expected program:

```text
/Applications/Lock Anyway.app/Contents/MacOS/IdleLock
```

Reload the app if the LaunchAgent points somewhere else:

```sh
scripts/reload-app.sh
```

## Repeated Administrator Password Prompts

Normal development reloads should not ask for an administrator password. The reload script does not use AppleScript admin prompts.

If `/Applications/Lock Anyway.app` is root-owned or unwritable, build a package and install it manually:

```sh
scripts/package-app.sh
open dist/LockAnyway-1.7.0.pkg
```

Do not add an AppleScript `with administrator privileges` fallback to the reload script without an explicit reason.

## Which Devices Have To Leave

Away mode reads its trusted devices as one group and its trusted networks as another. Either group can start it.

- One trusted device: away mode starts when it is gone.
- Two or more trusted devices: by default all of them must be gone, so if one tag leaves and another stays, the normal delay applies. To start away mode as soon as one leaves, choose Any one is gone under Start away mode when in Preferences → Away. The choice appears once you trust two devices.
- Trusted networks: leaving every trusted network starts away mode, even with a trusted device nearby.
- A device that has not been heard yet, or with Bluetooth off, counts as still checking, which never starts away mode.
- A device counts as gone 20 seconds after it drops out of range. An AirTag counts as gone about 90 seconds after its last report, and a SmartTag about 260 seconds after.

The Away tab shows the rule beside each section heading and a line saying where each group stands, such as "SmartTag is gone, but AirTag is nearby, so the devices don't count as away." The signal radar says why away mode is on or off right now. The menu bar menu says whether you count as here or away, and its Away Mode section shows each trusted device as nearby (green), counting down (yellow), gone (orange), or still checking (gray).


## Away Mode Locks Too Soon

Away mode shortens the idle delay only while every trusted device is gone or this Mac is off every trusted network. It never locks while you use the keyboard or mouse.

If it locks while you are at the Mac:

- Trust something you carry or wear, such as AirPods or your iPhone. Keyboards and mice disconnect on their own when idle.
- Raise the away delay in Preferences → Away.
- Lower the range edge of an iPhone or Apple Watch, for example to Far (-80 dBm), in Preferences → Away or by dragging its ring in the signal radar.
- If you chose Desk or a strong custom edge, lower it a few dB. Your body between the device and the Mac can weaken its signal that much.
- If the card says a nearby device is **out of range**, use its **Lower to** button to accept the suggested signal threshold. The card shows what the Mac heard and the signal it needs to count the device as nearby again.
- If the device went quiet, **+2 sec** gives it two more seconds to be heard. The new wait appears briefly on the card.
- Click **Device Details…** on the card, or click the device in the menu bar's Away Mode section, to open its signal history and range settings.

When a trusted device or network goes missing, a card in the top-right corner names it, and the away countdown leads with the same reason. Click Pause Away Mode on either one to use the normal delay until the device or network is back.

Lock Anyway also pauses away mode on its own, and says so in the card, when you unlock the Mac while a trusted device still reads as missing, or after three away countdowns are canceled within 10 minutes. Away mode resumes when a trusted device or network comes back. It also resumes once the Mac sits idle for 1 minute, so walking away still locks the Mac, and using the Mac pauses it again.

## iPhone Shows Out Of Range At The Desk

Lock Anyway reads the phone's Bluetooth signal strength, which drops when the phone is in a pocket, a bag, or behind your body. Click its range in Preferences → Away and lower the edge: watch Signal now while the phone sits where you keep it, and set the edge 5 to 10 dB below that.

Phones and watches change their Bluetooth address every few minutes. A phone that is paired with this Mac or signed in to the same Apple Account keeps a stable identity. Other devices are found again by name and model, which works only when exactly one matching device is nearby.

## Bluetooth Access Denied

Allow Lock Anyway in System Settings → Privacy & Security → Bluetooth, or click Open Settings next to the device in Preferences → Away. While access is denied, trusted devices are ignored and the normal delay applies.

## Tag Reads Out Of Range At The Desk

Lock Anyway hears an AirTag or SmartTag only through its occasional broadcasts, and a tag in a pocket or bag sounds weaker. Keep the tag within a few feet of the Mac, or lower its range edge in Preferences → Away. Show Radar in Preferences → Away shows how strong each trusted device reads, and selecting one draws its own edge.

After you come back, a tag is found again only once it reads 5 dB stronger than its edge, so a very strong edge can keep a tag from being picked up until it is close to the Mac.

## Away Mode Should Start When I Leave My Desk

Click the range of the phone or tag you carry in Preferences → Away. Hold it at the edge of your desk, wait for Signal now to settle, and click Set Edge Here, or choose Desk (-55 dBm). Away mode then starts within about 20 seconds of walking off with a phone, and once a tag's next report reads weaker than the edge. Leave the tag on the side of the desk nearest the Mac.

## Away Mode Is Slow With A SmartTag

SmartTags can go more than 4 minutes without a broadcast, even next to the Mac, so Lock Anyway waits 260 seconds after a SmartTag's last report before treating it as gone. An AirTag reports more often and counts as gone after 90 seconds. The signal radar shows how long ago each trusted tag last reported; the time turns red once the tag counts as gone. If your tag goes longer than that on your desk, click its range button and raise Counts as gone after, up to 10 minutes. A longer time means fewer false countdowns, but away mode can then start only that long after you leave, so a tag that needs 6 minutes adds little over a 7-minute normal delay. A SmartTag paired with a phone sitting nearby tends to report least often. For quick away detection, trust something that broadcasts every few seconds, such as headphones you carry or a Bluetooth beacon, and watch it on the signal radar first.

## Lock Anyway Follows Someone Else's Tag

Tags change their Bluetooth identity every 15 minutes and carry nothing that names their owner. With several tags of one kind around, Lock Anyway can end up following a neighbor's tag through an identity change. Whenever the tag it follows is not clearly inside the range edge, it switches to any tag of the same kind that is, and the log says `Following the SmartTag next to you`. So someone else's tag right next to the Mac also keeps the normal delay; a tighter edge, such as Desk, makes that less likely. To start over, remove the tag in Preferences → Away and add it again while holding yours against the Mac. In the signal radar, the tag you hold against the Mac moves to the middle within a few seconds.

## Logs

Main app log:

```text
~/Library/Logs/LockAnyway.log
```

At 5 MB it moves to `LockAnyway.log.1`, replacing the older copy, and a new log starts.

LaunchAgent stdout/stderr:

```text
~/Library/Logs/LockAnyway.out.log
~/Library/Logs/LockAnyway.err.log
```
