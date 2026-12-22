<p align="center">
  <img src="Resources/SkydiveVoice.svg" width="104" alt="A paper glider next to a waveform">
</p>
<h1 align="center">To me, my skydive</h1>
<p align="center">Say a phrase to start Skydive voice on your Mac. Pause to think. Keep talking.</p>
<p align="center"><a href="README.zh-CN.md">简体中文</a> · <a href="#build">Build</a> · <a href="#privacy">Privacy</a> · <a href="Docs/Development.md">Tests and design</a></p>

**“To me, my Skydive!”** wakes Skydive. A brief chime and light at the edge of the screen confirm that your Mac heard the phrase. Wait for Skydive’s own ready sound, then tell it what you need.

**“Skydive, stand down.”** stops the current task and asks Skydive to quit. The desktop app stays open. To keep the task running, choose **Mute voice** instead.

This independent menu bar app recognizes English commands on your Mac. It has English and Simplified Chinese controls. You need a working installation of Skydive and access to the service.

## Build

Use an Apple silicon Mac, the Xcode developer tools and either Python 3.12 or [uv](https://docs.astral.sh/uv/). The deployment target is macOS 14.2. The app depends on Skydive’s own OS requirements and interface. Development was verified with the macOS 27.3 SDK and Swift 6.4.4.

Download the source ZIP from **Code** or clone this repository. In the extracted folder run

```bash
./Scripts/setup.sh
open "dist/To me, my skydive.app"
```

The script creates a local Python environment, verifies dependency and model downloads, generates the icon and seven sound cues, and builds an ad hoc signed app. The first build needs internet access. The finished app includes the recognition models and runs without Python. There is no installer or login item. Keep one copy in a stable location before granting permissions.

## First run

1. Open the waveform icon in the menu bar and choose **Phrases, effects and permissions**. **Preview** plays the cues without using your microphone.
2. Choose **Test phrases** and allow microphone access. Say one complete phrase. This mode shows the match without controlling Skydive.
3. End the test. Choose **Start listening** or **Set up permissions and start listening**. Allow control of Skydive when macOS asks. If offered a choice, select only Skydive. Opening the companion through the desktop app may also require Automation permission.
4. Say a wake phrase, wait for Skydive’s ready cue, and speak. The controller keeps voice on through silence. It has no idle timeout or maximum session duration. After a manual mute, a new wake command is required.

| Wake | Stop and quit |
| --- | --- |
| To me, my Skydive! | Skydive, stand down. |
| Skydive, on me! | Skydive, bye-bye! |
| Skydive, start! | Skydive, stop! |
| Hi, Skydive! | Goodbye, Skydive! |

**“Skydiving”** works in place of **“Skydive”** in every row. The two columns are independent. Uncheck phrases you do not use. Extra short phrases are off by default because ordinary conversation can trigger them.

With added noise, one synthetic “Skydive, stock” triggered Stop in our [test run](Docs/Development.md#reference-run). For a more distinctive exit command, uncheck **Skydive, stop!** and use **Skydive, stand down.**

**Calibrate** lets you save a local pronunciation example. Pick a phrase, say it once within four seconds and confirm the label before saving. Use **End test** to discard the example. **My voice** toggles personal matching. Choose **Calibrate → Clear local voice data** to delete saved features.

## Privacy

- **Anyone nearby, or audio playback, can trigger a command.** Personal calibration supplements general recognition. It cannot verify a speaker’s identity. An exit phrase can stop a running task.
- The local controller processes microphone audio in memory. Saving an example stores numerical speech features in the app’s preferences. The app has no telemetry or upload function. Treat these features as private.
- Once awake, Skydive handles the conversation under its own service terms and usage limits. Remaining connected can use your allowance. The local listener remains available after Skydive exits. Choose **Pause listening** to stop it.
- The controller checks for an unsent draft before starting or quitting. It never clears the draft. Optional click sounds use the source process of mouse presses during a controlled session. The app does not record coordinates, keys, screen contents or clicked text.
- Pausing or quitting the controller, locking the screen, switching users and sleep trigger an attempt to mute voice started by this controller. A service disconnect can still end voice. The controller never reopens the microphone automatically after a mute.

## Compatibility

The standard layout uses `~/.codex/skydive/Skydive.app` and a supported, signed OpenAI desktop app in `/Applications`. Custom launch arguments, alternate profile directories and ambiguous running instances are unsupported. The app uses the macOS accessibility interface. Changed menu labels or window controls may prevent an action.

For remote audio, check the **Input** name and live meter. If a remote microphone is missing, enable input forwarding in your remote session and select the forwarded microphone in macOS Sound settings. Use **Test phrases** before starting a live session.

See [troubleshooting and verification](Docs/Development.md) for build options, tests and permission recovery. When filing an issue, share the action, OS version and a redacted error. Keep recordings, private paths, drafts, account information and preferences off public issue trackers.

## Credits

Adapted from [Parachute v0.3.0](https://github.com/AdamNaghs/parachute/tree/341a4ebc6b5094e6561bcc6fc7ea8d7ffd2ebc05) by AdamNaghs and contributors. The native implementation uses [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx), Silero VAD, a GigaSpeech keyword model and [NVIDIA Parakeet](https://huggingface.co/nvidia/parakeet-tdt_ctc-110m).

Project code is available under [Apache 2.0](LICENSE). See [NOTICE](NOTICE) and [third-party licenses](Resources/Licenses) for model and dependency terms. This is a community project independent of OpenAI.
