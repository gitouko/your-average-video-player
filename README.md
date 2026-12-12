# Your average video player

A video and audio player for iPhone and iPad that is mostly about bending sound:

- **LiveScrub** — drag the waveform and hear it as you drag, forwards and backwards; hold still and the sound freezes.
- **Speed and pitch, separately** — speed from −10× to +10× (negative plays in reverse, 0 freezes), pitch ±36 semitones to the cent. **Varispeed** couples them like a tape machine.
- **Captions that mishear** — when a file opens, Apple's on-device speech recognition transcribes it ahead of playback, so each word shows the moment it's heard, at any speed, while scrubbing or in reverse. The **caption inaccuracy** control (0–100%) turns that share of words into sound-alikes ("I don't know" → "I donate know"); bending the speed or pitch adds more, a freeze makes words drift, and reverse shows what words sound like backwards ("cat" → "tack"). The audio is never touched.
- **Record the session** — sound only (M4A/WAV) or picture and sound (MP4), with captions burned in if you like.
- Loops, markers, a spectrum and piano keyboard showing the strongest note, presets, export of processed audio, background playback.

Media up to two hours, in the formats iOS plays itself (MP4/MOV with H.264 or HEVC, and common audio files). Needs iOS 26 or later; captions need an iPhone that supports Apple's on-device speech recognition. No accounts, no tracking. The only network use is iOS downloading its English speech model once, if it isn't on the phone already; recognition itself runs on the phone.

## Status

Version 1.0.0 runs on the owner's iPhone. Captions have since moved from PocketSphinx to Apple's speech recognition for accuracy; that change builds and passes its tests in CI but still needs checking on the phone. See [`docs/status.md`](docs/status.md) for what is verified and what is not, and [`docs/device-test-plan.md`](docs/device-test-plan.md) for the checklist.

## Installing on your iPhone (from Windows)

You need a free Apple ID, a USB cable, and [AltStore Classic](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows). Once per computer and phone:

1. Install iTunes from the Microsoft Store (iCloud is no longer needed), then install AltServer and run it as administrator.
2. Connect the iPhone by USB, unlock it and trust the computer. In iTunes, sign in and turn on Wi-Fi sync for the iPhone.
3. Click the AltServer icon in the taskbar → **Install AltStore** → your iPhone, and sign in with your Apple ID.
4. On the iPhone: Settings → General → VPN & Device Management → trust your Apple ID; then Settings → Privacy & Security → Developer Mode → on (iOS asks to restart).

Then, for each build of this app:

5. Open the latest successful run under **Actions → Build** in this repository and download **YourAverageVideoPlayer-unsigned-ipa**. Unzip it to get `YourAverageVideoPlayer.ipa`.
6. Get the `.ipa` onto the iPhone (AirDrop, iCloud Drive or Files), open AltStore → **My Apps** → **+**, and pick it. AltStore signs it with your Apple ID and installs it.

With a free Apple ID, sideloaded apps expire after 7 days and must be refreshed in AltStore (AltServer must be running on the same Wi-Fi network), and only three can be active at once. Installing a newer build the same way replaces the app.

**Sideloadly instead of AltStore:** download the `.ipa` the same way (step 5), plug the iPhone in by USB, drag the `.ipa` into [Sideloadly](https://sideloadly.io), enter your Apple ID and press Start. On Windows, Sideloadly needs the iTunes and iCloud versions from Apple's website rather than the Microsoft Store ones. Sideloading a newer build replaces the app; the 7-day and 3-app limits are the same.

Recordings and exports are in **Files → On My iPhone → Your average video player**.

## Building

Everything builds in GitHub Actions on every push (`.github/workflows/build.yml`): core tests on Linux, then simulator tests and the unsigned `.ipa` on a macOS runner with Xcode 27. You can develop on Windows and let CI compile.

On a Mac (Xcode 16 or later, CMake: `brew install cmake`):

```sh
open App/YourAverageVideoPlayer.xcodeproj
```

The Xcode build runs `Scripts/build-core.sh`, which builds the C++ core with CMake for the selected SDK.

Core tests on Linux or macOS: `Scripts/test-core.sh` (add `--sanitize` for AddressSanitizer and UBSan).

New Swift files only need to be placed under `App/Sources/` or `App/Tests/`; the project uses synchronized folders. `Scripts/generate-xcodeproj.py` regenerates the project file if build settings change.

## Layout

| Path | Contents |
|---|---|
| `App/Sources/` | Swift app: `App/` (controller, entry point), `Audio/`, `Media/`, `Video/`, `Captions/`, `Recording/`, `Library/` (settings, persistence), `Import/`, `UI/` |
| `App/Tests/` | Swift unit tests (run in the simulator) |
| `Core/` | Portable C++17 core with a C API (`include/yavp_core.h`) and its tests |
| `ThirdParty/` | Vendored Signalsmith Stretch (patched) and Linear. See its README. |
| `Scripts/` | Dependency fetch, core build/test, IPA packaging, project generator |
| `docs/` | Decisions, status, design notes, feasibility evidence, reference inventory |
| `probes/` | Milestone A experiments and their recorded results |

## Licence

MIT (see `LICENSE`). Third-party components keep their own licences; see `ThirdParty/README.md` and Settings → About → Acknowledgements in the app.
