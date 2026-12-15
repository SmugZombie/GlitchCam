# GlitchCam

A native macOS virtual camera. GlitchCam reads your real webcam, applies color filters, CRT, satellite static, digital glitches and simulated network lag, then sends the result to a camera named **GlitchCam**. Teams, Slack, Discord, Zoom, Meet and FaceTime all see GlitchCam as an ordinary camera.

## How it works

```
FaceTime camera ─► GlitchCam.app ─(CoreMediaIO sink stream)─► GlitchCam camera extension ─► Teams / Slack / Discord
                   delay line + Core Image effects            (system extension, sandboxed)
```

* `CameraExtension/`: CoreMediaIO camera extension. It publishes the "GlitchCam" device and has a *sink* stream that the app writes into and a *source* stream that video apps read at a steady 30 fps. When the app is not running, it shows an "Open the GlitchCam app" card.
* `App/`: the SwiftUI app.
  * `CameraPipeline.swift`: capture, delay line (up to 4 s), freezes, fps throttling
  * `EffectsEngine.swift`: all of the visual effects
  * `VirtualCameraSink.swift`: finds the GlitchCam device and enqueues frames into its sink stream
  * `CompositionRenderer.swift`: scenes and overlay compositing; `OverlayEditor.swift`: drag/resize on the preview
  * `HotKeys.swift`: global hotkeys
  * `tools/make-icon.swift`: draws the app icon; run `swift tools/make-icon.swift App/Assets.xcassets` to regenerate it

## First-time setup

1. Open `/Applications/GlitchCam.app`. It has to run from /Applications, because macOS only loads system extensions from there.
2. Allow **camera access** when macOS asks.
3. Approve the extension: **System Settings › General › Login Items & Extensions › Camera Extensions** and turn on **GlitchCam Camera**.
4. In Teams, Slack or Discord, pick **GlitchCam** as your camera. You may need to restart the chat app once so it picks up the new camera.

Leave GlitchCam running: closing the window keeps it in the menu bar. If you quit it, the chat app shows the idle card.

## Effects

| Section | What it does |
|---|---|
| Color | Sepia, Black & White, Noir, Faded, Vintage, Instant, Green Phosphor, with a strength slider |
| CRT | Scanlines, screen curvature with a rounded bezel and vignette, bloom, flicker and a rolling brightness band |
| Static | Satellite/analog snow. Signal strength drifts around the *Signal quality* setting: weak signal brings dropouts to full static, colour loss, horizontal-hold wobble, a rolling picture and interference lines |
| Glitch | Codec macroblocks (pixelated, stale, smeared, green/magenta), line tearing and RGB split, either in random bursts or all the time |
| Network | Fixed or **random** latency: delay drifts between a min and a max, so the video stalls and then jumps ahead. Also frame-rate drops, random freezes and low-resolution "bandwidth" spells |

Presets: Clean, Bad Wi‑Fi, Satellite Feed, Retro CRT, Broken Codec, Lost Signal.

## Overlays

The **Overlays** tab adds layers on top of the video:

* **Image:** any PNG, JPEG, HEIC and so on. PNGs with transparency work best for logos. The file is copied into `~/Library/Application Support/GlitchCam/Images`, so the overlay still works if you move or delete the original.
* **Text:** any font style, colour and background, including a translucent background.
* **Lower Third:** a name/title bar, drawn above the effects so it stays readable.

Click a layer on the preview to select it, drag it to move it, and pull its corners to resize freely. Hold **Shift**, or turn on *Lock aspect ratio*, to keep its proportions. Each layer also has:

* opacity
* show/hide
* forward/backward ordering
* *Effects apply to this layer*: when on, glitches, CRT and static distort the layer along with the camera; when off, it's drawn cleanly on top.

## Bouncing logo

The **Bounce** tab adds the idle-DVD-player logo that drifts diagonally and bounces off the edges of the frame.

* **Background:** *Over camera* floats the logo across your video; *Dark screen* replaces your video with the classic dark screen. An active scene still wins.
* **Logo:** the built-in DVD logo, or **Choose Image…** for any logo. Size and speed are adjustable.
* **Color:** *Rainbow* cycles smoothly through the colour wheel (cycle time adjustable), *New color each bounce* is the original DVD-player behaviour, and *Original colors* leaves a custom logo untouched.
* **Corner hits:** with *Celebrate* on, a direct corner hit sets off a flash, confetti and a big "CORNER!". The app keeps count. **Hit a Corner Now** lines the logo up to hit a corner about a second later, if you don't want to wait.
* **Hotkey:** ⌃⌥⌘D toggles the logo. The menu bar has *Bouncing Logo* and *Hit a Corner*.

