# Shazam Playback Bridge

Identify music playing through headphones with the Mac App Store Shazam app. The bridge routes your playback to BlackHole 2ch so Shazam can recognize it and save matches in its history.

## Requirements

- macOS 14 Sonoma or later on Intel or Apple Silicon
- [BlackHole 2ch](https://existential.audio/blackhole/)
- [Shazam for Mac](https://apps.apple.com/app/id897118787)

## Use

1. Select your headphones or speakers in Sound settings and open Shazam Playback Bridge.
2. Click the waveform icon in the menu bar. Allow system audio access if macOS prompts. A filled waveform shows that the bridge is active.
3. Play the song and click **Click to Shazam** in Shazam's blue menu.
4. Click the waveform again to restore your audio devices. Right-click it for **Open Shazam** and **Quit Bridge**.

On macOS 14.2 and later, the bridge uses a Core Audio tap. Your headphones or speakers remain selected, so the usual Sound slider and volume keys work while routing is active. On macOS 14.0 and 14.1, the bridge uses a temporary Multi-Output Device. Set your listening volume before activating it.

When your headphones disconnect or you switch outputs, the bridge stops routing and restores your previous input. If the headphones disconnect, macOS can pick another listening output.

The bridge saves your input device before switching to BlackHole. It restores audio on quit and recovers interrupted sessions when reopened. Stop the original Swift script before launching the app if you still have it running.

### Launch at login

Move Shazam Playback Bridge to Applications, open it, then right-click the waveform and select **Launch at Login**. Select the same item again to turn it off. If macOS asks for approval, enable the bridge in **System Settings → General → Login Items & Extensions**. The app opens in the menu bar at login. Click the waveform whenever you want to route audio.

## Build from source

From the project directory on macOS, with the Xcode Command Line Tools installed:

    ./scripts/build.sh
    open "dist/Shazam Playback Bridge.app"

Use **./scripts/build.sh --universal** to build for both Intel and Apple Silicon. The build is ad hoc signed. GitHub Actions builds and packages the universal app on pushes and pull requests. A version tag matching the version in Info.plist publishes the app ZIP to Releases.

## Restore from Terminal

With the bridge closed, run this from the same project directory:

    "dist/Shazam Playback Bridge.app/Contents/MacOS/ShazamPlaybackBridge" --restore

## License

MIT. Shazam Playback Bridge is an independent utility.
