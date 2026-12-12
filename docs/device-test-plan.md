# Device test plan (1.0.0)

For the first install on the iPhone 16 Pro (iOS 27.2). About 30–40 minutes. Use one short spoken-word video (a talk or interview, 2–10 minutes) and one music track. Note anything that fails or feels wrong with the step number; a screen recording helps for timing problems.

## Install

1. Install the CI-built `.ipa` with Sideloadly or AltStore (see README). The app opens to an empty library.
2. Play music in another app, then open this app. **The music must keep playing** until you press play here.

## Opening media

3. Library → Files: open the video. A progress line shows decoding; playback can start before it finishes.
4. Library → Photos: open a video from the camera roll. Library → Camera: record a few seconds and confirm it opens.
5. Library → Music: pick a downloaded song. Streaming-only or protected songs should be refused with a clear message.
6. In the Files app, share a video file to "Your average video player": it should open.
7. Try a file longer than 2 hours if you have one: it should be refused with a message.

## Playback and sound

8. Play, pause, skip. Sound starts within a moment of pressing play, without clicks.
9. Speed: drag through 0.5×, 2×, 10×, then negative values. Reverse playback should sound like the same audio backwards at a steady pitch.
10. Double-tap speed to freeze (0×): the sound holds steady without wobbling in pitch or volume. Leave it 30 s; it stays steady.
11. Pitch: +12, −12, +36, −36 semitones; fine-adjust by cents. Varispeed on: pitch follows speed like tape; freeze holds the last pitch.
12. **LiveScrub**: drag the waveform slowly and quickly, back and forth, while paused and while playing. You should hear the audio follow your finger with no noticeable lag (target: under 50 ms; with a wired or built-in speaker it should feel immediate). Note any stutter, clicks, or lag.
13. Loops: set A and B, play through the loop several times; the joins should be clean. Markers: add, jump to, rename, delete.
14. Spectrum panel: play a sustained note; the keyboard highlights the right key.
15. Video stays in step with the sound during normal play, slow and fast speeds, reverse, freeze and scrubbing (lip sync during normal play is the main check).
    Leave a video playing in reverse (or frozen) for longer than your Auto-Lock time: the screen stays on. When paused, it locks as usual.

## Captions

16. With captions on (the default), open the spoken-word video. iOS asks once for speech recognition permission: allow it. If Settings shows "Downloading the English speech model…", wait for it (needs internet once).
17. Settings → Captions → **Check caption accuracy** (under a minute). The 0 % line is the recogniser's accuracy (target: 80–90 % or better); the other lines add the mishearing on top.
18. Play the video at 1×. Captions should be mostly right; in word-by-word style, words appear as they settle, without flickering.
19. Slow to 0.5×, pitch down 12, reverse, freeze: captions change with what you hear.
20. Caption inaccuracy 0 % → 100 % while captions are on screen: they change at once, with more and more words turning into sound-alikes ("there" → "their", "selfish" → "sell fish"); at 100 % nearly every word is misheard but captions never go blank. The **audio must not change**.
21. Open Settings while a video plays: it opens at half height with the video still visible. Each of these is a single tap and shows on the video at once: Style (word by word / whole phrases), Font, Text colour, Background colour, Position. Size, opacity and "phrases stay for" follow the slider as you drag.

## Recording and export

22. Record audio (M4A) while playing with manipulations and scrubbing; stop; the recording plays back what you heard.
23. Record video with captions burned in; stop; the MP4 shows the picture, your audio and the captions.
24. Export audio between loop points at 0.75× / −3 semitones; open it in Files and play it.
25. Find recordings and exports in Files → On My iPhone → Your average video player.

## Background, interruptions, lifecycle

26. Play, lock the phone: audio continues; lock-screen controls work (play/pause, scrub bar).
27. Pause, lock the phone, wait a minute, unlock: nothing is playing and the battery use in Settings → Battery stays low over a day.
28. Incoming call (or set a timer to ring) while playing: playback pauses and resumes after if iOS offers it. If you had paused before the call, it must **not** start playing afterwards.
29. Unplug wired headphones or disconnect Bluetooth while playing: playback pauses.
30. Quit the app from the app switcher and reopen: the last file, position, speed, pitch, loop and markers come back.
31. Presets: save one, change settings, apply the preset.
32. Theme: system, light, dark. Rotate the phone; try the fullscreen video layout.

## Performance (if convenient)

33. Ten minutes of playback at 2× with pitch, captions and the spectrum open: the phone may get warm but playback must not stutter or drop out, and once decoding has finished the status line should never show "preparing audio…".
34. Settings → Storage: shows cache size; clearing it works and files re-decode when reopened.
