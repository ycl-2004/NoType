# ADR-009: Optional voice overlay with independent result timing

## Status

Accepted — 2026-09-11

## Context

The menu icon is easy to miss while speaking. The user approved a small dark capsule at the
bottom center, with a thin blue border, real audio response, and status text shorter than five
characters. They subsequently requested configurable result duration and clarified that recording
must appear immediately, with no appearance-delay control.

## Decision

Use a 36 pt high SwiftUI capsule that sizes itself to its content, up to 300 pt wide, hosted in a
transparent AppKit nonactivating NSPanel that leaves a margin for the capsule's own shadow. While
recording, the capsule shows only the waveform, or the waveform and the newest live text when that
preference is on; a status label beside the waveform only repeated it.

After stop the live text stays, dimmed, beside a spinner until the outcome replaces it. Finishing
the transcript takes about a second, and up to three for a long dictation; clearing the words for
that long looks as if they were lost. What stays is the last live text, so it can lack the last few
words said. Without live text the spinner has the label `转写中…`. Inserting or copying has no label of
its own: it takes well under 0.1 s, or about 0.3 s when the target app has to be brought back to the
front, and a label that short only flashed.

One session keeps one hosted view, so the capsule moves to the shape of its next status over 0.18 s.
What leaves goes at once and what replaces it fades in; fading both drew old words through new ones.
With Reduced Motion the change is immediate.

Live text keeps to one line of about 17 full-width characters. It is there to show that the newest
words were heard, not to be read back, and a wider bar of text was heavy on screen. Once the line is
full, the oldest words fade out at its leading edge. R2T2 delivers live text a batch at a time,
seconds apart, so the characters a batch adds are typed out over at most half a second instead of
appearing at once; this changes how the text arrives on screen, not when it is decoded. With Reduced
Motion a batch appears at once.

Position the capsule 20 pt
above the starting screen's visible bottom edge, so a visible Dock is respected. Keep that screen
for the session; recompute placement when display parameters change. The panel joins Spaces and
full-screen apps, cannot become key or main, and passes mouse input through.

`VoiceOverlayStatus` is separate from `DictationState`: the coordinator becomes idle as soon as
delivery finishes, while a transient result remains readable. The actual outcome selects
`已插入` or `已复制`, including the existing changed-target clipboard fallback. Failure text is
brief; the menu retains the detailed error. Combined copy-and-insert uses `已插入` on success.
The paste fallback still reports success when its existing event-posting operation completes;
this feature does not add target-app acknowledgement of a simulated paste.

Enable `AVAudioRecorder` metering only while the overlay is enabled and recording. Refresh before
reading average dBFS, normalize -55…-20 dBFS into 0…1, and publish the last five samples at 20 Hz.
The range follows logged dictations at the built-in microphone (2026-12-17 to 12-19): four in
five speech frames are between -47 and -34 dBFS and the loudest hundredth reaches -28, so a range that ran
to full scale moved the bars by a few points only. Room noise there is at -60 or below and stays flat.
Serialize recorder operations on its actor. Meter samples bypass the menu refresh callback.
Reduced Motion uses a static icon and removes waveform/fade animation.

Persist a master visibility switch and separate completion/failure durations. Let the user enter
any value from 0 to 5 seconds, with 1.5 seconds as both defaults. Zero suppresses only the selected category.
The neutral `未听清` result uses completion timing. Recording and transcription, which
includes delivering the text, have no timeout; they follow actual work. Durations include the final
180 ms fade. Updating a duration uses elapsed time from the original result; starting new work cancels old
dismissal tasks. Results expire while disabled, so re-enabling cannot revive stale feedback.

## Trade-offs

The display is chosen from the pointer location when recording starts, which also supports starting
from the menu on a secondary display. It stays put while speaking. It is intentionally not draggable.
The waveform gate is visual only and never filters recorded audio. Timing and feedback preferences
affect presentation only, preserving existing text delivery and clipboard behavior.

## References

- [Apple: nonactivatingPanel](https://developer.apple.com/documentation/appkit/nswindow/stylemask-swift.struct/nonactivatingpanel)
- [Apple: ignoresMouseEvents](https://developer.apple.com/documentation/appkit/nswindow/ignoresmouseevents)
- [Apple: fullScreenAuxiliary](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/fullscreenauxiliary)
- [Apple: updateMeters](https://developer.apple.com/documentation/avfaudio/avaudiorecorder/updatemeters())
- [Apple: isMeteringEnabled](https://developer.apple.com/documentation/avfaudio/avaudiorecorder/ismeteringenabled)
- [Apple: accessibilityReduceMotion](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducemotion)
