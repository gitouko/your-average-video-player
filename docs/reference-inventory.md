# AudioStretch functional inventory

Reference for functional parity (spec §004). Researched 2026-12-11 from the official site and current App Store listings; the app itself was not available for hands-on testing.

Evidence labels: **D** documented by the developer (site or App Store listing), **R** reported by users in reviews, **I** supported inference, **U** unknown.

Current state of the reference: AudioStretch (Cognosonic, now BandLab) v7.0.0; standalone iOS app plus a version inside BandLab's "Tools" section. Full version: max song length 3 hours; Lite: 3 minutes, ±1.5×, ±3 semitones (D).

| Area | Capability | Evidence | This project |
|---|---|---|---|
| Speed | −10× to +10× including zero speed | D | Required (§010) |
| Speed | Double-tap speed display to freeze at zero speed | D | Required gesture (§011) |
| Speed / pitch | Fine adjustment by dragging left/right on the speed or pitch display; 1% speed steps reported | D, R | Required (§010) |
| Pitch | ±36 semitones; semitone buttons; cent-level fine adjust | D | Required, 1-cent precision |
| LiveScrub | Audio while dragging or holding the waveform, including at zero speed | D | Required (§009) |
| Analysis | Keyboard/spectrum display for transcription | D | Required (§013) |
| Looping | "Flexible" looping of a section | D | Required A/B loop (§013) |
| Markers | Not mentioned in current listings | U | Owner requirement (§013), not a parity item |
| Varispeed | Not mentioned by name | U | Owner requirement (§012), not a parity item |
| Import | Music Library (DRM-protected Apple Music excluded) | D | Required (§021) |
| Import | Document Picker (iCloud, OneDrive, …); "Open In" from Dropbox and email | D | Required via system pickers |
| Import | Audio and video files; capture video with the camera | D | Required (§021) |
| Export | Modified excerpts or full tracks via email or cloud (formats unstated) | D | Required processed-audio export; formats to define |
| Video export | Not mentioned | U | Live recording only (§018); offline export deferred |
| Audiobus | "Stream live audio directly to other Audiobus-compatible apps" (older listing text) | D (historic) | Investigated; see feasibility record |
| Other | No ads or in-app purchases; English only | D | Same |
| Other | No dark mode (users request it) | R | Required themes (§024) |

Open parity questions that need the real app (owner can check on a device): export formats and excerpt selection UI, loop editing gestures, spectrum keyboard behaviour (interactive notes?), whether markers exist in v7.
