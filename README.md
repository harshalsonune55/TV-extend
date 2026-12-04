# TV Extend — use your Google TV as a wireless second monitor for your Mac

```
Mac (TV Extend menu-bar app)                         Google TV (TV Extend app)
┌───────────────────────────────────────┐            ┌──────────────────────────────┐
│ Virtual display (CGVirtualDisplay)    │            │ TCP server :47800 + mDNS     │
│   → ScreenCaptureKit (NV12, 60 fps)   │  Wi-Fi /   │   → MediaCodec H.264 decoder │
│   → VideoToolbox H.264 (low latency)  │ ─────────▶ │     (low-latency mode)       │
│   → TCP, length-prefixed frames       │  Ethernet  │   → full-screen SurfaceView  │
└───────────────────────────────────────┘            └──────────────────────────────┘
```

* `mac-sender/` — Swift package (macOS 13+). Menu-bar app.
* `tv-receiver/` — Android Studio project (Kotlin, no external libraries). Runs on Google TV / Android TV 6.0+.

---

## 1. Build and install the Google TV receiver

**On the TV**
1. Settings → System → About → click **Android TV OS build** 7 times → Developer options unlocked.
2. Settings → System → Developer options → turn on **USB debugging** (on Google TV this also enables network debugging).
3. Note the TV's IP: Settings → Network & Internet → your Wi-Fi network.

**On the Mac**
1. Install Android Studio, then **File → Open** the `tv-receiver` folder. Let Gradle sync (it downloads Gradle 8.7 and AGP 8.5.2 the first time).
   No Gradle wrapper script is included; Android Studio doesn't need it. To build from the terminal instead, run `gradle wrapper` once inside `tv-receiver`.
2. Connect to the TV over the network:
   ```bash
   adb connect 192.168.1.50:5555      # your TV's IP; accept the prompt on the TV
   ```
3. In Android Studio, pick the TV in the device dropdown and press **Run**. Or:
   ```bash
   ./gradlew :app:assembleDebug
   adb install -r app/build/outputs/apk/debug/app-debug.apk
   ```
4. **TV Extend** now appears in the TV's apps row. Open it — it shows "Ready" and the TV's IP.

## 2. Build and run the Mac sender

Requires Xcode 15+ (or Xcode command-line tools with the macOS 14/15 SDK).

```bash
cd mac-sender
./build_app.sh
open build/TVExtend.app
```

A TV icon appears in the menu bar.

**First run — permissions**
1. Click the icon → **Extend to TV**. macOS asks for **Screen Recording** permission.
   Allow it in System Settings → Privacy & Security → Screen Recording, then **quit and reopen** the app.
2. macOS may ask about **Local Network** access — click Allow (needed to find and reach the TV).

> Ad-hoc signed builds get a new code signature every rebuild, so macOS may ask for Screen Recording again.
> If that gets annoying, sign with your free Apple Development certificate:
> `SIGN_ID="Apple Development: you@icloud.com (TEAMID)" ./build_app.sh`

**Use it**
1. Open TV Extend on the Google TV.
2. On the Mac, click the menu-bar icon. The TV should appear under "Found" (or type its IP).
3. Pick resolution / fps / bitrate → **Extend to TV**.
4. A new display called "Google TV" appears. Drag windows onto it.
   Arrange it in System Settings → Displays (e.g. put it above or to the right of your MacBook screen).
5. **Stop** removes the display; windows move back to your main screen.

