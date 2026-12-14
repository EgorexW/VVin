# VVin

Vibecoded Voice Ink. Talk instead of typing, in any app on your Mac.

Press the mic key, say what you want to write, and VVin types it where your cursor is. It lives in the menu bar, stays out of the way, and everything happens on your Mac: no account, no internet, nothing you say leaves the machine.

## Dictating

1. **Tap the mic key** (F5 on the top row) to start, speak, and tap it again to stop. Good for longer thoughts.
2. **Hold the mic key** while you speak and let go when you're done. Good for a quick sentence.
3. A small waveform at the bottom of the screen shows VVin is listening. When it turns into a gentle sweep, VVin is writing out what you said.
4. The text appears where you were typing, even if you switched to another app in the meantime.

VVin understands English and Polish and works out which one you're speaking by itself. It drops "um", "uh" and similar fillers, adds punctuation, and splits long dictations into paragraphs.

## Shortcuts

5. **Mic key or F5**: start and stop dictating.
6. **⌘Esc**: throw away the current dictation, while you're speaking or while it's being written out.
7. **⌘⇧V**: paste your last dictation again, for example if it landed in the wrong place.

## History

VVin keeps the text of every dictation for good, and its recording for 30 days, in `~/Library/Application Support/VVin/History`.

## The menu

Click the waveform icon in the menu bar to see what VVin is doing, paste your last dictation, and change settings:

8. **While Dictating**: what happens to music and videos while you speak. **Pause Media** pauses whatever is playing and resumes it afterwards, **Mute Sound** silences the Mac and unmutes it afterwards, **Do Nothing** leaves everything alone. VVin only steps in when something is actually playing, and a Mac you muted yourself stays muted.
9. **Keep Playing**: apps that are never paused or muted for, such as Brain.fm. Every app VVin has seen playing shows up here to tick.
10. **Open at Login**: starts VVin when you log in.
11. **Feedback**: tell VVin a dictation felt right or wrong, or leave a general note. Your note is saved together with that dictation, so problems can be looked into later.

If something needs your attention, such as a missing permission, the icon gets a small dot and the menu tells you what to do.

## Privacy

12. Speech is turned into text on your Mac. VVin never connects to the internet.
13. VVin only listens while you're dictating.
14. History, recordings and feedback stay on your Mac, in `~/Library/Application Support/VVin`.
15. Your clipboard is put back the way it was after each dictation, and clipboard history apps are told to skip the dictated text.

## Getting started

VVin needs two permissions the first time it runs: **Microphone**, to hear you, and **Accessibility**, to notice the mic key and type the text for you. The menu links straight to both switches in System Settings.

VVin isn't available as a download yet. To build it yourself, put [ggml-large-v3-turbo-q5_0.bin](https://huggingface.co/ggerganov/whisper.cpp) and [ggml-silero-v5.1.2.bin](https://huggingface.co/ggml-org/whisper-vad) in `~/Library/Application Support/VVin/Models`, run `./build.sh`, and open `VVin.app`.
