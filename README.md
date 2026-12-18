# Goonj

Hear your Android phone's sound on your Mac, over Wi-Fi, with as little delay as possible.

- **Phone app** (`android/`, Kotlin): captures what your apps play (Android 10+) and sends it
  to the Mac in 2.5 ms UDP packets. Each packet also carries the slice before it, so one lost
  packet leaves no gap.
- **Mac app** (`mac/`, Swift, menu bar): finds the phone over Bonjour, holds the sound in a
  small adaptive buffer and plays it through the Mac's speakers.

The target is 40–80 ms from phone to speaker on good Wi-Fi. The Mac shows the live delay.

## Install

Every push to `main` builds both apps. Download them from **Releases → latest**.

**Mac** (macOS 13 or newer, Intel or Apple silicon)

1. Download `Goonj-Mac.zip`, unzip it and move **Goonj** to Applications.
2. Open it. macOS blocks it the first time: go to **System Settings → Privacy & Security** and
   click **Open Anyway**.
3. Allow **Local Network** access when asked. If macOS asks about incoming connections, allow
   them too.
4. A speaker icon appears in the menu bar. Click it to see the pairing code.

**Phone** (Android 10 or newer)

1. Open the release page on the phone, download `Goonj.apk` and install it. Allow "Install
   unknown apps" for your browser once.
2. Open Goonj, pick your Mac (it appears by itself on the same Wi-Fi), tap **Start**.
3. The first time, type the 4-digit code from the Mac.
4. Android asks whether Goonj may start recording or casting. Tap **Start now**. Android asks
   this every time, and no app can skip it.

## Lowest delay

- On the Mac, use the built-in speakers or wired headphones. Bluetooth adds its own delay.
- Put both devices on the same router, on 5 GHz if you can.
- No router? Turn on the phone's hotspot and join it from the Mac.

## If the sound cuts out

- **On the phone, let Goonj run in the background.** It asks the first time you tap Start, and
  shows a link until you allow it. With the screen off, battery saving can otherwise pause it.
  On Tecno (HiOS), also lock Goonj in the recent-apps screen, and allow it in Phone Master's
  auto-start or background settings if your phone has them.
- **Short Wi-Fi drops are picked up again by themselves.** The Mac's popover and the phone's
  notification count them, so you can tell a Wi-Fi problem from an app problem.
- The Mac ends the stream only after 15 s without hearing from the phone.

## Good to know

- The phone keeps playing the sound too. Turning its volume down may not affect the Mac: we
  check this on your phone in the first test.
- Some apps block capture; their sound won't come through.
- Calls and notification sounds aren't sent. Android only shares media, game and unknown-type audio.

## Testing the Mac app without the phone

```
python3 tools/fake_phone.py 127.0.0.1 --code 1234      # use the code the Mac shows
python3 tools/fake_phone.py 127.0.0.1 --loss 0.05      # drop 5 % of packets
```

## Building

The `Build Goonj` workflow (`.github/workflows/build.yml`) does everything:

- **Mac job** (macOS 15 runner): `swift test`, then `mac/scripts/build_app.sh`. That builds a
  universal binary, packs `Goonj.app`, signs it ad hoc and zips it.
- **Android job** (Ubuntu): `./gradlew :app:testDebugUnitTest :app:assembleRelease`. The APK is
  signed with `android/app/goonj-release.jks`, so updates install over the old app.
- **Release job**: replaces the `latest` release with both files.

Each job also force-pushes its log to the `ci-mac` / `ci-android` branch.

Both apps check the same golden packet bytes from [docs/protocol.md](docs/protocol.md) in their
unit tests.
