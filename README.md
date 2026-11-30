# Shazam Playback Bridge

Identify music playing through headphones with the Mac App Store Shazam app. The bridge sends playback to your listening device and to BlackHole 2ch at the same time. Shazam receives BlackHole as its input and saves matches in its own history.

## Requirements

- macOS 15 Sequoia or later on Intel or Apple Silicon
- [BlackHole 2ch](https://existential.audio/blackhole/)
- [Shazam for Mac](https://apps.apple.com/app/id897118787)

## Use

1. Select your headphones or speakers in Sound settings and open Shazam Playback Bridge.
2. Click the waveform icon in the menu bar. A filled waveform shows that the bridge is active.
3. Play the song and click **Click to Shazam** in Shazam's blue menu.
4. Click the waveform again to restore your previous audio devices. Right-click it for **Open Shazam** and **Quit Bridge**.

While the bridge is active, BlackHole is the Mac's default input and a temporary Multi-Output Device is the default output. Adjust your headphone volume before routing if macOS disables its volume controls for the temporary device.

The bridge saves the previous device choices before switching. It restores them on a regular quit and tries to recover an interrupted route the next time it opens. Stop the original Swift script before launching this app if you still have it running.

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
