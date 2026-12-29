# Recording with Lumado

## Record

1. Choose **Record** for video or **GIF** for animation. Switch between them in Quick Capture. Use the back arrow, Escape or the red close button to return to recent captures. Choose a display. A region must fit on one display and measure at least 48 × 48 points.
2. Choose the inputs. By default the microphone, system audio, and camera are off. GIFs have no sound. The camera bubble appears in the bottom-right corner of the recording area. The cursor and click rings have separate switches.
3. Select **Record display**, or **Select area…** and drag. Press Escape during area selection to return to recording settings. If macOS requests access, grant only the permissions for the features you intend to use. Reopen Lumado if macOS requires it.
4. Pause and resume from the floating controls. Choose **Stop** to save in local history. GIFs stop after a minute of recorded time. GIF export offers 10, 15, or 20 fps and a width limit of 800 px, 1280 px, or the original width.
5. For a video, choose **Trim video…**, drag the start and end controls, then **Save trimmed copy**. Lumado re-encodes the selected interval and keeps the original separately. Review the new copy before sharing.

Use a test desktop when recording sensitive workflows. Other applications and notifications visible in the chosen area can appear in the recording. A display or input change can end the take. Re-select the intended inputs before recording again.

## Presentations and captions

For MP4, turn on **Zoom on clicks**, **Cursor halo**, or both before recording. Lumado samples the pointer and primary button inside the chosen area during active takes. The control panel is excluded. Positions are held in memory and aligned to the durations of completed takes. Lumado saves a separate presentation copy and keeps the original. Effects are baked in. Recovery restores the original takes without pointer effects.

With sound enabled, **Review captions after recording** opens the caption editor. You can also open any movie and click **Captions…**. **Transcribe on this Mac** uses an installed SpeechTranscriber model for the current language on supported macOS 26 devices. It does not download models or send audio to a transcription server. On other Macs or silent clips, type timed lines or open a UTF-8 SRT file.

Check the words and timing. For example, <code>0.25 2.8 Open the library.</code> shows the sentence from 0.25 seconds until 2.8 seconds. Keep lines in time order with no overlaps and up to 84 characters each. **Save subtitles…** writes an editable SRT. Save it before closing if you want to resume. **Save captioned copy** burns the words into a separate MP4. The source remains unchanged.

## Recovery

Unfinished takes live under Lumado’s recording directory in `in-progress/<UUID>/`. Each take stores its options and sequential MP4 parts. A pause finalizes one part and releases the inputs. Resume starts another part. A normal stop combines the parts, mixes audio if needed, and moves the MP4 index ahead of its media. GIF creation reads the parts twice to generate and apply a palette without buffering a full recording in memory.

Choose **Recover recordings** to retry after an interrupted export. Lumado skips parts with no video, a missing MP4 index or an index that points past the end of the file. Partial recovery keeps the original folder available for inspection. If an audio track disappears, the video dimensions change, or the recordings have incompatible formats, Lumado preserves the originals for separate recovery. Use **Open folder** to inspect them. If no part is playable, recovery may be impossible. **Open folder** reveals the files. **Discard…** requires confirmation and removes the entire unfinished take.

Lumado uses ScreenCaptureKit’s SCRecordingOutput on macOS 15 and later. The camera is an AVCaptureVideoPreviewLayer in a circular floating panel. ScreenCaptureKit excludes Lumado’s other windows while retaining the bubble in the captured display. This approach lets macOS composite the bubble and write H.264 directly. Recording is SDR with a 30 fps target. Output scales down as needed to fit the H.264 size limit.

## Build the media helper

From a checkout on macOS with Xcode and the macOS SDK installed, run the following commands.

```sh
./scripts/build-ffmpeg.sh
lipo -archs .build/record-tools/ffmpeg
otool -L .build/record-tools/ffmpeg
codesign --verify --strict .build/record-tools/ffmpeg
```

The build script verifies pinned source archives for FFmpeg, x264 and pkgconf. It builds an arm64 executable and applies an ad hoc signature. Only Apple system libraries should appear in the dynamic linkage. Set `LUMADO_JOBS` to change parallelism. The script does not install tools globally.

Bundle the helper as `Lumado.app/Contents/Helpers/ffmpeg` and sign nested executables before signing the app for release. The build scripts and corresponding sources are required for distribution. Keep the matching source archives, build flags and license files with each release. The helper is intentionally limited to local files. A command-line development build can also use a full FFmpeg from Homebrew.

## Checks

`swift test --filter RecordTests` uses a separate full FFmpeg installation with lavfi and libx264 at `/opt/homebrew/bin/ffmpeg` or `/usr/local/bin/ffmpeg` to generate synthetic inputs and measure decoded output. Build the helper first to exercise the bundled conversion pipeline.

- The sync test combines three five-second clips. It simulates system audio at 48 kHz and a microphone at 44.1 kHz that starts 250 ms late in each clip. The test compares 12 tone onsets with white frames and reports the maximum offset. Each cue must land within one frame at 30 fps.
- The GIF tests check 50 frames at 10 fps and five seconds of playback. They check that the helper process exits on success, during palette cancellation and after canceling a partially written GIF. Canceled exports must leave only the original recording and its settings.
- Recovery tests cover missing indexes, truncated media with an intact index, audio-only files and takes with no playable parts. Other checks cover MP4 track formats, fast-start layout, trimming, muted clips and coordinate transforms.

Hardware validation is separate. In a disposable account on each supported Mac, check the following with consent.

- Make a short test clip with a moving clock and a simultaneous sound. Verify the movie locally and in the viewer. Check both audio sources independently, then together.
- Pause for several seconds and resume. Confirm the gap is absent, the camera is circular, and controls remain invisible in the output.
- Select an area on a second display with different scaling. Confirm the edges match.
- Unplug a test display or change the test audio device. Verify the interruption message and recoverable parts.
- Cancel export and relaunch Lumado. Recover the clip once, then verify the library copy.