## Scenes

Scenes replace the camera picture until you switch back to **Live Camera**:

| Scene | Look |
|---|---|
| Reconnecting… | Your last frame, frozen and blurred, with a spinner and "Reconnecting…" text |
| Off Air | SMPTE colour bars with an optional caption |
| Please Stand By | Classic technical-difficulties card |
| No Signal | VCR blue screen |
| Custom Image | Any image, fill or fit |
| Custom Text | Your text on a solid colour |

Every scene's text is editable in the **Scenes** tab. Scenes cut in instantly (latency doesn't apply) and can trigger a short glitch on each switch. They still pass through colour, CRT, static and glitch effects, so Off Air on a CRT looks right. Overlays stay on top. Scenes keep running even if the camera stops sending video.

### Hotkeys (work while the chat app is in front)

| Keys | Action |
|---|---|
| ⌃⌥⌘G | Glitch burst |
| ⌃⌥⌘S | Signal loss (2 s of static) |
| ⌃⌥⌘L | Lag spike (+2 s delay for 4 s) |
| ⌃⌥⌘F | Freeze / unfreeze |
| ⌃⌥⌘E | Effects on/off. Off = clean camera: no effects, overlays or scenes |
| ⌃⌥⌘R | Reconnecting… scene on/off |
| ⌃⌥⌘O | Off Air scene on/off |
| ⌃⌥⌘B | Please Stand By scene on/off |
| ⌃⌥⌘N | Back to live camera |
| ⌃⌥⌘D | Bouncing logo on/off |

Video delay is not applied to your microphone, so your lips go out of sync with your voice, just as on a real bad connection.

## Rebuilding

Requires Xcode, XcodeGen and the 2D6A77NN3X team signed in to Xcode.

```bash
xcodegen generate
```

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project GlitchCam.xcodeproj -scheme GlitchCam -configuration Release -derivedDataPath build -allowProvisioningUpdates build
```

Then quit GlitchCam, replace `/Applications/GlitchCam.app` with `build/Build/Products/Release/GlitchCam.app`, and open it.

**Changing the extension:** bump `CURRENT_PROJECT_VERSION` in `project.yml` (it becomes the bundle version). If the version doesn't change, the app keeps the extension that's already installed, so it doesn't drop the camera in a live call. Before installing a new extension version, close any app that's using the GlitchCam camera. macOS sometimes fails to start the new extension while the old one is still shutting down. When that happens, GlitchCam disappears from every app's camera list, and `systemextensionsctl list` shows the new version as enabled with no process running. To fix it, bump the version again and reinstall.

App-only changes need no version bump and no re-approval.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Chat app shows the grey "Open the GlitchCam app" card | The extension has received no frames from the app for 2 seconds. Check that GlitchCam is running and its status dot is green. |
| Status says "Waiting for virtual camera…" | The extension isn't running or isn't approved. Run `systemextensionsctl list` and look for `com.omnilabs.glitchcam.camera … [activated enabled]`. |
| GlitchCam is missing from the chat app's camera list | Restart the chat app. If it's still missing, see "Changing the extension" above. |
| Orange "No video from the selected camera" warning | The chosen camera is disconnected, asleep (an iPhone used as a camera) or in use by another app. Pick another camera. |
| Wrong source camera | Pick it in GlitchCam's **Camera** menu. On first run, GlitchCam uses the first camera it finds. |

Logs: `/usr/bin/log show --last 5m --predicate 'subsystem BEGINSWITH "com.omnilabs.glitchcam"'`. Use the full path, because zsh has a built-in command called `log`.

### Implementation notes

* Frames cross from the app to the extension over XPC. Core Image tags rendered pixel buffers with a `CGColorSpace` object, which can't be serialised, and the extension then rejects every frame (`CMIOExtensionSample initWithXPCDictionary: Err -19646`). `CameraPipeline.setSerializableColorAttachments` replaces it with plain string colour tags.
* The app sets the CoreMediaIO hardware run loop to `NULL` at launch (`VirtualCameraSink.configureCoreMediaIO`). Without that, the process never notices the GlitchCam device appearing or being replaced.

## Uninstalling

In the app, choose **Extension › Uninstall**, then delete `/Applications/GlitchCam.app`.