You can also develop in Xcode: `File → Open… → mac-sender/Package.swift`, choose the TVExtend scheme, Run.
(When run from Xcode the permission is granted to Xcode's debug build; the `.app` from `build_app.sh` is the smoother path.)

---

## Recommended settings

| Network                                | Resolution | FPS | Bitrate   |
|----------------------------------------|-----------|-----|-----------|
| TV on Ethernet, Mac on 5 GHz Wi-Fi     | 1080p     | 60  | 12–20 Mbps |
| Both on 5 GHz Wi-Fi, near the router   | 1080p     | 60  | 8–12 Mbps |
| 2.4 GHz Wi-Fi / busy network           | 720p      | 30  | 4–6 Mbps  |

Text-heavy work (code, documents) looks noticeably sharper at a higher bitrate.

## Troubleshooting

| Symptom | Fix |
|---|---|
| TV not listed on Mac | Type the IP shown on the TV screen. Some routers block mDNS (common on college / hostel Wi-Fi with "client isolation"; then nothing works over that network — use a phone hotspot or your own router). |
| "Waiting for TV: connection refused" | The TV app isn't open/in the foreground. Open it. |
| "Virtual display did not show up" | Screen Recording permission missing → grant it, quit and reopen. |
| Black screen on TV after connecting | Move a window on the "Google TV" display; check `adb logcat -s VideoDecoder StreamServer`. |
| Laggy / building delay | Lower bitrate or switch to 720p; get the TV on Ethernet. |
| Blocky video for a moment | Normal after Wi-Fi hiccups: the app drops frames and resyncs on a keyframe instead of falling behind. |

Logs: Mac → Console.app, filter `TVExtend`. TV → `adb logcat -s VideoDecoder StreamServer NsdAdvertiser`.

---

## How it works (for the report / viva)

**Mac side**
1. `VirtualDisplayBridge.m` — creates a real extra monitor through the *private* `CGVirtualDisplay` API (the same one DeskPad and BetterDisplay use). Classes are looked up at runtime, so the app doesn't crash if Apple changes them. Consequence: not allowed on the Mac App Store.
2. `ScreenCapturer.swift` — ScreenCaptureKit captures only that display as NV12 frames at up to 60 fps. ScreenCaptureKit only sends frames when something changes, so the last frame is kept to re-send when the TV (re)connects.
3. `H264Encoder.swift` — VideoToolbox hardware encoder with `EnableLowLatencyRateControl`, no B-frames, keyframe every 2 s, BT.709 color tags. Converts AVCC output to Annex-B and puts SPS/PPS in front of every keyframe.
4. `StreamSender.swift` — TCP (`noDelay`, `interactiveVideo` service class). If more than 3 frames are waiting in the socket, it drops frames and jumps to the next keyframe, so delay can't pile up.
5. `ReceiverBrowser.swift` — Bonjour browse for `_tvextend._tcp`.

**TV side**
1. `StreamServer.kt` — TCP server on port 47800; a new Mac connection replaces the old one.
2. `NsdAdvertiser.kt` — announces the service via Android NSD (mDNS).
3. `VideoDecoder.kt` — MediaCodec H.264 → Surface. Sets `KEY_LOW_LATENCY` (Android 11+) and vendor low-latency keys (Amlogic, Qualcomm, MediaTek), falling back to plain config if a chip rejects them. Renders frames immediately and skips stale ones. Asks the Mac for a keyframe after any error.

**Wire protocol** — `[type u8][length u32 BE][payload]`
* `0x01 HELLO` width u16, height u16, fps u8
* `0x02 FRAME` flags u8 (bit0 keyframe), pts µs u64, H.264 Annex-B
* `0x10 KEYFRAME_REQUEST` (TV → Mac), empty

Typical glass-to-glass latency: ~60–150 ms on a good 5 GHz network. Fine for slides, documents, coding and video; not for fast games.

## Ideas for v2
* UDP/RTP with forward error correction instead of TCP (lower latency on lossy Wi-Fi).
* HEVC when the TV supports it (better text quality per Mbps).
* Adaptive bitrate from TV-reported decode/arrival times.
* Audio: capture with ScreenCaptureKit `capturesAudio`, encode AAC/Opus, play with AudioTrack.
* HiDPI mode (render 2× and let macOS scale) for crisper text on 4K TVs.
