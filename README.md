<p><img src="assets/app-icon.png" width="128" height="128" alt="Duet app icon"></p>

<h1>Duet</h1>

<p>Audio that plays alongside any app.<br>
An iPhone player for built-in nature, noise and café loops, or your own files, mixed under YouTube, podcasts or anything else.</p>

<p><strong>Version 1.0</strong> · iOS 17 or later · iPhone</p>

<p>
  <img src="https://img.shields.io/badge/Swift-f05138" alt="Swift">
  <img src="https://img.shields.io/badge/SwiftUI-0066cc" alt="SwiftUI">
  <img src="https://img.shields.io/badge/iOS-000000" alt="iOS">
</p>

![Duet on iPhone: Steady rain playing inside the volume ring, the Your files sheet with three demo recordings, and a pink demo disc called Piano practice with its scrub line](assets/screenshot.png)

Duet plays audio under whatever else your iPhone is playing. Start a rain loop, then open YouTube, a podcast or Spotify: iOS would normally stop one for the other, but Duet keeps going underneath at its own level. It is for anyone who wants steady background sound, or an audiobook, behind another app.

- Ten built-in discs: rain, forest, birds, creek, ocean, a coffee shop, white, pink and brown noise, and a box-breathing guide.
- Files from iCloud or Google Drive become discs too, and remember where you stopped.
- One screen: swipe between discs, tap to play, drag the ring to set the volume.

## Ways to use it

The built-in discs cover background sound. Your own files do the rest. Every file loops when it ends, so a short clip becomes a steady bed, and a long one picks up where you stopped.

- **Background sound under a video.** Put on rain or brown noise, then watch YouTube. The video plays as usual and the rain stays at the level you set. A phone or FaceTime call pauses Duet.
- **Practice along with a lesson.** Add a metronome click, a drum loop or a drone, then follow a guitar or singing lesson on YouTube. The loop keeps time underneath, even when you pause the video to try a part.
- **Run or train to your own cues.** Load a click track at your running pace, or an interval timer's beeps, and put Spotify or a podcast on top.
- **A guided meditation over your own music.** Play a meditation or breathing recording in Duet and a calm playlist in your music app, each at its own volume.
- **An audiobook or lecture during a game.** Listen through a chapter while you play. Duet remembers the spot for next time.
- **A sound from home.** Record your bedroom fan or a café you like with Voice Memos, add it to Duet, and fall asleep to it while a podcast plays on a sleep timer.

## How it works

Duet opens its audio session as playback that mixes with others. iOS then lets it run alongside the app in front instead of interrupting it, with the screen off too. The lock screen shows the current disc with play, pause, next and previous.

The disc in the middle is the one playing. Swipe anywhere to move to the next disc, tap it to play or pause, and drag the small knob around the ring to set Duet's level, which is separate from the system volume. Every disc loops until you change it.

The list button at the top right opens Your files. Add files picks audio with the system document picker, and anything you drop into On My iPhone › Duet in the Files app appears there on its own. Duet reads AAC, AIFF, CAF, FLAC, M4A, M4B, MP3 and WAV, including FLAC titles and cover art, which Apple's metadata API skips. Files get a thin scrub line and resume where you left them.

The nature and café discs are CC0 field recordings from [Freesound](https://freesound.org), cut into seamless loops; every source is listed in [CREDITS.md](MixLayer/Resources/Sounds/CREDITS.md). The three noises are generated, and Box breathing is my own recording. The disc art is our own, generated for each sound.

## Privacy

No accounts, no analytics, no network calls. Picked files stay where they are; Duet keeps a bookmark to each one, a small metadata cache, the volume and the resume positions on the device. Files with matching names in different folders have independent playback positions. On upgrade, an old position is restored only if its filename identifies one file. The full policy is at [santiagoalonso.com/duet/privacy](https://santiagoalonso.com/duet/privacy).

## Limits

One disc plays at a time; there is no layering of two sounds. Portrait iPhone only. The Xcode project, scheme and bundle id still carry Duet's first name, MixLayer.

## Install

Duet is free on the [App Store](https://apps.apple.com/us/app/id6824279474). Version 1.0 came out on November 4, 2026. Support is at [santiagoalonso.com/duet/support](https://santiagoalonso.com/duet/support).

For a first run, open the included `MixLayer.xcodeproj` in Xcode 27, select the MixLayer scheme and choose an iPhone simulator. Press Run. The simulator doesn't need a developer team.

For your own iPhone, follow the [device signing steps](docs/how-it-works.md#on-your-iphone) before generating the project. The checked-in team and app identifiers belong to the original release.

---

[MIT](LICENSE) for the code and the disc art. The nature and café loops are CC0 recordings credited in [CREDITS.md](MixLayer/Resources/Sounds/CREDITS.md), and the noise loops are generated. Box breathing (`box-breathing.m4a`) is © Santiago Alonso, all rights reserved, and is not covered by the MIT license.

Made by [santiagoalonso.com](https://santiagoalonso.com)
