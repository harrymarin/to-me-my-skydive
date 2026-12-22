# Development and verification

[Overview](../README.md) · [中文使用说明](../README.zh-CN.md)

## Source build

Run all commands from the repository root. Use a native arm64 terminal with recent Xcode developer tools. The build targets macOS 14.2 and uses Swift 5 language mode. The tested toolchain was Apple Swift 6.4.4 with the macOS 27.3 SDK.

```bash
./Scripts/setup.sh
./Scripts/test.sh
```

Setup creates `.venv` using CPython 3.12 or uv and installs three hash-pinned wheels. The model cache is `.build/models`. Downloads include the two model archives, Silero VAD and the ONNX Runtime third-party notices. Model installation verifies SHA-256 and copies only the required model files and token tables. The app also contains generated cue files, an icon and license notices. The built app is ad hoc signed and has no notarization.

To reuse a prepared environment and build into another directory, use a destination that does not already contain the app.

```bash
export PYTHON="$PWD/.venv/bin/python"
./Scripts/build.sh "$PWD/.build/models" "$PWD/.build/second"
./Scripts/test.sh "$PWD/.build/second/To me, my skydive.app"
```

The packaged self-check runs the general recognizer on silence and decodes the cue files. It needs no microphone, active desktop app or saved preferences.

```bash
"dist/To me, my skydive.app/Contents/MacOS/MySkydive" --check
```

## Test coverage

The default suite checks process identity, routing, phrase parsing, click filtering, grace periods for connecting, manual mute, draft handling and orderly shutdown. Its controller tests use a mock target and exercise 240 consecutive observations of an open voice session. No live Skydive session is started.

Local speech features are tested with synthesized waveforms. The input tests use the macOS Samantha voice and `afconvert` to check a continuous stream at six sample rates with one and two channels. The effects tests check audio decoding and both full and reduced motion. To render the panel with synthetic state in both languages, set `PREVIEW_DIR` to an absolute path.

```bash
PREVIEW_DIR="$PWD/.build/previews" ./Scripts/test.sh
```

An optional stress test requires FFmpeg and uses the macOS voices available on your machine. It generates synthetic phrases, short sentences and similar-sounding words. It only writes to files, without microphone input or speaker playback. The third argument to the test runner adds uniform noise at the specified amplitude.

```bash
.venv/bin/python Tests/Synthetic.py "$PWD/fixtures"
./Scripts/test.sh "$PWD/dist/To me, my skydive.app" "$PWD/fixtures/data.json" 0 > clean.tsv
./Scripts/test.sh "$PWD/dist/To me, my skydive.app" "$PWD/fixtures/data.json" 0.003 > noisy.tsv
.venv/bin/python Tests/Score.py clean.tsv noisy.tsv
```

Review missed commands and false triggers separately. Synthetic speech does not predict performance with a specific speaker, microphone, accent or remote connection. The test manifest contains absolute fixture paths. Keep generated files and logs local.

### Reference run

In a development run with 12 installed synthetic voices, the general model processed 544 wake or exit phrases and 372 distractors. No personalized features were loaded. Each of the eight commands appeared 68 times across speech rates and name variants. The noisy run scaled each synthetic file to 75% amplitude and added uniform sample noise between −0.003 and +0.003. These are regression measurements from a single development set.

| Input | Correct commands | Missed | Wrong command | False triggers on distractors |
| --- | ---: | ---: | ---: | ---: |
| Synthetic speech | 475 / 544 | 69 | 0 | 0 / 372 |
| Same set with added noise | 454 / 544 | 90 | 0 | 1 / 372 |

The false trigger was “Skydive, stock” interpreted as “Skydive, stop”. When the microphone picks up similar phrases, disable the short Stop command and use “Skydive, stand down”. A separate test shifted the start of “Skydive, stop the music” in 32-sample increments across a 512-sample block. All 192 variants from those 12 voices were rejected after adding the continuation check.

## How commands work

- **Input.** The audio tap hands short buffers to a bounded worker queue. AVAudioConverter supplies mono 16 kHz samples. A gap resets recognition. Device changes restart the local capture path without asking Skydive to mute.
- **General recognition.** Silero detects speech. A GigaSpeech keyword spotter looks for the name before a quantized Parakeet CTC model checks the phrase. Start and Stop need action confirmation. Stop also runs through a noise reduction pass. During the final confirmation window the recognizer checks for continuing speech, so a longer request such as “Skydive, stop the music” is less likely to be treated as the exit command.
- **Optional calibration.** A four-second practice window is kept in memory. Only a confirmed example writes quantized speech features to local preferences. The matcher compares whole-phrase timing and acoustic distance. It shares duplicate suppression with the general recognizer. No calibration examples ship with the app.
- **Control.** The app checks process start time, bundle and executable paths, bundle identifier and signing team. To reject nonstandard host launches it checks the verified host’s command line locally, without reading its environment or logging the result. The launch URL goes to a specific process. The controller reads the Session menu and relevant controls. Before starting or quitting it checks for a nonempty draft without storing its contents.
- **Voice lifetime.** Only voice started by the controller is owned for manual mute and safety cleanup. Repeating a wake command leaves an active microphone on. A read-only poll observes native mute or process exit. Two consecutive idle observations release ownership. There is no clock or speech-activity rule for ending a healthy session. Exit is an explicit stop, mute if needed and request to quit. It never force-kills a process.
- **Feedback.** A recognition cue starts immediately. Its second note arrives 125 ms later. Skydive supplies the separate connection cue. A click sounds only for a verified source or a confirmed task-state transition. Actions performed through other services may be silent. The passive monitor ignores keyboard events and does not inspect click content.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| The input meter stays still | Check the actual input shown in the panel, system microphone permission and sound settings. In remote sessions, confirm audio forwarding to this Mac. |
| Phrases work in testing only | Exit testing and start listening. Verify control access to Skydive. Check Automation if the desktop app must open the companion. |
| Adding the app is disabled after a rebuild | Keep one copy of the app. If an old grant points to an obsolete build, remove only that grant and request access again. Never disable system protections. |
| A phrase is recognized but no session opens | Check sign-in, the standard installation path, the Session menu, open drafts and other running copies. An updated Skydive interface may need new labels. |
| The session ended while voice was on | Check the native microphone state and service connection. The controller respects manual mute and will not keep reopening a disconnected session. |
| A download fails validation | Remove only the failed entry from the local model cache. Check the upstream release before changing any pinned digest. |

## Contributing

Prefer small changes with a regression test. For recognition issues, include the typed phrase, whether it was a wake or exit command, and the observed result. Reproduce with synthetic speech where possible. Do not submit personal voice data, exported preferences, private paths, account details, screen recordings or unredacted logs.
